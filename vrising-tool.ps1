# V Rising 輪流開服工具 - 選單主程式（請雙擊 start.bat 執行）
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib\core.ps1')
Initialize-Tool -RepoRoot $PSScriptRoot

# ---------------------------------------------------------------- 畫面小工具

function Write-Info { param([string]$Text) Write-Host $Text }
function Write-Ok { param([string]$Text) Write-Host $Text -ForegroundColor Green }
function Write-Warn { param([string]$Text) Write-Host $Text -ForegroundColor Yellow }
function Write-Fail { param([string]$Text) Write-Host $Text -ForegroundColor Red }
function Write-Step { param([string]$Text) Write-Host "→ $Text" -ForegroundColor Cyan }

function Read-Line {
    # 讀一行輸入；輸入被關閉（視窗關掉）時回傳 $null
    param([string]$Prompt)
    $value = Read-Host $Prompt
    if ($null -eq $value) { return $null }
    return $value.Trim()
}

function Read-Choice {
    # 數字選單：只接受 Valid 裡的值；輸入被關閉時回傳 '0'（取消／離開）
    param([string]$Prompt, [string[]]$Valid)
    $emptyCount = 0
    while ($true) {
        $value = Read-Line $Prompt
        if ($null -eq $value) { return '0' }
        if ($Valid -contains $value) { return $value }
        if ($value -eq '') {
            $emptyCount++
            if ($emptyCount -ge 20) { return '0' }
        }
        Write-Warn "請輸入 $($Valid -join '、') 其中一個數字，再按 Enter。"
    }
}

function Wait-EnterKey {
    [void](Read-Host '按 Enter 回到選單')
}

# ---------------------------------------------------------------- 第一次設定

function Find-DefaultServerPath {
    $candidates = @()
    foreach ($drive in @(Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue)) {
        $candidates += (Join-Path $drive.Root 'SteamLibrary\steamapps\common\VRising\VRising_Server')
        $candidates += (Join-Path $drive.Root 'SteamLibrary\steamapps\common\VRisingDedicatedServer')
        $candidates += (Join-Path $drive.Root 'Program Files (x86)\Steam\steamapps\common\VRising\VRising_Server')
        $candidates += (Join-Path $drive.Root 'Program Files (x86)\Steam\steamapps\common\VRisingDedicatedServer')
    }
    foreach ($candidate in $candidates) {
        if (Test-ServerPathValid $candidate) { return $candidate }
    }
    return $null
}

function Start-FirstTimeSetup {
    Write-Host ''
    Write-Host '===== 第一次使用：建立設定（只需要做一次）=====' -ForegroundColor Cyan
    Write-Info '接下來問你兩個問題，答案會存在這台電腦的 config.json（不會上傳）。'
    Write-Host ''

    $detected = Find-DefaultServerPath
    $serverPath = $null
    while ($null -eq $serverPath) {
        Write-Info '【問題 1】V Rising 伺服器裝在哪個資料夾？（裡面要有 VRisingServer.exe）'
        if ($detected) {
            Write-Info "  偵測到：$detected"
            $answer = Read-Line '  直接按 Enter 使用上面這個，或貼上其他路徑'
            if ($null -eq $answer) { return $null }
            if ($answer -eq '') { $answer = $detected }
        }
        else {
            Write-Info '  小技巧：在檔案總管打開那個資料夾，點上方網址列，複製後在這裡按右鍵貼上。'
            $answer = Read-Line '  請貼上路徑'
            if ($null -eq $answer) { return $null }
        }
        $answer = $answer.Trim('"').Trim()
        if (Test-ServerPathValid $answer) {
            $serverPath = $answer
        }
        else {
            Write-Fail "  在「$answer」裡找不到 VRisingServer.exe，請再確認一次路徑。"
            if ($answer -eq '') {
                $retry = Read-Choice '  輸入 1 重新輸入，0 離開' @('1', '0')
                if ($retry -eq '0') { return $null }
            }
        }
    }

    $userName = $null
    while ($null -eq $userName) {
        Write-Host ''
        Write-Info '【問題 2】你的名字？（朋友會看到「XXX 正在開」，30 個字以內）'
        $answer = Read-Line '  請輸入名字'
        if ($null -eq $answer) { return $null }
        if (Test-UserNameValid $answer) {
            $userName = $answer
        }
        else {
            Write-Fail '  名字不能是空的、不能超過 30 個字，也不能有 " \ < > | 這些符號。'
            if ($answer -eq '') {
                $retry = Read-Choice '  輸入 1 重新輸入，0 離開' @('1', '0')
                if ($retry -eq '0') { return $null }
            }
        }
    }

    Save-ToolConfig -ServerPath $serverPath -UserName $userName
    Write-Ok "設定完成！已存到 $(Get-ToolPath 'config.json')"
    Write-Info '（之後想改，把 config.json 刪掉再執行一次就會重新問。）'
    return (Read-ToolConfig)
}

# ---------------------------------------------------------------- 共用流程

function Sync-SaveBeforePlay {
    # 開服前確保本機是最新存檔。回傳 $true = 可以繼續，$false = 使用者取消
    param($Config, $Shared, [switch]$DownloadOnly)
    Write-Step '檢查雲端有沒有比較新的存檔...'
    $remoteHead = Get-RemoteSavesHead
    $fingerprint = Get-LocalSaveFingerprint $Config $Shared
    $state = Read-ToolState
    $decision = Get-SyncDecision -RemoteCommit $remoteHead -State $state -LocalFingerprint $fingerprint

    switch ($decision) {
        'NoRemote' {
            Write-Info '雲端還沒有任何存檔（還沒有人上傳過）。'
            if (-not $DownloadOnly -and -not $fingerprint) { Write-Info '本機也沒有存檔，伺服器會建立全新的世界。' }
            return $true
        }
        'UpToDate' {
            $syncedFingerprint = [string](Get-JsonProperty $state 'localFingerprint' '')
            if ($fingerprint -ne $syncedFingerprint) {
                Write-Warn '本機存檔比雲端新（有還沒上傳的進度），沒有下載任何東西。'
                if ($DownloadOnly) { Write-Warn '若要上傳本機進度，請用選單 2。' }
            }
            else {
                Write-Ok '本機已經是最新存檔，不需要下載。'
            }
            return $true
        }
        'Conflict' {
            Update-LocalSavesRef
            Write-Warn '注意：雲端有新的存檔，但這台電腦也有「沒上傳過」的存檔。'
            Write-Info "  雲端最新：$(Get-SavesCommitSummary $remoteHead)"
            Write-Info "  本機最新：$(($fingerprint -split '\|')[0])"
            Write-Info '  1. 用雲端的存檔（本機的會先備份到工具資料夾的 backups）  ← 通常選這個'
            if (-not $DownloadOnly) { Write-Info '  2. 用本機的存檔開服（關服上傳後，雲端那份會被取代）' }
            Write-Info '  0. 取消'
            $valid = @('1', '0')
            if (-not $DownloadOnly) { $valid = @('1', '2', '0') }
            $choice = Read-Choice '請選擇' $valid
            if ($choice -eq '0') { return $false }
            if ($choice -eq '2') {
                Write-Warn '使用本機存檔。'
                return $true
            }
        }
    }

    Write-Step '下載雲端存檔中（約 7MB，請稍等）...'
    $result = Receive-Saves -Config $Config -Shared $Shared -RemoteCommit $remoteHead
    Write-Ok "下載完成：$($result.Summary)"
    if ($result.BackupPath) { Write-Info "原本的本機存檔已備份到：$($result.BackupPath)" }
    Optimize-LocalRepo
    return $true
}

function Unlock-AfterFailure {
    # 開服流程中途失敗時，把剛上的鎖還回去
    param([string]$UserName, [string]$Why, $Lock)
    Write-Step '把鎖還回去...'
    try {
        [void](Unlock-Server -Message "解鎖：$UserName 於 $(Get-NowText) 開服未成功（$Why）" -ExpectedLock $Lock)
        Write-Ok '已解鎖，其他人可以開服。'
    }
    catch {
        Write-Fail $_.Exception.Message
        Write-Fail '鎖沒有成功還回去！請稍後用選單 5「強制解鎖」把自己的鎖解掉。'
    }
}

# ---------------------------------------------------------------- 1. 開伺服器

function Invoke-OpenServer {
    param($Config, $Shared)
    if ($null -ne (Get-ServerProcess $Config)) {
        Write-Warn '伺服器已經在這台電腦上執行了，不需要再開。要關請選 2。'
        return
    }
    Write-Step '向 GitHub 確認有沒有人正在開...'
    $lockResult = Lock-Server -Config $Config
    $resume = $false
    if (-not $lockResult.Acquired) {
        if (Test-LockMine $lockResult.Lock $Config) {
            Write-Warn '鎖是你自己的（上次可能沒有正常關服），直接接著開。'
            $resume = $true
        }
        else {
            Write-Fail "無法開服，因為有人正在開：$(Format-LockText $lockResult.Lock)"
            Write-Info '請等對方關服（選單 2）之後再試。如果對方電腦當機了，和對方確認後可用選單 5 強制解鎖。'
            return
        }
    }
    else {
        Write-Ok "上鎖成功：GitHub 上已記錄「$($Config.userName) 正在開」。"
    }

    try {
        if (-not (Sync-SaveBeforePlay -Config $Config -Shared $Shared)) {
            Write-Warn '已取消開服。'
            if (-not $resume) { Unlock-AfterFailure -UserName $Config.userName -Why '使用者取消' -Lock $lockResult.Lock }
            return
        }
        $note = Set-AutoSaveCount -Config $Config -Shared $Shared
        if ($note) { Write-Info $note }
        Write-Step '啟動伺服器...'
        $process = Start-GameServer -Config $Config -Shared $Shared
    }
    catch {
        Write-Fail $_.Exception.Message
        if (-not $resume) { Unlock-AfterFailure -UserName $Config.userName -Why '發生錯誤' -Lock $lockResult.Lock }
        return
    }
    Write-Ok "伺服器已啟動（程序編號 $($process.Id)），會另外跳出一個黑色視窗，那就是伺服器。"
    Write-Warn '重要：玩完之後請回到這個工具選「2. 關伺服器並上傳存檔」。'
    Write-Warn '      不要直接按伺服器視窗的 X，否則存檔可能損壞，朋友也拿不到進度。'
}

# ---------------------------------------------------------------- 2. 關伺服器並上傳存檔

function Invoke-CloseServer {
    param($Config, $Shared)
    Write-Step '向 GitHub 確認鎖的狀態...'
    Sync-MainBranch
    $lock = Get-LockInfo
    $process = Get-ServerProcess $Config

    if ($null -ne $lock -and -not (Test-LockMine $lock $Config)) {
        Write-Fail "現在的鎖不是你的：$(Format-LockText $lock)。"
        Write-Fail '為了避免蓋掉對方的進度，不會上傳你的存檔。'
        if ($null -ne $process) { Write-Warn '你的電腦上也有伺服器在跑，請先和對方確認是誰該開。' }
        return
    }
    if ($null -eq $lock) {
        Write-Warn 'GitHub 上目前沒有鎖（你可能沒有透過這個工具開服，或鎖被強制解除了）。'
        if ($null -eq $process -and -not (Get-LocalSaveFingerprint $Config $Shared)) {
            Write-Info '伺服器沒有在跑，本機也沒有存檔，沒有東西需要上傳。'
            return
        }
        $decision = Get-SyncDecision -RemoteCommit (Get-RemoteSavesHead) -State (Read-ToolState) -LocalFingerprint (Get-LocalSaveFingerprint $Config $Shared)
        if ($decision -eq 'Download' -or $decision -eq 'Conflict') {
            Write-Fail '警告：雲端有一份「這台電腦沒下載過」的新存檔，很可能是別人後來玩的進度！繼續的話會把它蓋掉。'
        }
        Write-Warn '如果繼續，會把這台電腦的存檔上傳成「最新進度」，取代雲端上的存檔。'
        Write-Info '  1. 我確定這台電腦的存檔是最新的，繼續'
        Write-Info '  0. 取消'
        if ((Read-Choice '請選擇' @('1', '0')) -eq '0') { Write-Info '已取消。'; return }
    }

    if ($null -ne $process) {
        $stopRequestedAt = Get-Date
        Write-Step '通知伺服器存檔並關閉（請伺服器自己存檔後結束，不是強制結束）...'
        Send-ServerStopSignal -ProcessId $process.Id
        Write-Info '等待伺服器存檔並完全結束（通常 10～60 秒）'
        $exited = Wait-ServerExit -Config $Config -TimeoutSec 180
        Write-Host ''
        while (-not $exited) {
            Write-Warn '伺服器過了 3 分鐘還沒結束。為了保護存檔，工具不會強制結束它。'
            Write-Info '  1. 再等 3 分鐘'
            Write-Info '  0. 先不上傳，回選單（伺服器關掉之後再選一次 2 即可）'
            if ((Read-Choice '請選擇' @('1', '0')) -eq '0') { Write-Warn '尚未上傳、尚未解鎖。'; return }
            $exited = Wait-ServerExit -Config $Config -TimeoutSec 180
            Write-Host ''
        }
        Write-Ok '伺服器已完全結束。'
        $saveDir = Get-SaveDirectory $Config $Shared
        $latest = $null
        if ($saveDir) { $latest = Get-LatestSaveFile $saveDir }
        if ($null -eq $latest -or $latest.LastWriteTime -lt $stopRequestedAt.AddSeconds(-5)) {
            Write-Warn '注意：沒有偵測到伺服器在關閉時寫入新的存檔（最新存檔比關服指令還舊）。'
            if ($latest) { Write-Warn "  最新存檔：$($latest.Name)（$($latest.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))）" }
            Write-Info '  1. 還是上傳目前最新的存檔（最多損失最後幾分鐘的進度）'
            Write-Info '  0. 先不上傳，回選單'
            if ((Read-Choice '請選擇' @('1', '0')) -eq '0') { Write-Warn '尚未上傳、尚未解鎖。'; return }
        }
        else {
            Write-Ok "關服存檔已寫入：$($latest.Name)（$($latest.LastWriteTime.ToString('HH:mm:ss'))）"
        }
    }
    else {
        Write-Info '伺服器沒有在執行（已經關了），直接上傳目前最新的存檔。'
    }

    Write-Step '上傳存檔到 GitHub（約 7MB，請稍等）...'
    try {
        $publish = Publish-Saves -Config $Config -Shared $Shared
    }
    catch {
        Write-Fail $_.Exception.Message
        Write-Fail '存檔沒有上傳成功，所以「沒有解鎖」（避免朋友拿到舊進度）。問題排除後再選一次 2 即可。'
        return
    }
    if ($publish.Uploaded) {
        Write-Ok "存檔上傳成功：$($publish.FileName)（紀錄 $($publish.Commit.Substring(0, 7))）"
    }
    else {
        Write-Ok "雲端已經是這份存檔（$($publish.FileName)），不需要重複上傳。"
    }

    Write-Step '解鎖...'
    try {
        $removed = Unlock-Server -Message "解鎖：$($Config.userName) 於 $(Get-NowText) 關伺服器並上傳存檔" -ExpectedLock $lock
    }
    catch {
        Write-Fail $_.Exception.Message
        Write-Fail '存檔已上傳，但「解鎖失敗」。問題排除後再選一次 2（不會重複上傳），或用選單 5。'
        return
    }
    if ($removed) { Write-Ok '已解鎖，換別人可以開服了。' } else { Write-Info '（本來就沒有鎖，不需要解鎖。）' }
    Optimize-LocalRepo
}

# ---------------------------------------------------------------- 3. 只下載最新存檔

function Invoke-DownloadOnly {
    param($Config, $Shared)
    if ($null -ne (Get-ServerProcess $Config)) {
        Write-Fail '伺服器正在這台電腦上執行，現在下載會弄壞存檔。請先用選單 2 關服。'
        return
    }
    Sync-MainBranch
    $lock = Get-LockInfo
    if ($null -ne $lock) {
        Write-Warn "提醒：$(Format-LockText $lock)，正在開伺服器；現在下載到的是對方「開服前」的進度。"
    }
    if (-not (Sync-SaveBeforePlay -Config $Config -Shared $Shared -DownloadOnly)) {
        Write-Info '已取消，沒有變更任何檔案。'
    }
}

# ---------------------------------------------------------------- 4. 查看目前誰在開

function Invoke-ShowStatus {
    param($Config, $Shared)
    Write-Step '向 GitHub 查詢...'
    Sync-MainBranch
    $lock = Get-LockInfo
    if ($null -eq $lock) {
        Write-Ok '目前沒有人在開伺服器，可以開。'
    }
    elseif (Test-LockMine $lock $Config) {
        Write-Warn "目前是「你自己」在開：$(Format-LockText $lock)"
    }
    else {
        Write-Warn "目前有人在開：$(Format-LockText $lock)"
    }
    if ($null -ne (Get-ServerProcess $Config)) { Write-Info '這台電腦：伺服器執行中。' } else { Write-Info '這台電腦：伺服器沒有在執行。' }

    $remoteHead = Get-RemoteSavesHead
    if ($remoteHead) {
        Update-LocalSavesRef
        Write-Info "雲端最新存檔：$(Get-SavesCommitSummary $remoteHead)"
        $decision = Get-SyncDecision -RemoteCommit $remoteHead -State (Read-ToolState) -LocalFingerprint (Get-LocalSaveFingerprint $Config $Shared)
        if ($decision -eq 'UpToDate') { Write-Info '這台電腦的存檔：已是最新。' } else { Write-Info '這台電腦的存檔：比雲端舊（開服時會自動下載，或用選單 3）。' }
    }
    else {
        Write-Info '雲端最新存檔：還沒有人上傳過。'
    }
}

# ---------------------------------------------------------------- 5. 強制解鎖

function Invoke-ForceUnlock {
    param($Config)
    Write-Step '向 GitHub 查詢鎖的狀態...'
    Sync-MainBranch
    $lock = Get-LockInfo
    if ($null -eq $lock) {
        Write-Ok '目前沒有鎖，不需要解鎖。'
        return
    }
    Write-Warn "目前的鎖：$(Format-LockText $lock)"
    Write-Host ''
    Write-Fail '強制解鎖只用在「對方電腦當機、沒辦法正常關服」的時候。'
    Write-Fail '如果對方其實還在開，強制解鎖後兩邊的進度會分岔，其中一邊的進度會消失！'
    Write-Host ''
    Write-Info '【確認 1/3】你真的要強制解鎖嗎？'
    Write-Info '  1. 是，我要強制解鎖'
    Write-Info '  0. 取消'
    if ((Read-Choice '請選擇' @('1', '0')) -ne '1') { Write-Info '已取消，鎖沒有變動。'; return }

    Write-Info "【確認 2/3】你已經聯絡過「$($lock.user)」，確定對方的伺服器已經關了（或當機了）嗎？"
    Write-Info '  1. 是，已經確認過'
    Write-Info '  0. 還沒，取消'
    if ((Read-Choice '請選擇' @('1', '0')) -ne '1') { Write-Info '已取消，鎖沒有變動。'; return }

    Write-Info '【確認 3/3】最後確認：請輸入大寫 UNLOCK 再按 Enter（輸入其他內容則取消）。'
    $typed = Read-Line '請輸入'
    if ($typed -cne 'UNLOCK') { Write-Info '輸入不是 UNLOCK，已取消，鎖沒有變動。'; return }

    $removed = Unlock-Server -Message "強制解鎖：$($Config.userName) 於 $(Get-NowText) 解除 $($lock.user) 的鎖" -ExpectedLock $lock
    if ($removed) {
        Write-Ok '已強制解鎖。'
        Write-Warn "提醒：$($lock.user) 當機前沒上傳的進度不在雲端；下一個開服的人會從雲端最後一份存檔開始。"
    }
    else {
        Write-Info '鎖剛剛已經被解除了，不需要再解。'
    }
}

# ---------------------------------------------------------------- 主選單

function Show-Menu {
    param($Config)
    Write-Host ''
    Write-Host '==============================================' -ForegroundColor Cyan
    Write-Host '   V Rising 輪流開服工具' -ForegroundColor Cyan
    Write-Host "   使用者：$($Config.userName)" -ForegroundColor Cyan
    Write-Host '==============================================' -ForegroundColor Cyan
    Write-Host '  1. 開伺服器'
    Write-Host '  2. 關伺服器並上傳存檔'
    Write-Host '  3. 只下載最新存檔'
    Write-Host '  4. 查看目前誰在開'
    Write-Host '  5. 強制解鎖（當機時用）'
    Write-Host '  0. 離開'
    Write-Host ''
}

function Start-Tool {
    try {
        Test-GitEnvironment
        $config = Read-ToolConfig
        if ($null -eq $config) {
            $config = Start-FirstTimeSetup
            if ($null -eq $config) {
                Write-Warn '尚未完成設定，工具結束。'
                return 1
            }
        }
        Set-GitIdentityIfMissing -UserName $config.userName
    }
    catch {
        Write-Fail $_.Exception.Message
        return 1
    }

    while ($true) {
        Show-Menu $config
        $choice = Read-Choice '請輸入數字後按 Enter' @('1', '2', '3', '4', '5', '0')
        if ($choice -eq '0') {
            if ($null -ne (Get-ServerProcess $config)) {
                Write-Warn '提醒：伺服器還在執行。玩完記得再打開這個工具選 2 關服並上傳存檔。'
            }
            Write-Info '再見！'
            return 0
        }
        Write-Host ''
        try {
            # 每次都重讀 shared.json，pull 之後的新設定才會生效
            $shared = Read-SharedSettings
            switch ($choice) {
                '1' { Invoke-OpenServer -Config $config -Shared $shared }
                '2' { Invoke-CloseServer -Config $config -Shared $shared }
                '3' { Invoke-DownloadOnly -Config $config -Shared $shared }
                '4' { Invoke-ShowStatus -Config $config -Shared $shared }
                '5' { Invoke-ForceUnlock -Config $config }
            }
        }
        catch {
            Write-Fail $_.Exception.Message
        }
        Write-Host ''
        Wait-EnterKey
    }
}

$exitCode = @(Start-Tool) | Select-Object -Last 1
exit [int]$exitCode
