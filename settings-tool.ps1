# V Rising 遊戲設定工具 - 選單主程式（請雙擊 settings.bat 執行）
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib\game-settings.ps1')

$script:DocPath = Join-Path $PSScriptRoot 'settings-說明.json'
$script:ServerPath = $null

# ---------------------------------------------------------------- 畫面小工具

function Write-Info { param([string]$Text) Write-Host $Text }
function Write-Ok { param([string]$Text) Write-Host $Text -ForegroundColor Green }
function Write-Warn { param([string]$Text) Write-Host $Text -ForegroundColor Yellow }
function Write-Fail { param([string]$Text) Write-Host $Text -ForegroundColor Red }
function Write-Title { param([string]$Text) Write-Host "----- $Text -----" -ForegroundColor Cyan }

function Read-Line {
    # 讀一行輸入；輸入被關閉（視窗關掉）時回傳 $null
    param([string]$Prompt)
    $value = Read-Host $Prompt
    if ($null -eq $value) { return $null }
    return $value.Trim()
}

function Read-Number {
    # 讀一個 0 ～ Max 的數字（0 代表取消／返回）。輸入被關閉時回傳 0
    param([string]$Prompt, [int]$Max)
    $emptyCount = 0
    while ($true) {
        $text = Read-Line $Prompt
        if ($null -eq $text) { return 0 }
        if ($text -match '^\d{1,4}$' -and [int]$text -le $Max) { return [int]$text }
        if ($text -eq '') {
            $emptyCount++
            if ($emptyCount -ge 20) { return 0 }
        }
        Write-Warn "請輸入 0 到 $Max 之間的數字，再按 Enter。"
    }
}

function Wait-EnterKey { [void](Read-Host '按 Enter 回到選單') }

# ---------------------------------------------------------------- 找伺服器、各檔案位置

function Test-ServerFolder {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if ($Path.IndexOfAny([System.IO.Path]::GetInvalidPathChars()) -ge 0) { return $false }
    return (Test-Path -LiteralPath (Join-Path $Path 'VRisingServer.exe') -PathType Leaf)
}

function Find-ServerPath {
    # 先用開服工具的 config.json，其次找常見安裝位置，都沒有才問
    $configPath = Join-Path $PSScriptRoot 'config.json'
    if (Test-Path -LiteralPath $configPath -PathType Leaf) {
        try {
            $config = [System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            $candidate = [string]$config.serverPath
            if (Test-ServerFolder $candidate) { return $candidate.TrimEnd('\') }
            Write-Warn "config.json 裡的伺服器路徑找不到 VRisingServer.exe：$candidate"
        }
        catch {
            Write-Warn "config.json 讀不懂，改用其他方式找伺服器：$($_.Exception.Message)"
        }
    }
    foreach ($drive in @(Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue)) {
        foreach ($relative in @('SteamLibrary\steamapps\common\VRising\VRising_Server', 'SteamLibrary\steamapps\common\VRisingDedicatedServer',
                'Program Files (x86)\Steam\steamapps\common\VRising\VRising_Server', 'Program Files (x86)\Steam\steamapps\common\VRisingDedicatedServer')) {
            $candidate = Join-Path $drive.Root $relative
            if (Test-ServerFolder $candidate) { return $candidate }
        }
    }
    for ($try = 0; $try -lt 5; $try++) {
        Write-Info '找不到 V Rising 伺服器。請貼上伺服器資料夾的路徑（裡面要有 VRisingServer.exe），直接按 Enter 離開。'
        $answer = Read-Line '伺服器路徑'
        if ($null -eq $answer -or $answer -eq '') { return $null }
        $answer = $answer.Trim('"').Trim()
        if (Test-ServerFolder $answer) { return $answer.TrimEnd('\') }
        Write-Fail "在「$answer」裡找不到 VRisingServer.exe。"
    }
    return $null
}

function Get-UserSettingsPath { return (Join-Path $script:ServerPath 'save-data\Settings\ServerGameSettings.json') }
function Get-DefaultSettingsPath { return (Join-Path $script:ServerPath 'VRisingServer_Data\StreamingAssets\Settings\ServerGameSettings.json') }
function Get-ServerLogPath { return (Join-Path $script:ServerPath 'logs\VRisingServer.log') }

function Get-ServerStartTime {
    # 這個資料夾的伺服器正在執行的話回傳啟動時間，否則 $null
    $exe = Join-Path $script:ServerPath 'VRisingServer.exe'
    foreach ($process in @(Get-Process -Name 'VRisingServer' -ErrorAction SilentlyContinue)) {
        $path = $null
        try { $path = $process.Path } catch { Write-Verbose "讀不到程序路徑：$($_.Exception.Message)" }
        if ($path -eq $exe) { return $process.StartTime }
    }
    return $null
}

function Get-Context {
    # 每次操作都重新讀檔，確保看到的是最新內容
    $doc = Read-SettingsDoc $script:DocPath
    if ($doc.Count -eq 0) { Write-Warn "找不到中文說明檔（$($script:DocPath)），設定仍可操作，但不會顯示中文說明。" }
    return [pscustomobject]@{
        User     = Read-SettingsJson -Path (Get-UserSettingsPath) -What '你的設定檔'
        Defaults = Read-SettingsJson -Path (Get-DefaultSettingsPath) -What '預設值檔' -MustExist
        Doc      = $doc
    }
}

# ---------------------------------------------------------------- 顯示

function Get-Description {
    param($Context, [string]$Path)
    $entry = $Context.Doc[$Path]
    $text = Get-DocField $entry '說明'
    if ($text) { return [string]$text }
    return '（說明檔還沒有這一項的中文說明）'
}

function Format-ValueWithMeaning {
    # 選項類的值後面附上中文意思，例如 PvE（玩家不能互打，只打怪）
    param($Context, [string]$Path, $Value)
    $text = Format-SettingValue $Value
    if ((Get-SettingKind $Value) -eq 'bool') {
        if ($Value) { return 'true（是）' } else { return 'false（否）' }
    }
    if ((Get-SettingKind $Value) -eq 'string') {
        $options = Get-DocField $Context.Doc[$Path] '選項'
        if ($null -ne $options -and $null -ne $options.PSObject.Properties[[string]$Value]) {
            $meaning = Get-DocField $options.PSObject.Properties[[string]$Value].Value '說明'
            if ($meaning) { return "$text〔$meaning〕" }
        }
    }
    return $text
}

function Format-SettingLine {
    # 「設定名稱 = 目前值（預設值）← 中文功能說明」
    param($Context, [string]$Path, $Value)
    $default = Get-SettingValue -Node $Context.Defaults -Path $Path
    if ($default.Found) { $defaultText = "預設 $(Format-SettingValue $default.Value)" } else { $defaultText = '預設值檔沒有這一項' }
    return "$Path = $(Format-SettingValue $Value)（$defaultText）← $(Get-Description $Context $Path)"
}

function Write-SettingProblems {
    # 檢查一項設定有沒有明顯問題（名稱不存在、型別不對、超出範圍），有就用黃字提醒
    param($Context, [string]$Path, $Value)
    $default = Get-SettingValue -Node $Context.Defaults -Path $Path
    if (-not $default.Found) {
        Write-Warn '      ⚠ 預設值檔裡沒有這個名稱，可能是打錯字，伺服器會忽略它。'
        return
    }
    $kind = Get-SettingKind $default.Value
    if ($kind -eq 'array' -or $kind -eq 'object') { return }
    $check = ConvertTo-SettingValue -Kind $kind -Text (Format-SettingValue $Value) -DocEntry $Context.Doc[$Path]
    if (-not $check.Ok) { Write-Warn "      ⚠ 目前的值有問題：$($check.Error)" }
    elseif (Test-SettingValuesEqual $Value $default.Value) { Write-Info '      （和預設值一樣，可以用「移除設定」拿掉）' }
}

function Show-UserSettings {
    # 列出改過的每一項（帶編號），回傳清單讓其他功能挑選
    param($Context)
    $leaves = @(Get-SettingLeaves $Context.User)
    if ($leaves.Count -eq 0) {
        Write-Info '你的設定檔目前沒有改任何項目，全部都是預設值。'
        return , @()
    }
    $number = 0
    foreach ($leaf in $leaves) {
        $number++
        Write-Host ('{0,3}. ' -f $number) -NoNewline
        Write-Host (Format-SettingLine $Context $leaf.Path $leaf.Value)
        Write-SettingProblems $Context $leaf.Path $leaf.Value
    }
    return , $leaves
}

# ---------------------------------------------------------------- 輸入新值

function Read-NewValue {
    # 依型別引導輸入。回傳 @{ Cancelled; Value }
    param($Context, [string]$Path, $DefaultValue, $CurrentValue, [bool]$HasCurrent)
    $entry = $Context.Doc[$Path]
    $kind = Get-SettingKind $DefaultValue
    $cancelled = [pscustomobject]@{ Cancelled = $true; Value = $null }

    Write-Host ''
    Write-Title $Path
    Write-Info "功能：$(Get-Description $Context $Path)"
    if ($HasCurrent) { Write-Info "目前值：$(Format-ValueWithMeaning $Context $Path $CurrentValue)" }
    Write-Info "預設值：$(Format-ValueWithMeaning $Context $Path $DefaultValue)"
    $recommended = Get-DocField $entry '建議值'
    if ($recommended) { Write-Info "建議值：$recommended" }

    if ($kind -eq 'array' -or $kind -eq 'object' -or $kind -eq 'null') {
        Write-Warn '這一項是清單，格式比較複雜，這個工具不支援修改。'
        return $cancelled
    }
    if ($kind -eq 'bool') {
        Write-Info '請選擇：'
        Write-Info '  1. 是（true）'
        Write-Info '  2. 否（false）'
        Write-Info '  0. 取消'
        $choice = Read-Number '請輸入數字' 2
        if ($choice -eq 0) { return $cancelled }
        return [pscustomobject]@{ Cancelled = $false; Value = ($choice -eq 1) }
    }
    $optionNames = @(Get-DocOptionNames $entry)
    if ($kind -eq 'string' -and $optionNames.Count -gt 0) {
        Write-Info '請選擇：'
        $options = Get-DocField $entry '選項'
        for ($index = 0; $index -lt $optionNames.Count; $index++) {
            $meaning = Get-DocField $options.PSObject.Properties[$optionNames[$index]].Value '說明' ''
            Write-Info ('  {0}. {1}  {2}' -f ($index + 1), $optionNames[$index], $meaning)
        }
        Write-Info '  0. 取消'
        $choice = Read-Number '請輸入數字' $optionNames.Count
        if ($choice -eq 0) { return $cancelled }
        return [pscustomobject]@{ Cancelled = $false; Value = $optionNames[$choice - 1] }
    }

    if ($kind -eq 'int') { $hint = '整數' } elseif ($kind -eq 'float') { $hint = '數字，可以有小數' } else { $hint = '文字' }
    Write-Info "可填範圍：$(Format-SettingRange $entry)（$hint）"
    for ($try = 0; $try -lt 10; $try++) {
        $text = Read-Line '請輸入新的值（直接按 Enter 取消）'
        if ($null -eq $text -or $text -eq '') { return $cancelled }
        $result = ConvertTo-SettingValue -Kind $kind -Text $text -DocEntry $entry
        if ($result.Ok) { return [pscustomobject]@{ Cancelled = $false; Value = $result.Value } }
        Write-Fail "不能用這個值：$($result.Error)"
    }
    Write-Warn '錯太多次了，先取消。'
    return $cancelled
}

function Save-AndReport {
    param($Settings, [string]$DoneText)
    $backup = Save-UserSettings -Path (Get-UserSettingsPath) -Settings $Settings
    Write-Ok $DoneText
    if ($backup) { Write-Info "修改前的內容已備份：$(Split-Path -Leaf $backup)（選單 6 可以還原）" }
    Write-RestartReminder
}

function Write-RestartReminder {
    Write-Host ''
    Write-Warn '★ 要重開伺服器才會生效！'
    if ($null -ne (Get-ServerStartTime)) {
        Write-Warn '  伺服器現在正在執行：請用 start.bat 選 2 關服，再選 1 重開。'
    }
    else {
        Write-Info '  伺服器現在沒有在開，下次用 start.bat 選 1 開服時就會套用。'
    }
    Write-Info '  重開後可以用選單 5「確認是否生效」檢查。'
}

# ---------------------------------------------------------------- 1. 查看目前設定

function Invoke-ViewSettings {
    $context = Get-Context
    Write-Title '你改過的設定'
    Write-Info '格式：設定名稱 = 目前值（預設值）← 功能說明'
    Write-Host ''
    $leaves = Show-UserSettings $context
    Write-Host ''
    Write-Info "共 $($leaves.Count) 項。沒列在這裡的項目都是用預設值。"
    Write-Info "設定檔位置：$(Get-UserSettingsPath)"
}

# ---------------------------------------------------------------- 2. 新增設定

function Invoke-AddSetting {
    $context = Get-Context
    $changed = @{}
    foreach ($leaf in @(Get-SettingLeaves $context.User)) { $changed[$leaf.Path] = $true }
    $available = @(Get-SettingLeaves $context.Defaults | Where-Object {
            -not $changed.ContainsKey($_.Path) -and @('array', 'object', 'null') -notcontains (Get-SettingKind $_.Value)
        })
    if ($available.Count -eq 0) {
        Write-Info '所有可以改的項目你都已經改過了。要調整請用選單 3「修改設定」。'
        return
    }
    # 先選分類，清單才不會太長
    $categories = @()
    foreach ($leaf in $available) {
        $category = [string](Get-DocField $context.Doc[$leaf.Path] '分類' '其他')
        if ($categories -notcontains $category) { $categories += $category }
    }
    Write-Title '新增設定：先選分類'
    for ($index = 0; $index -lt $categories.Count; $index++) {
        $count = @($available | Where-Object { [string](Get-DocField $context.Doc[$_.Path] '分類' '其他') -eq $categories[$index] }).Count
        Write-Info ('{0,3}. {1}（{2} 項）' -f ($index + 1), $categories[$index], $count)
    }
    Write-Info '  0. 取消'
    $choice = Read-Number '請輸入數字' $categories.Count
    if ($choice -eq 0) { Write-Info '已取消。'; return }
    $category = $categories[$choice - 1]
    $items = @($available | Where-Object { [string](Get-DocField $context.Doc[$_.Path] '分類' '其他') -eq $category })

    Write-Host ''
    Write-Title "新增設定：$category"
    for ($index = 0; $index -lt $items.Count; $index++) {
        Write-Info ('{0,3}. {1}（預設 {2}）← {3}' -f ($index + 1), $items[$index].Path, (Format-SettingValue $items[$index].Value), (Get-Description $context $items[$index].Path))
    }
    Write-Info '  0. 取消'
    $choice = Read-Number '要新增哪一項？請輸入數字' $items.Count
    if ($choice -eq 0) { Write-Info '已取消。'; return }
    $item = $items[$choice - 1]

    $answer = Read-NewValue -Context $context -Path $item.Path -DefaultValue $item.Value -CurrentValue $null -HasCurrent $false
    if ($answer.Cancelled) { Write-Info '已取消，設定沒有變動。'; return }
    if (Test-SettingValuesEqual $answer.Value $item.Value) {
        Write-Warn '這個值和預設值一樣，不需要寫進設定檔，所以沒有變動。'
        return
    }
    Set-SettingValue -Node $context.User -Path $item.Path -Value $answer.Value
    Save-AndReport -Settings $context.User -DoneText "已新增：$($item.Path) = $(Format-ValueWithMeaning $context $item.Path $answer.Value)"
}

# ---------------------------------------------------------------- 3. 修改設定

function Invoke-EditSetting {
    $context = Get-Context
    Write-Title '修改設定：選一個已經改過的項目'
    $leaves = Show-UserSettings $context
    if ($leaves.Count -eq 0) { Write-Info '要新增項目請用選單 2。'; return }
    Write-Info '  0. 取消'
    $choice = Read-Number '要修改哪一項？請輸入數字' $leaves.Count
    if ($choice -eq 0) { Write-Info '已取消。'; return }
    $leaf = $leaves[$choice - 1]
    $default = Get-SettingValue -Node $context.Defaults -Path $leaf.Path
    if (-not $default.Found) {
        Write-Fail '預設值檔裡沒有這個名稱（可能是打錯字），工具不知道它該填什麼型別，所以不能修改。建議用選單 4 移除它。'
        return
    }
    $answer = Read-NewValue -Context $context -Path $leaf.Path -DefaultValue $default.Value -CurrentValue $leaf.Value -HasCurrent $true
    if ($answer.Cancelled) { Write-Info '已取消，設定沒有變動。'; return }
    if (Test-SettingValuesEqual $answer.Value $leaf.Value) {
        Write-Info '新的值和目前的值一樣，設定沒有變動。'
        return
    }
    Set-SettingValue -Node $context.User -Path $leaf.Path -Value $answer.Value
    Save-AndReport -Settings $context.User -DoneText "已修改：$($leaf.Path) 從 $(Format-SettingValue $leaf.Value) 改成 $(Format-ValueWithMeaning $context $leaf.Path $answer.Value)"
    if (Test-SettingValuesEqual $answer.Value $default.Value) {
        Write-Info '（提醒：這個值和預設值一樣，也可以用選單 4 把這一項移除。）'
    }
}

# ---------------------------------------------------------------- 4. 移除設定

function Invoke-RemoveSetting {
    $context = Get-Context
    Write-Title '移除設定：選一個項目，讓它恢復預設值'
    $leaves = Show-UserSettings $context
    if ($leaves.Count -eq 0) { return }
    Write-Info '  0. 取消'
    $choice = Read-Number '要移除哪一項？請輸入數字' $leaves.Count
    if ($choice -eq 0) { Write-Info '已取消。'; return }
    $leaf = $leaves[$choice - 1]
    $default = Get-SettingValue -Node $context.Defaults -Path $leaf.Path
    if ($default.Found) { $after = "恢復成預設值 $(Format-SettingValue $default.Value)" } else { $after = '從設定檔消失' }
    Write-Host ''
    Write-Warn "確定要移除 $($leaf.Path) 嗎？（目前是 $(Format-SettingValue $leaf.Value)，移除後會$after）"
    Write-Info '  1. 確定移除'
    Write-Info '  0. 取消'
    if ((Read-Number '請輸入數字' 1) -ne 1) { Write-Info '已取消，設定沒有變動。'; return }
    if (-not (Remove-SettingValue -Node $context.User -Path $leaf.Path)) {
        Write-Fail '設定檔裡找不到這一項，沒有變動。'
        return
    }
    Save-AndReport -Settings $context.User -DoneText "已移除：$($leaf.Path)（$after）"
}

# ---------------------------------------------------------------- 5. 確認是否生效

function Invoke-VerifyApplied {
    $context = Get-Context
    $leaves = @(Get-SettingLeaves $context.User)
    Write-Title '確認是否生效：比對伺服器紀錄'
    $loaded = Get-LoadedSettingsFromLog (Get-ServerLogPath)
    if (-not $loaded.Found) {
        Write-Fail "沒辦法比對：$($loaded.Reason)"
        return
    }
    $settingsFile = Get-UserSettingsPath
    $startTime = Get-ServerStartTime
    if ($null -ne $startTime) {
        Write-Info "伺服器狀態：執行中（$($startTime.ToString('MM-dd HH:mm:ss')) 啟動）。下面是這次啟動時實際載入的值。"
    }
    else {
        Write-Info "伺服器狀態：沒有在執行。下面是「上一次」開服時載入的值（紀錄最後更新：$($loaded.LogTime.ToString('MM-dd HH:mm:ss'))）。"
    }
    if (Test-Path -LiteralPath $settingsFile) {
        $fileTime = (Get-Item -LiteralPath $settingsFile).LastWriteTime
        $reference = $loaded.LogTime
        if ($null -ne $startTime) { $reference = $startTime }
        if ($fileTime -gt $reference) {
            Write-Warn "注意：設定檔在 $($fileTime.ToString('MM-dd HH:mm:ss')) 改過，比伺服器這次啟動還晚，所以最近的修改還沒被讀到。重開伺服器後再確認一次。"
        }
    }
    Write-Host ''
    if ($leaves.Count -eq 0) {
        Write-Info '你的設定檔沒有改任何項目，沒有東西需要比對。'
        return
    }
    $applied = 0
    $notApplied = 0
    $unknown = 0
    foreach ($leaf in $leaves) {
        $result = Compare-SettingToLoaded -Path $leaf.Path -Value $leaf.Value -Loaded $loaded.Settings -DocEntry $context.Doc[$leaf.Path]
        $mine = Format-SettingValue $leaf.Value
        switch ($result.Status) {
            'Applied' {
                $applied++
                Write-Ok "  [已生效] $($leaf.Path) = $mine"
            }
            'NotApplied' {
                $notApplied++
                Write-Fail "  [未生效] $($leaf.Path)：你設定 $mine，伺服器實際用的是 $($result.LoadedText)"
            }
            default {
                $unknown++
                Write-Warn "  [無法判斷] $($leaf.Path) = $mine（$($result.Note)）"
            }
        }
    }
    Write-Host ''
    Write-Info "結果：已生效 $applied 項，未生效 $notApplied 項，無法判斷 $unknown 項。"
    if ($notApplied -gt 0) {
        Write-Warn '有未生效的項目：通常是改完還沒重開伺服器。用 start.bat 選 2 關服、再選 1 重開，然後再確認一次。'
    }
    elseif ($unknown -eq 0) {
        Write-Ok '全部都已生效。'
    }
}

# ---------------------------------------------------------------- 6. 還原備份

function Invoke-RestoreBackup {
    $path = Get-UserSettingsPath
    $backups = @(Get-SettingsBackups $path)
    Write-Title '還原備份'
    if ($backups.Count -eq 0) {
        Write-Info '還沒有任何備份（用這個工具修改設定時才會自動產生）。'
        return
    }
    $shown = @($backups | Select-Object -First 15)
    for ($index = 0; $index -lt $shown.Count; $index++) {
        $count = '讀不懂'
        try { $count = "$(@(Get-SettingLeaves (Read-SettingsJson -Path $shown[$index].FullName -What '備份檔')).Count) 項設定" }
        catch { Write-Verbose "備份檔讀不懂：$($_.Exception.Message)" }
        Write-Info ('{0,3}. {1} 修改前的內容（{2}）' -f ($index + 1), (Get-SettingsBackupTime $shown[$index]).ToString('yyyy-MM-dd HH:mm:ss'), $count)
    }
    Write-Info '  0. 取消'
    Write-Info '（最上面是最近一次修改前的樣子。）'
    $choice = Read-Number '要還原成哪一筆？請輸入數字' $shown.Count
    if ($choice -eq 0) { Write-Info '已取消。'; return }
    $backup = $shown[$choice - 1]
    Write-Warn "確定要把設定檔換回 $((Get-SettingsBackupTime $backup).ToString('yyyy-MM-dd HH:mm:ss')) 修改前的內容嗎？（現在的內容會先再備份一次）"
    Write-Info '  1. 確定還原'
    Write-Info '  0. 取消'
    if ((Read-Number '請輸入數字' 1) -ne 1) { Write-Info '已取消，設定沒有變動。'; return }
    $current = Restore-SettingsBackup -Path $path -BackupPath $backup.FullName
    Write-Ok '已還原。'
    if ($current) { Write-Info "還原前的內容也備份了：$(Split-Path -Leaf $current)" }
    Write-RestartReminder
}

# ---------------------------------------------------------------- 主選單

function Show-Menu {
    Write-Host ''
    Write-Host '==============================================' -ForegroundColor Cyan
    Write-Host '   V Rising 遊戲設定工具' -ForegroundColor Cyan
    Write-Host '==============================================' -ForegroundColor Cyan
    Write-Host '  1. 查看目前設定'
    Write-Host '  2. 新增設定'
    Write-Host '  3. 修改設定'
    Write-Host '  4. 移除設定（恢復預設值）'
    Write-Host '  5. 確認是否生效'
    Write-Host '  6. 還原備份'
    Write-Host '  0. 離開'
    Write-Host ''
}

function Start-SettingsTool {
    try {
        $script:ServerPath = Find-ServerPath
    }
    catch {
        Write-Fail $_.Exception.Message
        return 1
    }
    if ($null -eq $script:ServerPath) {
        Write-Warn '沒有伺服器路徑，工具結束。'
        return 1
    }
    Write-Info "伺服器位置：$($script:ServerPath)"

    while ($true) {
        Show-Menu
        $choice = Read-Number '請輸入數字後按 Enter' 6
        if ($choice -eq 0) {
            Write-Info '再見！'
            return 0
        }
        Write-Host ''
        try {
            switch ($choice) {
                1 { Invoke-ViewSettings }
                2 { Invoke-AddSetting }
                3 { Invoke-EditSetting }
                4 { Invoke-RemoveSetting }
                5 { Invoke-VerifyApplied }
                6 { Invoke-RestoreBackup }
            }
        }
        catch {
            Write-Fail $_.Exception.Message
        }
        Write-Host ''
        Wait-EnterKey
    }
}

$exitCode = @(Start-SettingsTool) | Select-Object -Last 1
exit [int]$exitCode
