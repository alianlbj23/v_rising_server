# V Rising 輪流開服工具 - 核心函式（不含選單互動）
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$script:MainBranch = 'main'
$script:SavesBranch = 'saves'
$script:RepoRoot = $null
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:GitLocalTimeoutSec = 60
$script:GitNetworkTimeoutSec = 300
$script:BackupKeepCount = 3

function Initialize-Tool {
    param([Parameter(Mandatory = $true)][string]$RepoRoot)
    $script:RepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path
}

function Get-ToolPath {
    param([Parameter(Mandatory = $true)][string]$Name)
    return (Join-Path $script:RepoRoot $Name)
}

function Get-NowText {
    return (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
}

function New-ToolErrorText {
    param([string]$What, [string]$Reason, [string]$Fix, [string]$Detail)
    $lines = @("[失敗] $What", "  原因：$Reason", "  解法：$Fix")
    if ($Detail) { $lines += "  詳細訊息：$Detail" }
    return ($lines -join "`n")
}

# ---------------------------------------------------------------- JSON 檔案

function Read-JsonFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    try {
        return ($text | ConvertFrom-Json)
    }
    catch {
        throw (New-ToolErrorText -What "讀取 $Path" -Reason '檔案內容不是正確的 JSON 格式' `
                -Fix '用記事本打開檢查，或刪掉這個檔案後重新執行工具' -Detail $_.Exception.Message)
    }
}

function Write-JsonFile {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)]$Data)
    $json = $Data | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($Path, $json + "`n", $script:Utf8NoBom)
}

function Get-JsonProperty {
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $Default }
    return $prop.Value
}

# ---------------------------------------------------------------- 設定

function Test-UserNameValid {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    if ($Name.Length -gt 30) { return $false }
    return ($Name -notmatch '["\\<>|\r\n\t]')
}

function Test-ServerPathValid {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if ($Path.IndexOfAny([System.IO.Path]::GetInvalidPathChars()) -ge 0) { return $false }
    return (Test-Path -LiteralPath (Join-Path $Path 'VRisingServer.exe') -PathType Leaf)
}

function Read-ToolConfig {
    # 回傳 config 物件；config.json 不存在時回傳 $null
    $path = Get-ToolPath 'config.json'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $raw = Read-JsonFile $path
    $serverPath = [string](Get-JsonProperty $raw 'serverPath' '')
    $userName = [string](Get-JsonProperty $raw 'userName' '')
    if (-not (Test-UserNameValid $userName)) {
        throw (New-ToolErrorText -What '讀取 config.json' -Reason 'userName（使用者名稱）是空的或格式不對' `
                -Fix '刪掉工具資料夾裡的 config.json，重新執行工具再設定一次')
    }
    if (-not (Test-ServerPathValid $serverPath)) {
        throw (New-ToolErrorText -What '讀取 config.json' -Reason "在「$serverPath」找不到 VRisingServer.exe" `
                -Fix '確認伺服器有安裝；若路徑改過，刪掉工具資料夾裡的 config.json，重新執行工具再設定一次')
    }
    return [pscustomobject]@{ serverPath = $serverPath.TrimEnd('\'); userName = $userName }
}

function Save-ToolConfig {
    param([string]$ServerPath, [string]$UserName)
    if (-not (Test-ServerPathValid $ServerPath)) { throw "伺服器路徑不正確：$ServerPath" }
    if (-not (Test-UserNameValid $UserName)) { throw "使用者名稱不正確：$UserName" }
    Write-JsonFile (Get-ToolPath 'config.json') ([ordered]@{ serverPath = $ServerPath.TrimEnd('\'); userName = $UserName })
}

function Read-SharedSettings {
    # shared.json：所有人共用（會上傳），決定存檔名稱等
    $path = Get-ToolPath 'shared.json'
    if (-not (Test-Path -LiteralPath $path)) {
        throw (New-ToolErrorText -What '讀取 shared.json' -Reason '工具資料夾裡少了 shared.json' `
                -Fix '重新從 GitHub 下載（clone）整個工具資料夾')
    }
    $raw = Read-JsonFile $path
    $serverName = [string](Get-JsonProperty $raw 'serverName' 'My V Rising Server')
    $saveName = [string](Get-JsonProperty $raw 'saveName' 'world1')
    $autoSaveCount = Get-JsonProperty $raw 'autoSaveCount' 5
    $keepSaveVersions = Get-JsonProperty $raw 'keepSaveVersions' 5
    if ($serverName -match '["\r\n]|\\$' -or [string]::IsNullOrWhiteSpace($serverName)) {
        throw (New-ToolErrorText -What '讀取 shared.json' -Reason 'serverName 不能是空的、不能有雙引號、不能用 \ 結尾' -Fix '修改 shared.json 的 serverName')
    }
    if ($saveName -notmatch '^[A-Za-z0-9_\-]{1,40}$') {
        throw (New-ToolErrorText -What '讀取 shared.json' -Reason 'saveName 只能用英文、數字、底線、減號' -Fix '修改 shared.json 的 saveName')
    }
    foreach ($pair in @(@('autoSaveCount', $autoSaveCount), @('keepSaveVersions', $keepSaveVersions))) {
        $number = 0
        if (-not [int]::TryParse([string]$pair[1], [ref]$number) -or $number -lt 1 -or $number -gt 50) {
            throw (New-ToolErrorText -What '讀取 shared.json' -Reason "$($pair[0]) 必須是 1 到 50 的整數" -Fix '修改 shared.json')
        }
    }
    return [pscustomobject]@{
        serverName       = $serverName
        saveName         = $saveName
        autoSaveCount    = [int]$autoSaveCount
        keepSaveVersions = [int]$keepSaveVersions
    }
}

function Read-ToolState {
    $path = Get-ToolPath '.state.json'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try { return (Read-JsonFile $path) }
    catch {
        Write-Warning "本機同步紀錄 .state.json 損壞，已忽略（下次同步會重新比對）。$($_.Exception.Message)"
        return $null
    }
}

function Save-ToolState {
    param([string]$LastSyncedCommit, [string]$LocalFingerprint)
    Write-JsonFile (Get-ToolPath '.state.json') ([ordered]@{
            lastSyncedCommit = $LastSyncedCommit
            localFingerprint = $LocalFingerprint
            updatedAt        = (Get-NowText)
        })
}

# ---------------------------------------------------------------- Git

function ConvertTo-ProcessArgument {
    param([AllowEmptyString()][string]$Value)
    if ($Value -ne '' -and $Value -notmatch '[\s"]') { return $Value }
    $escaped = $Value -replace '(\\*)"', '$1$1\"'
    $escaped = $escaped -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
}

function Invoke-Git {
    # 執行 git，回傳 ExitCode / StdOut / StdErr / TimedOut；不會自己丟例外（交給 Assert-GitOk）
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [string]$WorkDir = $script:RepoRoot,
        [int]$TimeoutSec = $script:GitLocalTimeoutSec,
        [hashtable]$Environment = @{}
    )
    return (Invoke-External -FileName 'git' -DisplayName 'git' -Arguments $Arguments -WorkDir $WorkDir -TimeoutSec $TimeoutSec -Environment $Environment)
}

function Invoke-External {
    # 執行外部程式（有時間上限），回傳 ExitCode / StdOut / StdErr / TimedOut；不丟例外
    param(
        [Parameter(Mandatory = $true)][string]$FileName,
        [Parameter(Mandatory = $true)][string]$DisplayName,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [string]$WorkDir = $script:RepoRoot,
        [int]$TimeoutSec = 30,
        [hashtable]$Environment = @{}
    )
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $FileName
    $startInfo.Arguments = (($Arguments | ForEach-Object { ConvertTo-ProcessArgument $_ }) -join ' ')
    $startInfo.WorkingDirectory = $WorkDir
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $startInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    foreach ($key in $Environment.Keys) { $startInfo.EnvironmentVariables[$key] = [string]$Environment[$key] }

    $commandText = "$DisplayName " + $startInfo.Arguments
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        [void]$process.Start()
    }
    catch {
        return [pscustomobject]@{ ExitCode = -1; StdOut = ''; StdErr = "無法執行 ${DisplayName}：$($_.Exception.Message)"; TimedOut = $false; Command = $commandText }
    }
    try {
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $timedOut = -not $process.WaitForExit($TimeoutSec * 1000)
        if ($timedOut) {
            # 連同子程序（ssh、git-remote-https）一起結束，避免殘留
            & taskkill.exe /T /F /PID $process.Id 2>&1 | Out-Null
            [void]$process.WaitForExit(5000)
            return [pscustomobject]@{ ExitCode = -1; StdOut = ''; StdErr = "超過 $TimeoutSec 秒沒有回應"; TimedOut = $true; Command = $commandText }
        }
        $process.WaitForExit()
        return [pscustomobject]@{
            ExitCode = $process.ExitCode
            StdOut   = $stdoutTask.Result.Trim()
            StdErr   = $stderrTask.Result.Trim()
            TimedOut = $false
            Command  = $commandText
        }
    }
    finally {
        $process.Dispose()
    }
}

function Get-GitFailureHint {
    # 把 git 的英文錯誤轉成白話的原因與解法
    param([Parameter(Mandatory = $true)]$Result)
    $text = "$($Result.StdErr)`n$($Result.StdOut)"
    if ($Result.TimedOut) {
        return @{ Reason = '等太久沒有回應（網路太慢、斷線，或 Git 正在等你輸入帳號密碼）'
            Fix = '檢查網路後再試一次；若是第一次使用，先照 README 完成 GitHub 登入'
        }
    }
    if ($text -match '無法執行 git') {
        return @{ Reason = '這台電腦找不到 Git'; Fix = '到 https://git-scm.com/download/win 安裝 Git，裝完重開這個工具' }
    }
    if ($text -match 'Permission denied \(publickey\)|Authentication failed|could not read Username|could not read Password|terminal prompts disabled|Invalid username or (password|token)') {
        return @{ Reason = 'GitHub 登入失敗（還沒登入，或登入已過期）'
            Fix = '照 README「登入 GitHub」的步驟重新登入，再試一次'
        }
    }
    if ($text -match 'Repository not found|does not appear to be a git repository|remote: Permission to .* denied|The requested URL returned error: 403') {
        return @{ Reason = '你的 GitHub 帳號沒有這個 repo 的權限，或 repo 網址錯了'
            Fix = '確認已接受 collaborator 邀請（到 GitHub 信箱或通知裡按 Accept），並確認登入的是正確帳號'
        }
    }
    if ($text -match 'Could not resolve host|unable to access|Connection timed out|Connection refused|Failed to connect|Network is unreachable|Could not read from remote repository|Connection reset') {
        return @{ Reason = '連不上 GitHub（網路問題）'; Fix = '檢查網路連線，確認瀏覽器打得開 github.com 之後再試一次' }
    }
    if ($text -match 'stale info') {
        return @{ Reason = '雲端的存檔在你上傳的同時被別人更新了'; Fix = '先用選單 4 看看是誰在開，和朋友確認後再試一次' }
    }
    if ($text -match 'non-fast-forward|fetch first|\[rejected\]|failed to push some refs') {
        return @{ Reason = '在你操作的同時，有人先一步更新了 GitHub 上的資料'; Fix = '再執行一次同樣的選單功能（工具會先抓最新狀態）' }
    }
    if ($text -match 'would be overwritten|Your local changes|Not possible to fast-forward|divergent branches|unmerged|You have unstaged changes') {
        return @{ Reason = '工具資料夾裡的檔案被手動改過，和 GitHub 上的版本衝突'
            Fix = '把你改過的檔案改回原樣；最簡單的做法是把整個工具資料夾刪掉、重新 clone（config.json 先備份）'
        }
    }
    if ($text -match 'index\.lock|Unable to create .*\.lock') {
        return @{ Reason = '有另一個 Git 程式正在使用這個資料夾（或上次異常中斷）'
            Fix = '關掉其他開著這個資料夾的 Git 工具再試；仍失敗就刪除工具資料夾內 .git\index.lock'
        }
    }
    if ($text -match 'Please tell me who you are|empty ident') {
        return @{ Reason = 'Git 還沒設定你的名字'; Fix = '重新執行工具（啟動時會自動設定）；仍失敗請把畫面截圖給管理者' }
    }
    if ($text -match 'not a git repository') {
        return @{ Reason = '這個資料夾不是用 git clone 下載的'; Fix = '照 README 用 git clone 重新下載工具，不要用「Download ZIP」' }
    }
    if ($text -match 'dubious ownership') {
        return @{ Reason = 'Git 認為這個資料夾的擁有者不是你（常見於外接硬碟或換過帳號）'
            Fix = '照下面 Git 原始訊息裡的 git config --global --add safe.directory 指令執行一次'
        }
    }
    return @{ Reason = 'Git 回報了錯誤（見下方原始訊息）'; Fix = '把這個畫面截圖傳給管理者' }
}

function Assert-GitOk {
    param([Parameter(Mandatory = $true)]$Result, [Parameter(Mandatory = $true)][string]$Action)
    if ($Result.ExitCode -eq 0 -and -not $Result.TimedOut) { return }
    $hint = Get-GitFailureHint $Result
    $raw = (@($Result.StdErr, $Result.StdOut) | Where-Object { $_ }) -join ' / '
    throw (New-ToolErrorText -What "$Action（Git）" -Reason $hint.Reason -Fix $hint.Fix -Detail "$($Result.Command)`n  Git 原始訊息：$raw")
}

function Invoke-GitChecked {
    param(
        [Parameter(Mandatory = $true)][string]$Action,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [string]$WorkDir = $script:RepoRoot,
        [int]$TimeoutSec = $script:GitLocalTimeoutSec,
        [hashtable]$Environment = @{}
    )
    $result = Invoke-Git -Arguments $Arguments -WorkDir $WorkDir -TimeoutSec $TimeoutSec -Environment $Environment
    Assert-GitOk $result $Action
    return $result.StdOut
}

function Test-GitEnvironment {
    # 啟動時檢查：有 git、是 clone 下來的 repo、在 main 分支、有 origin
    [void](Invoke-GitChecked -Action '檢查 Git 是否安裝' -Arguments @('--version'))
    [void](Invoke-GitChecked -Action '檢查工具資料夾' -Arguments @('rev-parse', '--git-dir'))
    $branch = Invoke-GitChecked -Action '檢查目前分支' -Arguments @('rev-parse', '--abbrev-ref', 'HEAD')
    if ($branch -ne $script:MainBranch) {
        throw (New-ToolErrorText -What '檢查工具資料夾' -Reason "目前在「$branch」分支，工具只能在 $($script:MainBranch) 分支運作" `
                -Fix "在工具資料夾執行 git checkout $($script:MainBranch)，或重新 clone")
    }
    $remote = Invoke-Git -Arguments @('remote', 'get-url', 'origin')
    if ($remote.ExitCode -ne 0) {
        throw (New-ToolErrorText -What '檢查工具資料夾' -Reason '這個資料夾沒有連到 GitHub（沒有 origin）' -Fix '照 README 用 git clone 重新下載工具')
    }
}

function Set-GitIdentityIfMissing {
    # 朋友的電腦可能沒設定過 git 的名字，沒有的話只在這個 repo 內補上
    param([Parameter(Mandatory = $true)][string]$UserName)
    $email = Invoke-Git -Arguments @('config', 'user.email')
    $name = Invoke-Git -Arguments @('config', 'user.name')
    if ($name.ExitCode -ne 0 -or -not $name.StdOut) {
        [void](Invoke-GitChecked -Action '設定 Git 名字' -Arguments @('config', '--local', 'user.name', $UserName))
    }
    if ($email.ExitCode -ne 0 -or -not $email.StdOut) {
        [void](Invoke-GitChecked -Action '設定 Git 信箱' -Arguments @('config', '--local', 'user.email', 'vrising-player@users.noreply.github.com'))
    }
}

function Sync-MainBranch {
    # 抓 GitHub 上最新的鎖狀態與工具版本
    [void](Invoke-GitChecked -Action '從 GitHub 抓最新狀態' -TimeoutSec $script:GitNetworkTimeoutSec `
            -Arguments @('pull', '--ff-only', '--quiet', 'origin', $script:MainBranch))
    # 本機不可以有「沒推上 GitHub」的紀錄，否則本機看到的鎖和 GitHub 上的會不一致
    $ahead = Invoke-GitChecked -Action '比對本機與 GitHub' -Arguments @('rev-list', '--count', "origin/$($script:MainBranch)..HEAD")
    if ($ahead -ne '0') {
        throw (New-ToolErrorText -What '比對本機與 GitHub' -Reason "這台電腦有 $ahead 筆紀錄沒有成功傳到 GitHub（可能是上次操作中斷）" `
                -Fix "在工具資料夾開 Git Bash 執行 git reset --mixed origin/$($script:MainBranch) 後再試；不確定就截圖給管理者")
    }
}

function Invoke-GitCommit {
    param([Parameter(Mandatory = $true)][string]$Message, [Parameter(Mandatory = $true)][string]$Action)
    $messageFile = [System.IO.Path]::GetTempFileName()
    try {
        [System.IO.File]::WriteAllText($messageFile, $Message, $script:Utf8NoBom)
        [void](Invoke-GitChecked -Action $Action -Arguments @('commit', '--quiet', '-F', $messageFile))
    }
    finally {
        Remove-Item -LiteralPath $messageFile -Force -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------------- 鎖

function Get-LockInfo {
    # 讀本機工作目錄的 lock.json（呼叫前要先 Sync-MainBranch）；沒有鎖回傳 $null
    $path = Get-ToolPath 'lock.json'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $raw = Read-JsonFile $path
    }
    catch {
        Write-Warning "lock.json 讀取失敗，視為有人上鎖：$($_.Exception.Message)"
        return [pscustomobject]@{ user = '（lock.json 損壞，無法辨識）'; machine = ''; startedAt = ''; address = '' }
    }
    $address = [string](Get-JsonProperty $raw 'address' '')
    if (-not (Test-ConnectAddress $address)) { $address = '' }
    return [pscustomobject]@{
        user      = [string](Get-JsonProperty $raw 'user' '（不明）')
        machine   = [string](Get-JsonProperty $raw 'machine' '')
        startedAt = [string](Get-JsonProperty $raw 'startedAt' '')
        address   = $address
    }
}

function Test-ConnectAddress {
    # lock.json 裡的連線位址只接受「Tailscale IP:埠號」這種格式
    param([AllowNull()][AllowEmptyString()][string]$Address)
    if (-not $Address) { return $false }
    $parts = $Address -split ':'
    if ($parts.Count -ne 2 -or $parts[1] -notmatch '^\d{1,5}$') { return $false }
    $port = [int]$parts[1]
    return ((Test-TailscaleIPv4 $parts[0]) -and $port -ge 1 -and $port -le 65535)
}

function Update-LockAddress {
    # 開服的人把自己的連線位址補寫進 lock.json（朋友用選單 4 / 6 就看得到）。
    # 呼叫前要先 Sync-MainBranch。回傳 $true = 有更新並上傳，$false = 不需要更新
    param([Parameter(Mandatory = $true)]$Config, [AllowEmptyString()][string]$Address)
    $lock = Get-LockInfo
    if (-not (Test-ConnectAddress $Address) -or -not (Test-LockMine $lock $Config) -or $lock.address -eq $Address) { return $false }
    Write-JsonFile (Get-ToolPath 'lock.json') ([ordered]@{ user = $lock.user; machine = $lock.machine; startedAt = $lock.startedAt; address = $Address })
    [void](Invoke-GitChecked -Action '把 lock.json 加入 Git' -Arguments @('add', '--', 'lock.json'))
    try {
        Invoke-GitCommit -Message "連線位址：$($Config.userName) 於 $(Get-NowText) 更新為 $Address" -Action '建立連線位址紀錄'
    }
    catch {
        [void](Invoke-Git -Arguments @('reset', '--quiet', '--', 'lock.json'))
        [void](Invoke-Git -Arguments @('checkout', '--', 'lock.json'))
        throw
    }
    $push = Invoke-Git -Arguments @('push', '--quiet', 'origin', $script:MainBranch) -TimeoutSec $script:GitNetworkTimeoutSec
    if ($push.ExitCode -ne 0) {
        try { Undo-LastLocalCommit -RestoreLockFile } catch { Write-Warning $_.Exception.Message }
        Assert-GitOk $push '把連線位址上傳到 GitHub'
    }
    return $true
}

function Test-LockMine {
    param($Lock, [Parameter(Mandatory = $true)]$Config)
    if ($null -eq $Lock) { return $false }
    return ($Lock.user -eq $Config.userName -and $Lock.machine -eq $env:COMPUTERNAME)
}

function Format-LockText {
    param([Parameter(Mandatory = $true)]$Lock)
    $text = "$($Lock.user)"
    if ($Lock.machine) { $text += "（電腦：$($Lock.machine)）" }
    if ($Lock.startedAt) {
        $text += "，從 $($Lock.startedAt) 開始"
        $started = [datetime]::MinValue
        if ([datetime]::TryParse($Lock.startedAt, [ref]$started)) {
            $elapsed = (Get-Date) - $started
            if ($elapsed.TotalMinutes -ge 0) {
                $text += ("，已經開了 {0} 小時 {1} 分鐘" -f [int][math]::Floor($elapsed.TotalHours), $elapsed.Minutes)
            }
        }
    }
    return $text
}

function Undo-LastLocalCommit {
    # push 失敗時把剛剛的本機 commit 收回，避免本機和 GitHub 狀態分岔
    param([switch]$RestoreLockFile)
    $reset = Invoke-Git -Arguments @('reset', '--quiet', '--mixed', 'HEAD~1')
    if ($reset.ExitCode -ne 0) {
        throw (New-ToolErrorText -What '收回沒傳成功的本機紀錄' -Reason '上傳到 GitHub 失敗，而且本機紀錄也收不回來' `
                -Fix "在工具資料夾開 Git Bash 執行 git reset --mixed origin/$($script:MainBranch) 後再試" -Detail $reset.StdErr)
    }
    $lockPath = Get-ToolPath 'lock.json'
    if ($RestoreLockFile) {
        $restore = Invoke-Git -Arguments @('checkout', '--', 'lock.json')
        if ($restore.ExitCode -ne 0) { Write-Warning "還原 lock.json 失敗：$($restore.StdErr)" }
    }
    elseif (Test-Path -LiteralPath $lockPath) {
        Remove-Item -LiteralPath $lockPath -Force
    }
}

function Lock-Server {
    # 嘗試上鎖。回傳 @{ Acquired; Lock }。push 成功才算搶到鎖。
    # Address：這台電腦的連線位址（Tailscale IP:埠號），抓不到就留空
    param([Parameter(Mandatory = $true)]$Config, [AllowEmptyString()][string]$Address = '')
    if (-not (Test-ConnectAddress $Address)) { $Address = '' }
    Sync-MainBranch
    $existing = Get-LockInfo
    if ($null -ne $existing) {
        return [pscustomobject]@{ Acquired = $false; Lock = $existing }
    }
    $now = Get-NowText
    $lock = [ordered]@{ user = $Config.userName; machine = $env:COMPUTERNAME; startedAt = $now; address = $Address }
    Write-JsonFile (Get-ToolPath 'lock.json') $lock
    [void](Invoke-GitChecked -Action '把 lock.json 加入 Git' -Arguments @('add', '--', 'lock.json'))
    try {
        Invoke-GitCommit -Message "上鎖：$($Config.userName) 於 $now 開伺服器" -Action '建立上鎖紀錄'
    }
    catch {
        [void](Invoke-Git -Arguments @('reset', '--quiet', '--', 'lock.json'))
        Remove-Item -LiteralPath (Get-ToolPath 'lock.json') -Force -ErrorAction SilentlyContinue
        throw
    }
    $push = Invoke-Git -Arguments @('push', '--quiet', 'origin', $script:MainBranch) -TimeoutSec $script:GitNetworkTimeoutSec
    if ($push.ExitCode -ne 0) {
        try { Undo-LastLocalCommit } catch { Write-Warning $_.Exception.Message }
        Assert-GitOk $push '把鎖上傳到 GitHub（沒有上鎖成功，伺服器不會開）'
    }
    return [pscustomobject]@{ Acquired = $true; Lock = [pscustomobject]$lock }
}

function Unlock-Server {
    # 刪除 lock.json 並 push。回傳 $true = 有刪到鎖，$false = 本來就沒有鎖
    # ExpectedLock：呼叫端先前看到的那把鎖。GitHub 上的鎖若已換成別把（別人剛開服），拒絕刪除。
    param([Parameter(Mandatory = $true)][string]$Message, [Parameter(Mandatory = $true)][AllowNull()]$ExpectedLock)
    Sync-MainBranch
    $current = Get-LockInfo
    if ($null -eq $current) { return $false }
    if ($null -eq $ExpectedLock -or $current.user -ne $ExpectedLock.user -or $current.machine -ne $ExpectedLock.machine -or $current.startedAt -ne $ExpectedLock.startedAt) {
        throw (New-ToolErrorText -What '解鎖' -Reason "GitHub 上的鎖已經換人了：$(Format-LockText $current)" `
                -Fix '沒有動到對方的鎖。用選單 4 確認現在是誰在開，並和對方聯絡')
    }
    [void](Invoke-GitChecked -Action '刪除 lock.json' -Arguments @('rm', '--quiet', '--', 'lock.json'))
    try {
        Invoke-GitCommit -Message $Message -Action '建立解鎖紀錄'
    }
    catch {
        [void](Invoke-Git -Arguments @('reset', '--quiet', '--', 'lock.json'))
        [void](Invoke-Git -Arguments @('checkout', '--', 'lock.json'))
        throw
    }
    $push = Invoke-Git -Arguments @('push', '--quiet', 'origin', $script:MainBranch) -TimeoutSec $script:GitNetworkTimeoutSec
    if ($push.ExitCode -ne 0) {
        try { Undo-LastLocalCommit -RestoreLockFile } catch { Write-Warning $_.Exception.Message }
        Assert-GitOk $push '把解鎖結果上傳到 GitHub（鎖還在）'
    }
    return $true
}

# ---------------------------------------------------------------- 存檔（本機）

function Get-SaveDataPath {
    param([Parameter(Mandatory = $true)]$Config)
    return (Join-Path $Config.serverPath 'save-data')
}

function Get-AutoSaveFiles {
    param([Parameter(Mandatory = $true)][string]$Directory)
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) { return @() }
    return @(Get-ChildItem -LiteralPath $Directory -File | Where-Object { $_.Name -match '^AutoSave_\d+\.save(\.gz)?$' })
}

function Get-SaveDirectory {
    # 找 save-data\Saves\v<版本>\<saveName>（取版本號最大、且裡面有存檔的）；找不到回傳 $null
    param([Parameter(Mandatory = $true)]$Config, [Parameter(Mandatory = $true)]$Shared)
    $savesRoot = Join-Path (Get-SaveDataPath $Config) 'Saves'
    if (-not (Test-Path -LiteralPath $savesRoot -PathType Container)) { return $null }
    $candidates = @(Get-ChildItem -LiteralPath $savesRoot -Directory | Where-Object { $_.Name -match '^v\d+$' } |
            Sort-Object { [int]$_.Name.Substring(1) } -Descending)
    foreach ($versionDir in $candidates) {
        $dir = Join-Path $versionDir.FullName $Shared.saveName
        if (@(Get-AutoSaveFiles $dir).Count -gt 0) { return $dir }
    }
    return $null
}

function Get-LatestSaveFile {
    param([Parameter(Mandatory = $true)][string]$Directory)
    $files = @(Get-AutoSaveFiles $Directory)
    if ($files.Count -eq 0) { return $null }
    return ($files | Sort-Object -Property @{ Expression = { $_.LastWriteTimeUtc }; Descending = $true },
        @{ Expression = { [int]([regex]::Match($_.Name, '\d+').Value) }; Descending = $true } | Select-Object -First 1)
}

function Get-LocalSaveFingerprint {
    # 用「檔名|SHA256」代表本機目前最新的存檔；沒有存檔回傳空字串
    param([Parameter(Mandatory = $true)]$Config, [Parameter(Mandatory = $true)]$Shared)
    $dir = Get-SaveDirectory $Config $Shared
    if ($null -eq $dir) { return '' }
    $latest = Get-LatestSaveFile $dir
    if ($null -eq $latest) { return '' }
    $hash = (Get-FileHash -LiteralPath $latest.FullName -Algorithm SHA256).Hash
    return "$($latest.Name)|$hash"
}

function New-SaveSnapshot {
    # 把「最新一個存檔 + 存檔資訊檔 + Settings」複製到 Destination，結構和 save-data 相同。
    # 只帶最新一個 AutoSave，這是避免 repo 變大的關鍵。
    param(
        [Parameter(Mandatory = $true)]$Config,
        [Parameter(Mandatory = $true)]$Shared,
        [Parameter(Mandatory = $true)][string]$Destination
    )
    $saveData = Get-SaveDataPath $Config
    $saveDir = Get-SaveDirectory $Config $Shared
    if ($null -eq $saveDir) {
        throw (New-ToolErrorText -What '整理要上傳的存檔' -Reason "在 $saveData\Saves 找不到存檔「$($Shared.saveName)」" `
                -Fix '確認伺服器至少成功開過一次並產生存檔')
    }
    $latest = Get-LatestSaveFile $saveDir
    $relativeDir = $saveDir.Substring($saveData.Length).TrimStart('\')
    $targetDir = Join-Path $Destination $relativeDir
    [void](New-Item -ItemType Directory -Path $targetDir -Force)
    Copy-Item -LiteralPath $latest.FullName -Destination $targetDir -Force
    Get-ChildItem -LiteralPath $saveDir -File | Where-Object { $_.Name -notmatch '^AutoSave_' } |
        ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $targetDir -Force }

    $settingsDir = Join-Path $saveData 'Settings'
    if (Test-Path -LiteralPath $settingsDir -PathType Container) {
        # .bak 是設定工具或手動留下的備份，只留在本機，不上傳
        foreach ($file in @(Get-ChildItem -LiteralPath $settingsDir -File -Recurse | Where-Object { $_.Extension -ne '.bak' })) {
            $relative = $file.FullName.Substring($saveData.Length).TrimStart('\')
            $target = Join-Path $Destination $relative
            [void](New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force)
            Copy-Item -LiteralPath $file.FullName -Destination $target -Force
        }
    }
    return [pscustomobject]@{ LatestFile = $latest; RelativeDir = $relativeDir }
}

function Backup-LocalSave {
    # 覆蓋本機存檔前先備份到工具資料夾的 backups\（不上傳），只留最近幾份
    param([Parameter(Mandatory = $true)]$Config, [Parameter(Mandatory = $true)]$Shared)
    $saveDir = Get-SaveDirectory $Config $Shared
    if ($null -eq $saveDir) { return $null }
    $backupRoot = Get-ToolPath 'backups'
    $target = Join-Path $backupRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
    # 先放設定與最新存檔，再補上其餘的自動存檔（下載時它們都會被換掉）
    [void](New-SaveSnapshot -Config $Config -Shared $Shared -Destination $target)
    $saveData = Get-SaveDataPath $Config
    $targetDir = Join-Path $target $saveDir.Substring($saveData.Length).TrimStart('\')
    foreach ($file in @(Get-AutoSaveFiles $saveDir)) { Copy-Item -LiteralPath $file.FullName -Destination $targetDir -Force }
    $old = @(Get-ChildItem -LiteralPath $backupRoot -Directory | Sort-Object Name -Descending | Select-Object -Skip $script:BackupKeepCount)
    foreach ($dir in $old) { Remove-Item -LiteralPath $dir.FullName -Recurse -Force }
    return $target
}

function Install-SaveSnapshot {
    # 把下載回來的快照套用到伺服器的 save-data
    param([Parameter(Mandatory = $true)]$Config, [Parameter(Mandatory = $true)][string]$SnapshotDir)
    $snapshotSaves = Join-Path $SnapshotDir 'Saves'
    $saveFiles = @()
    if (Test-Path -LiteralPath $snapshotSaves -PathType Container) {
        $saveFiles = @(Get-ChildItem -LiteralPath $snapshotSaves -File -Recurse)
    }
    if (@($saveFiles | Where-Object { $_.Name -match '^AutoSave_\d+\.save(\.gz)?$' }).Count -eq 0) {
        throw (New-ToolErrorText -What '套用下載的存檔' -Reason '雲端的存檔內容是空的或不完整，為了安全沒有覆蓋你的本機存檔' `
                -Fix '請上一位開服的人重新執行「關伺服器並上傳存檔」')
    }
    $saveData = Get-SaveDataPath $Config
    $snapshotRoot = (Resolve-Path -LiteralPath $SnapshotDir).Path.TrimEnd('\')
    $groups = @($saveFiles | Group-Object DirectoryName)
    # 先檢查：本機若有「版本號更大」的同名存檔資料夾，伺服器會讀那個而不是下載的這份
    foreach ($group in $groups) {
        $relativeDir = $group.Name.Substring($snapshotRoot.Length).TrimStart('\')
        $match = [regex]::Match($relativeDir, '^Saves\\v(\d+)\\(.+)$')
        if (-not $match.Success) { continue }
        $savesRoot = Join-Path $saveData 'Saves'
        if (-not (Test-Path -LiteralPath $savesRoot -PathType Container)) { continue }
        foreach ($versionDir in @(Get-ChildItem -LiteralPath $savesRoot -Directory | Where-Object { $_.Name -match '^v\d+$' })) {
            $localVersion = [int]$versionDir.Name.Substring(1)
            if ($localVersion -gt [int]$match.Groups[1].Value -and @(Get-AutoSaveFiles (Join-Path $versionDir.FullName $match.Groups[2].Value)).Count -gt 0) {
                throw (New-ToolErrorText -What '套用下載的存檔' -Reason "雲端存檔是舊版遊戲格式（v$($match.Groups[1].Value)），這台電腦已有較新格式（v$localVersion）的存檔" `
                        -Fix '請大家都把 V Rising 伺服器更新到同一版，再由存檔最新的人開服並關服上傳一次')
            }
        }
    }
    foreach ($group in $groups) {
        $relativeDir = $group.Name.Substring($snapshotRoot.Length).TrimStart('\')
        $targetDir = Join-Path $saveData $relativeDir
        [void](New-Item -ItemType Directory -Path $targetDir -Force)
        foreach ($oldSave in @(Get-AutoSaveFiles $targetDir)) { Remove-Item -LiteralPath $oldSave.FullName -Force }
        foreach ($file in $group.Group) { Copy-Item -LiteralPath $file.FullName -Destination $targetDir -Force }
    }
    $snapshotSettings = Join-Path $SnapshotDir 'Settings'
    if (Test-Path -LiteralPath $snapshotSettings -PathType Container) {
        foreach ($file in @(Get-ChildItem -LiteralPath $snapshotSettings -File -Recurse)) {
            $relative = $file.FullName.Substring($snapshotRoot.Length).TrimStart('\')
            $target = Join-Path $saveData $relative
            [void](New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force)
            Copy-Item -LiteralPath $file.FullName -Destination $target -Force
        }
    }
}

function Get-SyncDecision {
    # 比對雲端與本機，決定要不要下載：
    #   NoRemote  雲端還沒有存檔
    #   UpToDate  本機已經是（或比）雲端新
    #   Download  雲端較新，本機沒有未上傳的進度，可以直接下載
    #   Conflict  雲端較新，但本機也有沒上傳過的進度，要問人
    param(
        [AllowNull()][AllowEmptyString()][string]$RemoteCommit,
        $State,
        [AllowEmptyString()][string]$LocalFingerprint
    )
    if (-not $RemoteCommit) { return 'NoRemote' }
    $lastSynced = [string](Get-JsonProperty $State 'lastSyncedCommit' '')
    $syncedFingerprint = [string](Get-JsonProperty $State 'localFingerprint' '')
    if ($lastSynced -eq $RemoteCommit) { return 'UpToDate' }
    if (-not $LocalFingerprint) { return 'Download' }
    if ($lastSynced -and $syncedFingerprint -eq $LocalFingerprint) { return 'Download' }
    return 'Conflict'
}

# ---------------------------------------------------------------- 存檔（雲端 saves 分支）

function Get-GitDir {
    return (Invoke-GitChecked -Action '找出 .git 資料夾' -Arguments @('rev-parse', '--absolute-git-dir'))
}

function Get-RemoteSavesHead {
    # 回傳 GitHub 上 saves 分支最新 commit 的 hash；還沒有任何存檔回傳 $null
    $output = Invoke-GitChecked -Action '查詢雲端存檔' -TimeoutSec $script:GitNetworkTimeoutSec `
        -Arguments @('ls-remote', '--heads', 'origin', $script:SavesBranch)
    if (-not $output) { return $null }
    $hash = ($output -split '\s+')[0]
    if ($hash -notmatch '^[0-9a-f]{40,64}$') {
        throw (New-ToolErrorText -What '查詢雲端存檔' -Reason 'GitHub 回傳了看不懂的內容' -Fix '再試一次；仍失敗請截圖給管理者' -Detail $output)
    }
    return $hash
}

function Update-LocalSavesRef {
    [void](Invoke-GitChecked -Action '下載雲端存檔' -TimeoutSec $script:GitNetworkTimeoutSec `
            -Arguments @('fetch', '--quiet', 'origin', "+refs/heads/$($script:SavesBranch):refs/remotes/origin/$($script:SavesBranch)"))
}

function Get-SavesCommitSummary {
    param([Parameter(Mandatory = $true)][string]$Commit)
    return (Invoke-GitChecked -Action '讀取存檔紀錄' -Arguments @('log', '-1', '--format=%s', $Commit))
}

function New-TempDirectory {
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ('vrising-tool-' + [guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $path -Force)
    return $path
}

function Remove-TempDirectory {
    param([string]$Path)
    if ($Path -and (Test-Path -LiteralPath $Path)) {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Receive-Saves {
    # 把雲端指定 commit 的存檔下載並套用到本機（會先備份本機存檔）
    param(
        [Parameter(Mandatory = $true)]$Config,
        [Parameter(Mandatory = $true)]$Shared,
        [Parameter(Mandatory = $true)][string]$RemoteCommit
    )
    Update-LocalSavesRef
    $gitDir = Get-GitDir
    $tempDir = New-TempDirectory
    $indexFile = Join-Path ([System.IO.Path]::GetTempPath()) ('vrising-index-' + [guid]::NewGuid().ToString('N'))
    try {
        $environment = @{ GIT_INDEX_FILE = $indexFile }
        $base = @("--git-dir=$gitDir", '--work-tree=.', '-c', 'core.autocrlf=false')
        [void](Invoke-GitChecked -Action '讀取雲端存檔' -WorkDir $tempDir -Environment $environment -Arguments ($base + @('read-tree', $RemoteCommit)))
        [void](Invoke-GitChecked -Action '解開雲端存檔' -WorkDir $tempDir -Environment $environment -Arguments ($base + @('checkout-index', '--all', '--force')))
        $backup = Backup-LocalSave -Config $Config -Shared $Shared
        Install-SaveSnapshot -Config $Config -SnapshotDir $tempDir
        Save-ToolState -LastSyncedCommit $RemoteCommit -LocalFingerprint (Get-LocalSaveFingerprint $Config $Shared)
        return [pscustomobject]@{ BackupPath = $backup; Summary = (Get-SavesCommitSummary $RemoteCommit) }
    }
    finally {
        Remove-TempDirectory $tempDir
        Remove-Item -LiteralPath $indexFile -Force -ErrorAction SilentlyContinue
    }
}

function Copy-SavesCommit {
    # 以相同內容、訊息、作者重建一個 commit（用來裁掉太舊的歷史）
    param([Parameter(Mandatory = $true)][string]$Commit, [AllowNull()][string]$Parent)
    $tree = Invoke-GitChecked -Action '整理存檔歷史' -Arguments @('rev-parse', "$Commit^{tree}")
    $meta = (Invoke-GitChecked -Action '整理存檔歷史' -Arguments @('log', '-1', '--format=%an%n%ae%n%aI%n%cn%n%ce%n%cI', $Commit)) -split "`r?`n"
    $message = Invoke-GitChecked -Action '整理存檔歷史' -Arguments @('log', '-1', '--format=%B', $Commit)
    $environment = @{
        GIT_AUTHOR_NAME = $meta[0]; GIT_AUTHOR_EMAIL = $meta[1]; GIT_AUTHOR_DATE = $meta[2]
        GIT_COMMITTER_NAME = $meta[3]; GIT_COMMITTER_EMAIL = $meta[4]; GIT_COMMITTER_DATE = $meta[5]
    }
    return (New-SavesCommit -Tree $tree -Parent $Parent -Message $message -Environment $environment)
}

function New-SavesCommit {
    param([string]$Tree, [AllowNull()][string]$Parent, [string]$Message, [hashtable]$Environment = @{})
    $messageFile = [System.IO.Path]::GetTempFileName()
    try {
        [System.IO.File]::WriteAllText($messageFile, $Message, $script:Utf8NoBom)
        $arguments = @('commit-tree', $Tree)
        if ($Parent) { $arguments += @('-p', $Parent) }
        $arguments += @('-F', $messageFile)
        return (Invoke-GitChecked -Action '建立存檔紀錄' -Arguments $arguments -Environment $Environment)
    }
    finally {
        Remove-Item -LiteralPath $messageFile -Force -ErrorAction SilentlyContinue
    }
}

function Publish-Saves {
    # 把本機最新存檔上傳到 saves 分支。回傳 @{ Uploaded; Commit; FileName }
    # saves 分支只保留最近 keepSaveVersions 筆紀錄，超過的舊歷史會被裁掉，repo 才不會無限變大。
    param([Parameter(Mandatory = $true)]$Config, [Parameter(Mandatory = $true)]$Shared)
    $remoteHead = Get-RemoteSavesHead
    if ($remoteHead) { Update-LocalSavesRef }
    $gitDir = Get-GitDir
    $stagingDir = New-TempDirectory
    $indexFile = Join-Path ([System.IO.Path]::GetTempPath()) ('vrising-index-' + [guid]::NewGuid().ToString('N'))
    try {
        $snapshot = New-SaveSnapshot -Config $Config -Shared $Shared -Destination $stagingDir
        $fingerprint = Get-LocalSaveFingerprint $Config $Shared
        $environment = @{ GIT_INDEX_FILE = $indexFile }
        $base = @("--git-dir=$gitDir", '--work-tree=.', '-c', 'core.autocrlf=false', '-c', 'core.safecrlf=false')
        [void](Invoke-GitChecked -Action '整理要上傳的存檔' -WorkDir $stagingDir -Environment $environment -Arguments ($base + @('add', '--all', '--force', '.')))
        $tree = Invoke-GitChecked -Action '整理要上傳的存檔' -WorkDir $stagingDir -Environment $environment -Arguments ($base + @('write-tree'))

        if ($remoteHead) {
            $remoteTree = Invoke-GitChecked -Action '比對雲端存檔' -Arguments @('rev-parse', "$remoteHead^{tree}")
            if ($remoteTree -eq $tree) {
                Save-ToolState -LastSyncedCommit $remoteHead -LocalFingerprint $fingerprint
                return [pscustomobject]@{ Uploaded = $false; Commit = $remoteHead; FileName = $snapshot.LatestFile.Name }
            }
        }

        $parent = $remoteHead
        if ($remoteHead) {
            $count = [int](Invoke-GitChecked -Action '整理存檔歷史' -Arguments @('rev-list', '--count', '--first-parent', $remoteHead))
            if ($count -ge $Shared.keepSaveVersions) {
                # 歷史太長：只重建最近 (keep-1) 筆，再接上這次的新存檔
                $parent = $null
                $keepOld = $Shared.keepSaveVersions - 1
                if ($keepOld -gt 0) {
                    $recent = @((Invoke-GitChecked -Action '整理存檔歷史' -Arguments @('rev-list', '--first-parent', "--max-count=$keepOld", $remoteHead)) -split "`r?`n" | Where-Object { $_ })
                    [array]::Reverse($recent)
                    foreach ($oldCommit in $recent) { $parent = Copy-SavesCommit -Commit $oldCommit -Parent $parent }
                }
            }
        }

        $message = "存檔：$($Config.userName) 於 $(Get-NowText) 上傳（$($snapshot.LatestFile.Name)）"
        $newCommit = New-SavesCommit -Tree $tree -Parent $parent -Message $message
        $lease = "--force-with-lease=refs/heads/$($script:SavesBranch):$remoteHead"
        [void](Invoke-GitChecked -Action '上傳存檔到 GitHub' -TimeoutSec $script:GitNetworkTimeoutSec `
                -Arguments @('push', '--quiet', $lease, 'origin', "$($newCommit):refs/heads/$($script:SavesBranch)"))
        # 到這裡雲端已經更新成功；本機紀錄寫不進去只提醒，不當成上傳失敗
        try {
            [void](Invoke-GitChecked -Action '更新本機存檔紀錄' -Arguments @('update-ref', "refs/remotes/origin/$($script:SavesBranch)", $newCommit))
            Save-ToolState -LastSyncedCommit $newCommit -LocalFingerprint $fingerprint
        }
        catch {
            Write-Warning "存檔已上傳成功，但本機同步紀錄沒寫入（下次開服可能會多問一次要用哪份存檔）：$($_.Exception.Message)"
        }
        return [pscustomobject]@{ Uploaded = $true; Commit = $newCommit; FileName = $snapshot.LatestFile.Name }
    }
    finally {
        Remove-TempDirectory $stagingDir
        Remove-Item -LiteralPath $indexFile -Force -ErrorAction SilentlyContinue
    }
}

function Optimize-LocalRepo {
    # 清掉本機已經用不到的舊存檔物件（失敗不影響同步，只提醒）
    $expire = Invoke-Git -Arguments @('reflog', 'expire', '--expire=now', "refs/remotes/origin/$($script:SavesBranch)")
    $gc = Invoke-Git -Arguments @('gc', '--quiet', '--prune=now') -TimeoutSec 180
    if ($expire.ExitCode -ne 0 -or $gc.ExitCode -ne 0) {
        Write-Warning "清理本機舊存檔資料沒有成功（不影響同步，下次會再試）：$($expire.StdErr) $($gc.StdErr)"
    }
}

# ---------------------------------------------------------------- 伺服器程序

function Get-ServerExePath {
    param([Parameter(Mandatory = $true)]$Config)
    return (Join-Path $Config.serverPath 'VRisingServer.exe')
}

function Get-ServerProcess {
    # 找出「這個資料夾」的 VRisingServer 程序；沒在跑回傳 $null
    param([Parameter(Mandatory = $true)]$Config)
    $exe = Get-ServerExePath $Config
    $processes = @(Get-Process -Name 'VRisingServer' -ErrorAction SilentlyContinue)
    foreach ($process in $processes) {
        $path = $null
        try { $path = $process.Path } catch { Write-Verbose "讀不到程序路徑：$($_.Exception.Message)" }
        # 讀不到路徑（權限不足）時保守地當成是同一個伺服器
        if (-not $path -or $path -eq $exe) { return $process }
    }
    return $null
}

function Get-HostSettingsPath {
    param([Parameter(Mandatory = $true)]$Config)
    return (Join-Path (Get-SaveDataPath $Config) 'Settings\ServerHostSettings.json')
}

function Initialize-HostSettingsFile {
    # 確保 save-data\Settings\ServerHostSettings.json 存在（沒有就從伺服器內建的預設檔複製）。
    # 回傳 $true = 檔案存在可用，$false = 連預設檔都找不到
    param([Parameter(Mandatory = $true)]$Config)
    $target = Get-HostSettingsPath $Config
    if (Test-Path -LiteralPath $target) { return $true }
    $default = Join-Path $Config.serverPath 'VRisingServer_Data\StreamingAssets\Settings\ServerHostSettings.json'
    if (-not (Test-Path -LiteralPath $default)) { return $false }
    [void](New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force)
    Copy-Item -LiteralPath $default -Destination $target
    return $true
}

function Set-HostSettingOff {
    # 把 ServerHostSettings.json 的某個 true/false 欄位確保為 false，只動這一個欄位，其他內容原樣保留。
    # 回傳 $true = 有改動，$false = 本來就是 false
    param([Parameter(Mandatory = $true)]$Config, [Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z]+$')][string]$Name)
    $target = Get-HostSettingsPath $Config
    if (-not (Initialize-HostSettingsFile $Config)) {
        throw (New-ToolErrorText -What "檢查 $Name 設定" -Reason "找不到 ServerHostSettings.json，也找不到伺服器內建的預設檔" `
                -Fix '在 Steam 對 V Rising 伺服器執行「驗證檔案完整性」後再試')
    }
    $text = [System.IO.File]::ReadAllText($target, [System.Text.Encoding]::UTF8)
    $match = [regex]::Match($text, "(`"$Name`"\s*:\s*)(true|false)", 'IgnoreCase')
    if ($match.Success) {
        if ($match.Groups[2].Value -ceq 'false') { return $false }
        $text = $text.Substring(0, $match.Groups[2].Index) + 'false' + $text.Substring($match.Groups[2].Index + $match.Groups[2].Length)
    }
    else {
        # 欄位不在檔案裡時伺服器會用預設值（true），所以補上一行
        $brace = $text.IndexOf('{')
        if ($brace -lt 0) {
            throw (New-ToolErrorText -What "檢查 $Name 設定" -Reason "$target 的內容不是正確的設定檔格式" `
                    -Fix '刪掉這個檔案後再開服，工具會用預設檔重建')
        }
        $text = $text.Substring(0, $brace + 1) + "`n  `"$Name`": false," + $text.Substring($brace + 1)
    }
    [System.IO.File]::WriteAllText($target, $text, $script:Utf8NoBom)
    return $true
}

function Set-SecureOff {
    # Secure = VAC 反作弊。保持 false。回傳說明文字（有改動時）或 $null
    param([Parameter(Mandatory = $true)]$Config)
    if (Set-HostSettingOff -Config $Config -Name 'Secure') {
        return '已自動把 ServerHostSettings.json 的 Secure 改成 false'
    }
    return $null
}

function Set-AuthenticateOff {
    # Authenticate = 伺服器要不要向 Steam 查驗玩家的登入憑證。
    # 憑證綁的是玩家連線的位址（Tailscale IP），和伺服器在 Steam 那邊的位址對不上，
    # 朋友就會出現「身份驗證錯誤」（伺服器紀錄：k_EAuthSessionResponseAuthTicketNetworkIdentityFailure）。
    # 只把 Secure 設成 false 沒有用，要關的是這一個。回傳說明文字（有改動時）或 $null
    param([Parameter(Mandatory = $true)]$Config)
    if (Set-HostSettingOff -Config $Config -Name 'Authenticate') {
        return '已自動把 ServerHostSettings.json 的 Authenticate 改成 false（否則朋友用 Tailscale 連線會出現「身份驗證錯誤」）'
    }
    return $null
}

function Get-ServerPort {
    # 讀 ServerHostSettings.json 的 Port（遊戲連線埠）；讀不到就用預設 9876
    param([Parameter(Mandatory = $true)]$Config)
    $default = 9876
    $target = Get-HostSettingsPath $Config
    if (-not (Test-Path -LiteralPath $target)) { return $default }
    $text = [System.IO.File]::ReadAllText($target, [System.Text.Encoding]::UTF8)
    $match = [regex]::Match($text, '"Port"\s*:\s*(\d{1,5})\b')
    if (-not $match.Success) { return $default }
    $port = [int]$match.Groups[1].Value
    if ($port -lt 1 -or $port -gt 65535) { return $default }
    return $port
}

# ---------------------------------------------------------------- Tailscale 連線位址

function Test-TailscaleIPv4 {
    # Tailscale 的位址一定落在 100.64.0.0/10（100.64.x.x ～ 100.127.x.x）
    param([AllowNull()][AllowEmptyString()][string]$Address)
    if (-not $Address) { return $false }
    $match = [regex]::Match($Address, '^100\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$')
    if (-not $match.Success) { return $false }
    $second = [int]$match.Groups[1].Value
    return ($second -ge 64 -and $second -le 127 -and [int]$match.Groups[2].Value -le 255 -and [int]$match.Groups[3].Value -le 255)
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

function New-TailscaleResult {
    param([string]$Ip = '', [string]$Reason = '', [string]$Fix = '')
    return [pscustomobject]@{ Ip = $Ip; Reason = $Reason; Fix = $Fix }
}

function ConvertFrom-TailscaleStatus {
    # 解讀 `tailscale status --json` 的輸出。回傳 @{ Ip; Reason; Fix }，Ip 是空字串代表拿不到
    param([AllowEmptyString()][string]$Json)
    try {
        $status = $Json | ConvertFrom-Json
    }
    catch {
        return (New-TailscaleResult -Reason 'Tailscale 回傳了看不懂的內容' -Fix '把 Tailscale 更新到最新版後再試一次')
    }
    $state = [string](Get-JsonProperty $status 'BackendState' '')
    switch ($state) {
        'NeedsLogin' {
            return (New-TailscaleResult -Reason 'Tailscale 有安裝，但還沒登入' `
                    -Fix '點螢幕右下角的 Tailscale 圖示 → Log in，在瀏覽器登入後再選一次選單 6')
        }
        'NeedsMachineAuth' {
            return (New-TailscaleResult -Reason '這台電腦還沒被 Tailscale 網路的管理者核准' `
                    -Fix '請網路管理者到 Tailscale 後台（Machines 頁面）核准這台電腦')
        }
        'Stopped' {
            return (New-TailscaleResult -Reason 'Tailscale 有登入，但目前是「中斷連線」狀態' `
                    -Fix '點螢幕右下角的 Tailscale 圖示 → Connect，再選一次選單 6')
        }
        { $_ -in @('Starting', 'NoState', '') } {
            return (New-TailscaleResult -Reason 'Tailscale 還在啟動中' -Fix '等 10 秒左右，再選一次選單 6')
        }
    }
    $addresses = @(Get-JsonProperty $status 'TailscaleIPs' @())
    if ($addresses.Count -eq 0) {
        $addresses = @(Get-JsonProperty (Get-JsonProperty $status 'Self' $null) 'TailscaleIPs' @())
    }
    $ip = $addresses | Where-Object { Test-TailscaleIPv4 ([string]$_) } | Select-Object -First 1
    if (-not $ip) {
        return (New-TailscaleResult -Reason "Tailscale 狀態是「$state」，但沒有拿到 100.x.x.x 的位址" `
                -Fix '點右下角 Tailscale 圖示確認已連線（Connected），再選一次選單 6')
    }
    return (New-TailscaleResult -Ip ([string]$ip))
}

function Get-TailscaleIPv4 {
    # 抓這台電腦的 Tailscale IP。回傳 @{ Ip; Reason; Fix }；抓不到時 Ip 是空字串，Reason/Fix 說明怎麼處理
    $exe = Find-TailscaleExe
    if (-not $exe) {
        return (New-TailscaleResult -Reason '這台電腦沒有安裝 Tailscale' `
                -Fix '到 https://tailscale.com/download 下載安裝並登入（要和朋友在同一個 Tailscale 網路），再選一次選單 6')
    }
    $result = Invoke-External -FileName $exe -DisplayName 'tailscale' -Arguments @('status', '--json') -WorkDir $env:SystemRoot -TimeoutSec 15
    if ($result.TimedOut -or $result.ExitCode -ne 0 -or -not $result.StdOut) {
        $detail = (@($result.StdErr, $result.StdOut) | Where-Object { $_ }) -join ' / '
        return (New-TailscaleResult -Reason "問不到 Tailscale 的狀態（$detail）" `
                -Fix '確認 Tailscale 有在執行：開始功能表搜尋 Tailscale 並打開，右下角出現圖示後再選一次選單 6')
    }
    return (ConvertFrom-TailscaleStatus $result.StdOut)
}

function Get-ConnectAddress {
    # 朋友在「直接連線」要輸入的位址（Tailscale IP:Port）。回傳 @{ Address; Reason; Fix }
    param([Parameter(Mandatory = $true)]$Config)
    $tailscale = Get-TailscaleIPv4
    $address = ''
    if ($tailscale.Ip) { $address = "$($tailscale.Ip):$(Get-ServerPort $Config)" }
    return [pscustomobject]@{ Address = $address; Reason = $tailscale.Reason; Fix = $tailscale.Fix }
}

# ---------------------------------------------------------------- 線上玩家（讀伺服器紀錄）

function Get-ServerLogPath {
    param([Parameter(Mandatory = $true)]$Config)
    return (Join-Path $Config.serverPath 'logs\VRisingServer.log')
}

function Read-ServerLogChunk {
    # 從 Offset 開始讀伺服器紀錄（伺服器正在寫入也能讀）。回傳 @{ Text; NextOffset }
    # 只回傳到最後一個完整的行，沒寫完的半行留到下次。檔案變短（伺服器重開）時從頭讀。
    param([Parameter(Mandatory = $true)]$Config, [long]$Offset = 0)
    $path = Get-ServerLogPath $Config
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return [pscustomobject]@{ Text = ''; NextOffset = [long]0 }
    }
    $stream = New-Object System.IO.FileStream($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        if ($Offset -lt 0 -or $Offset -gt $stream.Length) { $Offset = 0 }
        [void]$stream.Seek($Offset, [System.IO.SeekOrigin]::Begin)
        $buffer = New-Object byte[] ($stream.Length - $Offset)
        $read = 0
        while ($read -lt $buffer.Length) {
            $count = $stream.Read($buffer, $read, $buffer.Length - $read)
            if ($count -le 0) { break }
            $read += $count
        }
    }
    finally {
        $stream.Dispose()
    }
    $lastNewline = [Array]::LastIndexOf($buffer, [byte]10, [Math]::Max($read - 1, 0))
    if ($read -eq 0 -or $lastNewline -lt 0) {
        return [pscustomobject]@{ Text = ''; NextOffset = [long]$Offset }
    }
    $text = [System.Text.Encoding]::UTF8.GetString($buffer, 0, $lastNewline + 1)
    return [pscustomobject]@{ Text = $text; NextOffset = [long]($Offset + $lastNewline + 1) }
}

function Get-PlayerEvents {
    # 從伺服器紀錄文字裡挑出玩家進出事件（依發生順序）。
    # Type：Join（進入遊戲）、Leave（離開）、AuthFailed（身份驗證失敗，沒進得來）
    param([AllowEmptyString()][string]$LogText)
    $events = @()
    foreach ($line in ($LogText -split "`r?`n")) {
        if ($line.IndexOf("User '{") -lt 0) { continue }
        $join = [regex]::Match($line, "User '\{(?<key>[^}]+)\}' '(?<id>\d+)', approvedUserIndex: \d+, Character: '(?<name>[^']*)' connected")
        if ($join.Success) {
            $events += [pscustomobject]@{ Type = 'Join'; Key = $join.Groups['key'].Value; PlatformId = $join.Groups['id'].Value; Name = $join.Groups['name'].Value; Reason = '' }
            continue
        }
        $leave = [regex]::Match($line, "User '\{(?<key>[^}]+)\}' disconnected\. approvedUserIndex: \d+ Reason: (?<reason>\S+)")
        if ($leave.Success) {
            $type = 'Leave'
            if ($leave.Groups['reason'].Value -eq 'AuthenticationError') { $type = 'AuthFailed' }
            $events += [pscustomobject]@{ Type = $type; Key = $leave.Groups['key'].Value; PlatformId = ''; Name = ''; Reason = $leave.Groups['reason'].Value }
        }
    }
    return , $events
}

function Update-OnlinePlayers {
    # 把事件套用到「目前線上」的表（Key → 玩家）。回傳值得顯示的事件（附上玩家顯示名稱）
    param([Parameter(Mandatory = $true)][System.Collections.Specialized.OrderedDictionary]$Online, [AllowNull()]$Events)
    $notable = @()
    foreach ($playerEvent in @($Events)) {
        if ($null -eq $playerEvent) { continue }
        switch ($playerEvent.Type) {
            'Join' {
                $Online[$playerEvent.Key] = $playerEvent
                $notable += [pscustomobject]@{ Type = 'Join'; Display = (Format-PlayerName $playerEvent) }
            }
            'Leave' {
                if ($Online.Contains($playerEvent.Key)) {
                    $notable += [pscustomobject]@{ Type = 'Leave'; Display = (Format-PlayerName $Online[$playerEvent.Key]) }
                    $Online.Remove($playerEvent.Key)
                }
            }
            'AuthFailed' {
                if ($Online.Contains($playerEvent.Key)) { $Online.Remove($playerEvent.Key) }
                $notable += [pscustomobject]@{ Type = 'AuthFailed'; Display = '' }
            }
        }
    }
    return , $notable
}

function Format-PlayerName {
    param([Parameter(Mandatory = $true)]$Player)
    if ($Player.Name) { return $Player.Name }
    return "（還沒建立角色，Steam ID $($Player.PlatformId)）"
}

function Get-OnlinePlayerNames {
    # 目前在伺服器裡的玩家名稱清單（伺服器沒在跑或沒人時是空陣列）
    param([Parameter(Mandatory = $true)]$Config)
    $online = New-Object System.Collections.Specialized.OrderedDictionary
    $chunk = Read-ServerLogChunk -Config $Config -Offset 0
    [void](Update-OnlinePlayers -Online $online -Events (Get-PlayerEvents $chunk.Text))
    return , @($online.Values | ForEach-Object { Format-PlayerName $_ })
}

function Set-AutoSaveCount {
    # 確保 save-data\Settings\ServerHostSettings.json 存在，並把 AutoSaveCount 調到上限以內。
    # 回傳說明文字（有改動時）或 $null
    param([Parameter(Mandatory = $true)]$Config, [Parameter(Mandatory = $true)]$Shared)
    $target = Get-HostSettingsPath $Config
    $created = -not (Test-Path -LiteralPath $target)
    if (-not (Initialize-HostSettingsFile $Config)) {
        Write-Warning "找不到預設的 ServerHostSettings.json，無法調整 AutoSaveCount（不影響開服）。"
        return $null
    }
    $text = [System.IO.File]::ReadAllText($target, [System.Text.Encoding]::UTF8)
    $match = [regex]::Match($text, '("AutoSaveCount"\s*:\s*)(\d+)')
    if (-not $match.Success) {
        Write-Warning "ServerHostSettings.json 裡沒有 AutoSaveCount 設定，無法調整（不影響開服）。"
        return $null
    }
    $current = [int]$match.Groups[2].Value
    if ($current -le $Shared.autoSaveCount) {
        if ($created) { return "已建立 ServerHostSettings.json（AutoSaveCount = $current）" }
        return $null
    }
    $text = $text.Substring(0, $match.Groups[2].Index) + $Shared.autoSaveCount + $text.Substring($match.Groups[2].Index + $match.Groups[2].Length)
    [System.IO.File]::WriteAllText($target, $text, $script:Utf8NoBom)
    return "已把 AutoSaveCount 從 $current 調成 $($Shared.autoSaveCount)（本機只保留最近 $($Shared.autoSaveCount) 個自動存檔）"
}

function Start-GameServer {
    param([Parameter(Mandatory = $true)]$Config, [Parameter(Mandatory = $true)]$Shared)
    if ($null -ne (Get-ServerProcess $Config)) {
        throw (New-ToolErrorText -What '啟動伺服器' -Reason '伺服器已經在這台電腦上執行了' -Fix '不用再開一次；要關請用選單 2')
    }
    [void](New-Item -ItemType Directory -Path (Join-Path $Config.serverPath 'logs') -Force)
    $env:SteamAppId = '1604030'
    $arguments = '-persistentDataPath .\save-data -serverName "{0}" -saveName "{1}" -logFile ".\logs\VRisingServer.log"' -f $Shared.serverName, $Shared.saveName
    try {
        $process = Start-Process -FilePath (Get-ServerExePath $Config) -ArgumentList $arguments -WorkingDirectory $Config.serverPath -PassThru
    }
    catch {
        throw (New-ToolErrorText -What '啟動伺服器' -Reason 'Windows 無法執行 VRisingServer.exe' `
                -Fix '確認伺服器檔案完整（Steam 驗證檔案完整性），或防毒軟體沒有擋' -Detail $_.Exception.Message)
    }
    Start-Sleep -Seconds 8
    $process.Refresh()
    if ($process.HasExited) {
        throw (New-ToolErrorText -What '啟動伺服器' -Reason '伺服器一啟動就自己關掉了' `
                -Fix "打開 $($Config.serverPath)\logs\VRisingServer.log 看最後幾行的錯誤（常見：連接埠被占用、檔案損壞）")
    }
    return $process
}

function Send-ServerStopSignal {
    # 對伺服器視窗送出 Ctrl+Break，伺服器會先存檔（SaveOnExit）再自己關閉
    param([Parameter(Mandatory = $true)][int]$ProcessId)
    $helper = Join-Path $PSScriptRoot 'send-stop-signal.ps1'
    $arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -ProcessId {1}' -f $helper, $ProcessId
    $helperProcess = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -WindowStyle Hidden -PassThru
    if (-not $helperProcess.WaitForExit(30000)) {
        try { $helperProcess.Kill() } catch { Write-Verbose $_.Exception.Message }
        throw (New-ToolErrorText -What '通知伺服器關閉' -Reason '送出關閉訊號的小程式沒有回應' -Fix '改成手動：點一下伺服器的黑色視窗，按 Ctrl+C（或 Ctrl+Break），等它自己關掉後再選一次選單 2')
    }
    if ($helperProcess.ExitCode -ne 0) {
        throw (New-ToolErrorText -What '通知伺服器關閉' -Reason "無法對伺服器視窗送出關閉訊號（代碼 $($helperProcess.ExitCode)）" `
                -Fix '改成手動：點一下伺服器的黑色視窗，按 Ctrl+C（或 Ctrl+Break），等它自己關掉後再選一次選單 2')
    }
}

function Wait-ServerExit {
    # 等伺服器自己結束。回傳 $true = 已結束，$false = 超過時間還沒結束（不會強制結束）
    param([Parameter(Mandatory = $true)]$Config, [int]$TimeoutSec = 180)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        if ($null -eq (Get-ServerProcess $Config)) { return $true }
        Start-Sleep -Seconds 1
        Write-Host '.' -NoNewline
    }
    return ($null -eq (Get-ServerProcess $Config))
}
