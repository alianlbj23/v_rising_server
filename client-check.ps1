# V Rising 連線檢查（給「要連進去玩」的人用）— 請雙擊 client-check.bat 執行
# 這個檔案可以單獨使用：只要 client-check.bat 和 client-check.ps1 放在同一個資料夾即可，不需要 Git。
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$script:LastAddressFile = Join-Path $PSScriptRoot 'client-check-last.txt'
$script:Passed = 0
$script:Failed = 0

function Write-Pass { param([string]$Text) $script:Passed++; Write-Host "  [通過] $Text" -ForegroundColor Green }
function Write-Problem {
    param([string]$Text, [string]$Fix)
    $script:Failed++
    Write-Host "  [失敗] $Text" -ForegroundColor Red
    Write-Host "         解法：$Fix" -ForegroundColor Yellow
}
function Write-Note { param([string]$Text) Write-Host "         $Text" }

function Test-TailscaleIPv4 {
    param([string]$Address)
    $match = [regex]::Match($Address, '^100\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$')
    if (-not $match.Success) { return $false }
    $second = [int]$match.Groups[1].Value
    return ($second -ge 64 -and $second -le 127 -and [int]$match.Groups[2].Value -le 255 -and [int]$match.Groups[3].Value -le 255)
}

function ConvertTo-HostAddress {
    # 把輸入整理成 @{ Ip; Port }；格式不對回傳 $null
    param([AllowNull()][string]$Text)
    if (-not $Text) { return $null }
    $clean = $Text.Trim().Trim('"').Trim()
    $parts = $clean -split ':'
    if ($parts.Count -eq 1) { $parts = @($parts[0], '9876') }
    if ($parts.Count -ne 2 -or $parts[1] -notmatch '^\d{1,5}$') { return $null }
    $port = [int]$parts[1]
    if (-not (Test-TailscaleIPv4 $parts[0]) -or $port -lt 1 -or $port -gt 65534) { return $null }
    return [pscustomobject]@{ Ip = $parts[0]; Port = $port }
}

function Find-TailscaleExe {
    $command = Get-Command 'tailscale.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }
    foreach ($root in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $root) { continue }
        $candidate = Join-Path $root 'Tailscale\tailscale.exe'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    }
    return $null
}

function Invoke-Tailscale {
    # 執行 tailscale（有時間上限）。回傳 @{ ExitCode; Output; TimedOut }
    param([string]$Exe, [string]$Arguments, [int]$TimeoutSec)
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $Exe
    $startInfo.Arguments = $Arguments
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.CreateNoWindow = $true
    $startInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $startInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        [void]$process.Start()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutSec * 1000)) {
            try { $process.Kill() } catch { Write-Verbose $_.Exception.Message }
            return [pscustomobject]@{ ExitCode = -1; Output = ''; TimedOut = $true }
        }
        $process.WaitForExit()
        return [pscustomobject]@{ ExitCode = $process.ExitCode; Output = ("$($stdout.Result)`n$($stderr.Result)").Trim(); TimedOut = $false }
    }
    finally {
        $process.Dispose()
    }
}

function Read-HostAddress {
    $last = ''
    if (Test-Path -LiteralPath $script:LastAddressFile) {
        $saved = ([System.IO.File]::ReadAllText($script:LastAddressFile)).Trim()
        if ($null -ne (ConvertTo-HostAddress $saved)) { $last = $saved }
    }
    for ($try = 0; $try -lt 5; $try++) {
        Write-Host '請貼上開服的人給你的連線位址（長得像 100.101.150.6:9876）。'
        Write-Host '  貼上方法：在這個視窗按滑鼠右鍵，再按 Enter。'
        if ($last) { Write-Host "  直接按 Enter 會使用上次的：$last" }
        $text = Read-Host '連線位址'
        if ($null -eq $text) { return $null }
        if ($text.Trim() -eq '' -and $last) { $text = $last }
        $address = ConvertTo-HostAddress $text
        if ($null -ne $address) { return $address }
        Write-Host '  這不是正確的位址。要像 100.101.150.6:9876 這樣：100 開頭的四組數字，冒號，埠號。' -ForegroundColor Red
        Write-Host ''
    }
    return $null
}

function Start-ClientCheck {
    Write-Host '==============================================' -ForegroundColor Cyan
    Write-Host '   V Rising 連線檢查（連進去玩之前先跑一次）' -ForegroundColor Cyan
    Write-Host '==============================================' -ForegroundColor Cyan
    Write-Host ''
    $address = Read-HostAddress
    if ($null -eq $address) {
        Write-Host '沒有拿到正確的位址，檢查結束。' -ForegroundColor Red
        return 1
    }
    $addressText = "$($address.Ip):$($address.Port)"
    [System.IO.File]::WriteAllText($script:LastAddressFile, $addressText)
    Write-Host ''
    Write-Host "開始檢查 $addressText ..." -ForegroundColor Cyan

    # ---- 1. Tailscale 有沒有裝、有沒有連線
    Write-Host ''
    Write-Host '1. 你的 Tailscale'
    $exe = Find-TailscaleExe
    $tailscaleReady = $false
    if (-not $exe) {
        Write-Problem '這台電腦沒有安裝 Tailscale' '到 https://tailscale.com/download 安裝並登入，然後請開服的人把他的電腦分享給你（或把你加進他的網路）'
    }
    else {
        $status = Invoke-Tailscale -Exe $exe -Arguments 'status --json' -TimeoutSec 15
        $state = ''
        if (-not $status.TimedOut -and $status.ExitCode -eq 0) {
            try { $state = [string](($status.Output | ConvertFrom-Json).BackendState) }
            catch { Write-Verbose "讀不懂 tailscale status：$($_.Exception.Message)" }
        }
        switch ($state) {
            'Running' { Write-Pass 'Tailscale 已連線'; $tailscaleReady = $true }
            'NeedsLogin' { Write-Problem 'Tailscale 還沒登入' '點螢幕右下角的 Tailscale 圖示 → Log in，登入後再跑一次這個檢查' }
            'Stopped' { Write-Problem 'Tailscale 目前是中斷連線' '點螢幕右下角的 Tailscale 圖示 → Connect，再跑一次這個檢查' }
            default { Write-Problem "問不到 Tailscale 的狀態（$state $($status.Output)）" '從開始功能表打開 Tailscale，等右下角圖示出現後再跑一次' }
        }
    }

    # ---- 2. 連不連得到開服的電腦
    Write-Host ''
    Write-Host '2. 連到開服的電腦'
    $hostReachable = $false
    if (-not $tailscaleReady) {
        Write-Host '  [略過] 要先解決上面 Tailscale 的問題。' -ForegroundColor DarkGray
    }
    else {
        $ping = Invoke-Tailscale -Exe $exe -Arguments "ping --c 3 --timeout 5s $($address.Ip)" -TimeoutSec 40
        $pong = [regex]::Match($ping.Output, 'pong from .*? in (\d+)\s*ms')
        if ($ping.Output -match 'is local Tailscale IP') {
            $hostReachable = $true
            Write-Pass '這個位址就是這台電腦自己（你是開服的人）'
            Write-Note '自己連自己的伺服器，位址填 127.0.0.1 加上同一個埠號也可以。'
        }
        elseif ($pong.Success) {
            $hostReachable = $true
            Write-Pass "連得到開服的電腦（延遲約 $($pong.Groups[1].Value) 毫秒）"
            if ($ping.Output -match 'via DERP') { Write-Note '目前是經過中繼站連線，延遲會比較高，但可以玩。' }
        }
        else {
            Write-Problem '連不到開服的電腦' '確認位址沒貼錯；請開服的人確認他的 Tailscale 開著，而且已經把電腦分享給你（或你們在同一個 Tailscale 網路）'
            if ($ping.Output) { Write-Note "Tailscale 回報：$(($ping.Output -split "`n")[-1].Trim())" }
        }
    }

    # ---- 結果
    Write-Host ''
    Write-Host '==============================================' -ForegroundColor Cyan
    if ($script:Failed -eq 0 -and $hostReachable) {
        Write-Host '  網路沒問題，可以連了！' -ForegroundColor Green
        Write-Host ''
        Write-Host '  在遊戲裡這樣做：'
        Write-Host '    1. 打開「直接連線」視窗'
        Write-Host "    2. 位址填：$addressText" -ForegroundColor Green
        Write-Host '    3. 「區域網路伺服器」不要勾' -ForegroundColor Yellow
        Write-Host '    4. 按連線'
        try {
            Set-Clipboard -Value $addressText
            Write-Host ''
            Write-Host '  位址已經複製好了，在遊戲的位址欄按 Ctrl+V 就能貼上。' -ForegroundColor Green
        }
        catch {
            Write-Host "  （自動複製失敗，請手動輸入位址：$($_.Exception.Message)）" -ForegroundColor Yellow
        }
        Write-Host ''
        Write-Host '  注意：這個檢查看不出「伺服器有沒有開著」，只確認你連得到開服的那台電腦。'
        Write-Host '  如果遊戲裡一直連不上：先問開服的人伺服器是不是開著。'
        Write-Host '  如果遊戲裡還是出現「身份驗證錯誤」：不是你的問題，'
        Write-Host '  請開服的人用他的工具「關服再重開」一次，然後你再連。'
        return 0
    }
    Write-Host "  還有 $($script:Failed) 個問題要先解決（看上面紅字的「解法」）。" -ForegroundColor Red
    Write-Host '  解決後再雙擊一次 client-check.bat。把這個畫面截圖給開服的人也可以。'
    return 1
}

$exitCode = @(Start-ClientCheck) | Select-Object -Last 1
exit [int]$exitCode
