# V Rising 遊戲設定工具 - 核心函式（不含選單互動）
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$script:SettingsUtf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:SettingsInvariant = [System.Globalization.CultureInfo]::InvariantCulture
$script:SettingsBackupKeepCount = 20

function New-SettingsErrorText {
    param([string]$What, [string]$Reason, [string]$Fix, [string]$Detail)
    $lines = @("[失敗] $What", "  原因：$Reason", "  解法：$Fix")
    if ($Detail) { $lines += "  詳細訊息：$Detail" }
    return ($lines -join "`n")
}

# ---------------------------------------------------------------- 讀檔

function Read-SettingsJson {
    # 讀一個 JSON 設定檔成物件。檔案不存在或是空的回傳空物件（代表「什麼都沒改」）。
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$What, [switch]$MustExist)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        if ($MustExist) {
            throw (New-SettingsErrorText -What "讀取$What" -Reason "找不到檔案：$Path" -Fix '確認伺服器路徑正確；預設檔不見的話，在 Steam 對伺服器執行「驗證檔案完整性」')
        }
        return (New-Object psobject)
    }
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($text)) { return (New-Object psobject) }
    try {
        $data = $text | ConvertFrom-Json
    }
    catch {
        throw (New-SettingsErrorText -What "讀取$What" -Reason "檔案內容不是正確的 JSON 格式：$Path" `
                -Fix '用選單「還原備份」換回之前的版本，或用記事本修正（常見：少了逗號、多了逗號、引號沒成對）' -Detail $_.Exception.Message)
    }
    if ($null -eq $data -or $data -isnot [System.Management.Automation.PSCustomObject]) {
        throw (New-SettingsErrorText -What "讀取$What" -Reason "檔案最外層不是 { } 物件：$Path" -Fix '用選單「還原備份」換回之前的版本')
    }
    return $data
}

function Read-SettingsDoc {
    # 讀 settings-說明.json，回傳「設定名稱 → 說明資料」的對照表
    param([Parameter(Mandatory = $true)][string]$Path)
    $table = @{}
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $table }
    $data = Read-SettingsJson -Path $Path -What '中文說明檔'
    $section = $data.PSObject.Properties['設定']
    if ($null -eq $section -or $null -eq $section.Value) { return $table }
    foreach ($property in $section.Value.PSObject.Properties) { $table[$property.Name] = $property.Value }
    return $table
}

function Get-DocField {
    param($DocEntry, [string]$Name, $Default = $null)
    if ($null -eq $DocEntry) { return $Default }
    $property = $DocEntry.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) { return $Default }
    return $property.Value
}

function Get-DocOptionNames {
    # 選項類設定可以選的值（照說明檔的順序）；不是選項類回傳空陣列
    param($DocEntry)
    $options = Get-DocField $DocEntry '選項'
    if ($null -eq $options) { return @() }
    return @($options.PSObject.Properties | ForEach-Object { $_.Name })
}

# ---------------------------------------------------------------- 值的型別與格式

function Get-SettingKind {
    # bool / int / float / string / array / object / null
    param($Value)
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [bool]) { return 'bool' }
    if ($Value -is [int] -or $Value -is [long]) { return 'int' }
    if ($Value -is [decimal] -or $Value -is [double] -or $Value -is [single]) { return 'float' }
    if ($Value -is [string]) { return 'string' }
    if ($Value -is [System.Array]) { return 'array' }
    return 'object'
}

function Format-SettingValue {
    # 用 JSON 的寫法顯示一個值（true、2.0、"PvE" 不加引號方便閱讀）
    param($Value)
    switch (Get-SettingKind $Value) {
        'null' { return 'null' }
        'bool' { if ($Value) { return 'true' } else { return 'false' } }
        'int' { return ([long]$Value).ToString($script:SettingsInvariant) }
        'float' { return ([decimal]$Value).ToString('0.0###############', $script:SettingsInvariant) }
        'string' { return [string]$Value }
        'array' { if (@($Value).Count -eq 0) { return '[]（空清單）' } else { return "[$(@($Value).Count) 個項目]" } }
        default { return '{...}' }
    }
}

function ConvertTo-SettingsJson {
    # 把設定物件寫成整齊的 JSON 文字（兩格縮排；小數一定帶小數點，例如 2.0）
    param($Node, [int]$Level = 0)
    $pad = '  ' * $Level
    switch (Get-SettingKind $Node) {
        'null' { return 'null' }
        'bool' { if ($Node) { return 'true' } else { return 'false' } }
        'int' { return ([long]$Node).ToString($script:SettingsInvariant) }
        'float' { return ([decimal]$Node).ToString('0.0###############', $script:SettingsInvariant) }
        'string' { return (ConvertTo-Json -InputObject ([string]$Node) -Compress) }
        'array' {
            if (@($Node).Count -eq 0) { return '[]' }
            return (ConvertTo-Json -InputObject $Node -Compress -Depth 20)
        }
    }
    $properties = @($Node.PSObject.Properties)
    if ($properties.Count -eq 0) { return '{}' }
    $lines = @()
    foreach ($property in $properties) {
        $name = ConvertTo-Json -InputObject ([string]$property.Name) -Compress
        $lines += "$pad  ${name}: $(ConvertTo-SettingsJson -Node $property.Value -Level ($Level + 1))"
    }
    return "{`n" + ($lines -join ",`n") + "`n$pad}"
}

function Test-SettingValuesEqual {
    param($Left, $Right)
    $leftKind = Get-SettingKind $Left
    $rightKind = Get-SettingKind $Right
    $numeric = @('int', 'float')
    if ($numeric -contains $leftKind -and $numeric -contains $rightKind) {
        return ([Math]::Abs([decimal]$Left - [decimal]$Right) -lt [decimal]0.000001)
    }
    if ($leftKind -ne $rightKind) { return $false }
    switch ($leftKind) {
        'null' { return $true }
        'bool' { return ($Left -eq $Right) }
        'string' { return ($Left -ceq $Right) }
        default { return ((ConvertTo-SettingsJson $Left) -ceq (ConvertTo-SettingsJson $Right)) }
    }
}

# ---------------------------------------------------------------- 設定樹的讀寫（名稱用「.」分層）

function Get-SettingLeaves {
    # 把巢狀設定攤平成「名稱 → 值」的清單，例如 GameTimeModifiers.DayStartHour
    param($Node, [string]$Prefix = '')
    $result = @()
    foreach ($property in @($Node.PSObject.Properties)) {
        $path = $Prefix + $property.Name
        if ((Get-SettingKind $property.Value) -eq 'object') {
            $result += @(Get-SettingLeaves -Node $property.Value -Prefix ($path + '.'))
        }
        else {
            $result += [pscustomobject]@{ Path = $path; Value = $property.Value }
        }
    }
    return $result
}

function Get-SettingValue {
    # 回傳 @{ Found; Value }
    param($Node, [Parameter(Mandatory = $true)][string]$Path)
    $current = $Node
    foreach ($part in ($Path -split '\.')) {
        if ($null -eq $current -or (Get-SettingKind $current) -ne 'object') { return [pscustomobject]@{ Found = $false; Value = $null } }
        $property = $current.PSObject.Properties[$part]
        if ($null -eq $property) { return [pscustomobject]@{ Found = $false; Value = $null } }
        $current = $property.Value
    }
    return [pscustomobject]@{ Found = $true; Value = $current }
}

function Set-SettingValue {
    # 寫入一個值；中間缺的層會自動建立
    param($Node, [Parameter(Mandatory = $true)][string]$Path, $Value)
    $parts = $Path -split '\.'
    $current = $Node
    for ($index = 0; $index -lt $parts.Count - 1; $index++) {
        $property = $current.PSObject.Properties[$parts[$index]]
        if ($null -eq $property) {
            $child = New-Object psobject
            $current | Add-Member -NotePropertyName $parts[$index] -NotePropertyValue $child
            $current = $child
        }
        elseif ((Get-SettingKind $property.Value) -ne 'object') {
            throw (New-SettingsErrorText -What "寫入 $Path" -Reason "設定檔裡的 $($parts[$index]) 不是一個 { } 群組" -Fix '用選單「還原備份」換回之前的版本，或用記事本修正這一項')
        }
        else {
            $current = $property.Value
        }
    }
    $last = $parts[$parts.Count - 1]
    if ($null -eq $current.PSObject.Properties[$last]) {
        $current | Add-Member -NotePropertyName $last -NotePropertyValue $Value
    }
    else {
        $current.PSObject.Properties[$last].Value = $Value
    }
}

function Remove-SettingValue {
    # 移除一個值，並清掉因此變空的上層群組。回傳 $true = 有移除
    param($Node, [Parameter(Mandatory = $true)][string]$Path)
    $parts = $Path -split '\.'
    $chain = @($Node)
    $current = $Node
    for ($index = 0; $index -lt $parts.Count - 1; $index++) {
        $property = $current.PSObject.Properties[$parts[$index]]
        if ($null -eq $property -or (Get-SettingKind $property.Value) -ne 'object') { return $false }
        $current = $property.Value
        $chain += $current
    }
    $last = $parts[$parts.Count - 1]
    if ($null -eq $current.PSObject.Properties[$last]) { return $false }
    $current.PSObject.Properties.Remove($last)
    for ($index = $parts.Count - 2; $index -ge 0; $index--) {
        if (@($chain[$index + 1].PSObject.Properties).Count -gt 0) { break }
        $chain[$index].PSObject.Properties.Remove($parts[$index])
    }
    return $true
}

# ---------------------------------------------------------------- 檢查使用者輸入的值

function ConvertTo-SettingValue {
    # 把輸入的文字轉成正確型別並檢查範圍。回傳 @{ Ok; Value; Error }
    # Kind 以「預設值檔」裡那一項的型別為準。
    param(
        [Parameter(Mandatory = $true)][string]$Kind,
        [AllowNull()][AllowEmptyString()][string]$Text,
        $DocEntry
    )
    $fail = { param($message) [pscustomobject]@{ Ok = $false; Value = $null; Error = $message } }
    if ($null -eq $Text) { $Text = '' }
    $clean = $Text.Trim()
    $minimum = Get-DocField $DocEntry '最小值'
    $maximum = Get-DocField $DocEntry '最大值'

    switch ($Kind) {
        'bool' {
            if ($clean -ceq 'true') { return [pscustomobject]@{ Ok = $true; Value = $true; Error = '' } }
            if ($clean -ceq 'false') { return [pscustomobject]@{ Ok = $true; Value = $false; Error = '' } }
            return (& $fail '這一項只能是「是」或「否」。')
        }
        'int' {
            if ($clean -notmatch '^[+-]?\d{1,10}$') { return (& $fail '這一項要填整數（不能有小數點、文字或空白），例如 4。') }
            $number = [long]0
            if (-not [long]::TryParse($clean, [System.Globalization.NumberStyles]::AllowLeadingSign, $script:SettingsInvariant, [ref]$number) `
                    -or $number -lt [int]::MinValue -or $number -gt [int]::MaxValue) {
                return (& $fail '這個數字太大或太小了。')
            }
            $value = [int]$number
        }
        'float' {
            if ($clean -notmatch '^[+-]?(\d{1,12}(\.\d{0,8})?|\.\d{1,8})$') { return (& $fail '這一項要填數字（可以有小數），例如 0.5 或 2。不能有文字。') }
            $number = [decimal]0
            if (-not [decimal]::TryParse($clean, [System.Globalization.NumberStyles]::Float, $script:SettingsInvariant, [ref]$number)) {
                return (& $fail '看不懂這個數字。')
            }
            $value = $number
        }
        'string' {
            $options = @(Get-DocOptionNames $DocEntry)
            if ($options.Count -gt 0) {
                if ($options -cnotcontains $clean) { return (& $fail "這一項只能是：$($options -join '、')（大小寫要一樣）。") }
                return [pscustomobject]@{ Ok = $true; Value = $clean; Error = '' }
            }
            if ($clean -eq '' -or $clean -match '[\x00-\x1F"\\]') { return (& $fail '文字不能是空的，也不能有引號、反斜線或換行。') }
            return [pscustomobject]@{ Ok = $true; Value = $clean; Error = '' }
        }
        default { return (& $fail '這一項是清單或群組，這個工具不支援修改。') }
    }

    if ($null -ne $minimum -and [decimal]$value -lt [decimal]$minimum) {
        return (& $fail "太小了，最小只能填 $(Format-SettingValue $minimum)。")
    }
    if ($null -ne $maximum -and [decimal]$value -gt [decimal]$maximum) {
        return (& $fail "太大了，最大只能填 $(Format-SettingValue $maximum)。")
    }
    return [pscustomobject]@{ Ok = $true; Value = $value; Error = '' }
}

function Format-SettingRange {
    param($DocEntry)
    $minimum = Get-DocField $DocEntry '最小值'
    $maximum = Get-DocField $DocEntry '最大值'
    if ($null -ne $minimum -and $null -ne $maximum) { return "$(Format-SettingValue $minimum) ～ $(Format-SettingValue $maximum)" }
    if ($null -ne $minimum) { return "$(Format-SettingValue $minimum) 以上" }
    if ($null -ne $maximum) { return "$(Format-SettingValue $maximum) 以下" }
    return '沒有限制'
}

# ---------------------------------------------------------------- 備份、寫入、還原

function Get-SettingsBackups {
    # 這個工具做的備份（新的在前）。使用者自己留的 .bak 不算在內。
    param([Parameter(Mandatory = $true)][string]$Path)
    $directory = Split-Path -Parent $Path
    $name = Split-Path -Leaf $Path
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) { return @() }
    $pattern = '^' + [regex]::Escape($name) + '\.\d{8}-\d{6}(-\d+)*\.bak$'
    return @(Get-ChildItem -LiteralPath $directory -File | Where-Object { $_.Name -match $pattern } | Sort-Object Name -Descending)
}

function Get-SettingsBackupTime {
    # 從備份檔名讀出「備份當下的時間」；讀不出來就用檔案時間
    param([Parameter(Mandatory = $true)]$File)
    $match = [regex]::Match($File.Name, '\.(\d{8}-\d{6})(-\d+)*\.bak$')
    $time = [datetime]::MinValue
    if ($match.Success -and [datetime]::TryParseExact($match.Groups[1].Value, 'yyyyMMdd-HHmmss', $script:SettingsInvariant, [System.Globalization.DateTimeStyles]::None, [ref]$time)) {
        return $time
    }
    return $File.LastWriteTime
}

function Backup-SettingsFile {
    # 修改前備份成「檔名.日期-時間.bak」。回傳備份路徑；原檔不存在回傳 $null
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    # 帶毫秒，連續修改時檔名才會照時間排序
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
    $backup = "$Path.$stamp.bak"
    $suffix = 2
    while (Test-Path -LiteralPath $backup) {
        $backup = "$Path.$stamp-$suffix.bak"
        $suffix++
    }
    Copy-Item -LiteralPath $Path -Destination $backup
    foreach ($old in @(Get-SettingsBackups $Path | Select-Object -Skip $script:SettingsBackupKeepCount)) {
        Remove-Item -LiteralPath $old.FullName -Force
    }
    return $backup
}

function Save-UserSettings {
    # 備份 → 寫入 → 重新讀回來驗證。驗證失敗就自動還原備份並丟出錯誤。回傳備份路徑（原本沒有檔案時是 $null）
    # Serializer 參數只給自動測試用（模擬寫壞的情況）。
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Settings,
        [scriptblock]$Serializer = { param($node) ConvertTo-SettingsJson $node }
    )
    $existed = Test-Path -LiteralPath $Path -PathType Leaf
    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) { [void](New-Item -ItemType Directory -Path $directory -Force) }
    $backup = Backup-SettingsFile $Path
    $problem = ''
    try {
        $text = (& $Serializer $Settings) + "`n"
        [System.IO.File]::WriteAllText($Path, $text, $script:SettingsUtf8NoBom)
        $written = Read-SettingsJson -Path $Path -What '剛寫入的設定檔' -MustExist
        if ((ConvertTo-SettingsJson $written) -cne (ConvertTo-SettingsJson $Settings)) { $problem = '寫入後讀回來的內容和預期的不一樣' }
    }
    catch {
        $problem = $_.Exception.Message
    }
    if (-not $problem) { return $backup }

    if ($existed) {
        Copy-Item -LiteralPath $backup -Destination $Path -Force
        $restored = "已自動還原成修改前的內容（備份：$backup）"
    }
    else {
        Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        $restored = '已刪除寫壞的檔案（修改前本來就沒有設定檔）'
    }
    throw (New-SettingsErrorText -What '寫入設定檔' -Reason '寫入後檢查發現檔案有問題' -Fix "$restored。設定沒有變動，請再試一次" -Detail $problem)
}

function Restore-SettingsBackup {
    # 用某個備份蓋回設定檔（蓋之前會先把現在的內容再備份一次）。回傳「現在內容」的備份路徑
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$BackupPath)
    [void](Read-SettingsJson -Path $BackupPath -What '備份檔' -MustExist)
    $current = Backup-SettingsFile $Path
    Copy-Item -LiteralPath $BackupPath -Destination $Path -Force
    return $current
}

# ---------------------------------------------------------------- 伺服器紀錄：實際生效的值

function Get-LoadedSettingsFromLog {
    # 讀伺服器紀錄裡最後一次的「Loaded ServerGameSettings:」區塊。
    # 回傳 @{ Found; Settings; Reason; LogTime }
    param([Parameter(Mandatory = $true)][string]$LogPath)
    $none = { param($reason) [pscustomobject]@{ Found = $false; Settings = $null; Reason = $reason; LogTime = $null } }
    if (-not (Test-Path -LiteralPath $LogPath -PathType Leaf)) {
        return (& $none "找不到伺服器紀錄檔（$LogPath）。伺服器至少要開過一次才會有紀錄。")
    }
    # 伺服器執行中也在寫這個檔，所以用「允許別人同時寫入」的方式讀
    $stream = New-Object System.IO.FileStream($LogPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
        $lines = $reader.ReadToEnd() -split "`r?`n"
    }
    finally {
        $stream.Dispose()
    }
    $start = -1
    for ($index = $lines.Count - 1; $index -ge 0; $index--) {
        if ($lines[$index] -match 'Loaded ServerGameSettings:\s*$') { $start = $index; break }
    }
    if ($start -lt 0) {
        return (& $none '紀錄裡找不到「Loaded ServerGameSettings」區塊（伺服器可能還在啟動中，等一分鐘再試）。')
    }
    $block = @()
    $closed = $false
    for ($index = $start + 1; $index -lt $lines.Count; $index++) {
        $block += $lines[$index]
        if ($lines[$index] -ceq '}') { $closed = $true; break }
    }
    if (-not $closed) { return (& $none '紀錄裡的設定區塊還沒寫完（伺服器正在啟動中，等一分鐘再試）。') }
    try {
        $settings = ($block -join "`n") | ConvertFrom-Json
    }
    catch {
        return (& $none "紀錄裡的設定區塊讀不懂：$($_.Exception.Message)")
    }
    return [pscustomobject]@{ Found = $true; Settings = $settings; Reason = ''; LogTime = (Get-Item -LiteralPath $LogPath).LastWriteTime }
}

function Compare-SettingToLoaded {
    # 比對「我設定的值」和「伺服器紀錄裡實際載入的值」。
    # 回傳 @{ Status = Applied / NotApplied / Unknown; LoadedText; Note }
    param([Parameter(Mandatory = $true)][string]$Path, $Value, $Loaded, $DocEntry)
    $found = Get-SettingValue -Node $Loaded -Path $Path
    if (-not $found.Found) {
        return [pscustomobject]@{ Status = 'Unknown'; LoadedText = ''; Note = '伺服器紀錄裡沒有這一項（名稱可能打錯，或這個版本的伺服器不認得）' }
    }
    $loadedValue = $found.Value
    $loadedText = Format-SettingValue $loadedValue
    # 選項類：紀錄裡印的是數字代號，要用說明檔的「代號」對照
    if ((Get-SettingKind $Value) -eq 'string' -and (Get-SettingKind $loadedValue) -eq 'int') {
        $options = Get-DocField $DocEntry '選項'
        $code = $null
        $loadedName = ''
        if ($null -ne $options) {
            $mine = $options.PSObject.Properties[[string]$Value]
            if ($null -ne $mine) { $code = Get-DocField $mine.Value '代號' }
            foreach ($option in $options.PSObject.Properties) {
                $optionCode = Get-DocField $option.Value '代號'
                if ($null -ne $optionCode -and [int]$optionCode -eq [int]$loadedValue) { $loadedName = $option.Name }
            }
        }
        if ($loadedName) { $loadedText = "$loadedName（代號 $loadedValue）" } else { $loadedText = "代號 $loadedValue" }
        if ($null -eq $code) {
            if ($loadedName -and $loadedName -cne [string]$Value) {
                return [pscustomobject]@{ Status = 'NotApplied'; LoadedText = $loadedText; Note = '' }
            }
            return [pscustomobject]@{ Status = 'Unknown'; LoadedText = $loadedText; Note = "紀錄只印數字代號，說明檔還不知道「$Value」對應哪個數字" }
        }
        if ([int]$code -eq [int]$loadedValue) { return [pscustomobject]@{ Status = 'Applied'; LoadedText = $loadedText; Note = '' } }
        return [pscustomobject]@{ Status = 'NotApplied'; LoadedText = $loadedText; Note = '' }
    }
    if (Test-SettingValuesEqual $Value $loadedValue) {
        return [pscustomobject]@{ Status = 'Applied'; LoadedText = $loadedText; Note = '' }
    }
    return [pscustomobject]@{ Status = 'NotApplied'; LoadedText = $loadedText; Note = '' }
}
