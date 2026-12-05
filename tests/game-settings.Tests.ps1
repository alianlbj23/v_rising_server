# Pester 3.4 tests for the game settings tool. Uses temporary files only; never touches the real server.
$ErrorActionPreference = 'Stop'
$script:RepoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $script:RepoRoot 'lib\game-settings.ps1')

$script:Sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ('vrising-settings-tests-' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $script:Sandbox -Force)
$script:DocPath = Join-Path $script:RepoRoot 'settings-說明.json'
$script:Doc = Read-SettingsDoc $script:DocPath

function New-TestFile {
    param([string]$Name, [string]$Content)
    $path = Join-Path $script:Sandbox $Name
    [System.IO.File]::WriteAllText($path, $Content, (New-Object System.Text.UTF8Encoding($false)))
    return $path
}

Describe 'settings-說明.json' {
    $required = @('DeathContainerPermission', 'Death_DurabilityFactorLoss', 'BloodEssenceYieldModifier', 'CastleBloodEssenceDrainModifier',
        'TeleportBoundItems', 'BatBoundItems', 'InventoryStacksModifier', 'AllWaypointsUnlocked', 'MaterialYieldModifier_Global',
        'CraftRateModifier', 'RefinementRateModifier', 'BuildCostModifier', 'RecipeCostModifier', 'ResearchCostModifier',
        'ServantConvertRateModifier', 'GameModeType', 'CastleDecayRateModifier', 'InactivityKillEnabled', 'DurabilityDrainModifier',
        'SunDamageModifier', 'BloodDrainModifier')
    It 'describes all 21 settings the owner changed, with every required field' {
        foreach ($name in $required) {
            $entry = $script:Doc[$name]
            ($null -ne $entry) | Should Be $true
            ([string](Get-DocField $entry '說明')).Length -gt 5 | Should Be $true
            ([string](Get-DocField $entry '建議值')).Length -gt 0 | Should Be $true
            ($null -ne $entry.PSObject.Properties['預設值']) | Should Be $true
            $hasRange = ($null -ne (Get-DocField $entry '最小值')) -or (@(Get-DocOptionNames $entry).Count -gt 0) -or ((Get-DocField $entry '類型') -match '是或否')
            $hasRange | Should Be $true
        }
    }
    It 'accepts the values the owner currently uses' {
        $current = '{"DeathContainerPermission":"OnlySelf","Death_DurabilityFactorLoss":0.0,"BloodEssenceYieldModifier":2.0,"CastleBloodEssenceDrainModifier":0.5,"TeleportBoundItems":false,"BatBoundItems":true,"InventoryStacksModifier":3.0,"AllWaypointsUnlocked":true,"MaterialYieldModifier_Global":2.0,"CraftRateModifier":2.0,"RefinementRateModifier":2.0,"BuildCostModifier":0.5,"RecipeCostModifier":0.5,"ResearchCostModifier":0.5,"ServantConvertRateModifier":2.0,"GameModeType":"PvE","CastleDecayRateModifier":0.0,"InactivityKillEnabled":false,"DurabilityDrainModifier":0.5,"SunDamageModifier":0.5,"BloodDrainModifier":0.5}' | ConvertFrom-Json
        foreach ($leaf in @(Get-SettingLeaves $current)) {
            $entry = $script:Doc[$leaf.Path]
            $kind = Get-SettingKind (Get-DocField $entry '預設值')
            if ($kind -eq 'null') { $kind = Get-SettingKind $leaf.Value }
            $result = ConvertTo-SettingValue -Kind $kind -Text (Format-SettingValue $leaf.Value) -DocEntry $entry
            "$($leaf.Path): $($result.Error)" | Should Be "$($leaf.Path): "
        }
    }
    It 'has defaults inside their own allowed range and options' {
        foreach ($name in $script:Doc.Keys) {
            $entry = $script:Doc[$name]
            $default = $entry.PSObject.Properties['預設值'].Value
            $kind = Get-SettingKind $default
            if (@('array', 'object', 'null') -contains $kind) { continue }
            $result = ConvertTo-SettingValue -Kind $kind -Text (Format-SettingValue $default) -DocEntry $entry
            "${name}: $($result.Error)" | Should Be "${name}: "
        }
    }
}

Describe 'Reading and flattening settings' {
    It 'treats a missing or empty file as no changes' {
        @(Get-SettingLeaves (Read-SettingsJson -Path (Join-Path $script:Sandbox 'nope.json') -What 'x')).Count | Should Be 0
        @(Get-SettingLeaves (Read-SettingsJson -Path (New-TestFile 'empty.json' '  ') -What 'x')).Count | Should Be 0
    }
    It 'fails clearly on broken JSON and on a required file that is missing' {
        { Read-SettingsJson -Path (New-TestFile 'broken.json' '{ "A": 1, }}') -What '設定檔' } | Should Throw 'JSON'
        { Read-SettingsJson -Path (New-TestFile 'list.json' '[1,2]') -What '設定檔' } | Should Throw '解法'
        { Read-SettingsJson -Path (Join-Path $script:Sandbox 'nope.json') -What '預設值檔' -MustExist } | Should Throw '找不到檔案'
    }
    It 'flattens nested groups into dotted names and keeps arrays as one item' {
        $tree = '{"A":1,"G":{"H":2.5,"I":{"J":true}},"L":[]}' | ConvertFrom-Json
        $leaves = @(Get-SettingLeaves $tree)
        ($leaves | ForEach-Object { $_.Path }) -join ',' | Should Be 'A,G.H,G.I.J,L'
        (Get-SettingValue $tree 'G.I.J').Value | Should Be $true
        (Get-SettingValue $tree 'G.X').Found | Should Be $false
        (Get-SettingValue $tree 'A.B').Found | Should Be $false
    }
    It 'detects value kinds' {
        $tree = '{"a":1,"b":1.0,"c":true,"d":"x","e":[],"f":{},"g":null}' | ConvertFrom-Json
        (@('a', 'b', 'c', 'd', 'e', 'f', 'g') | ForEach-Object { Get-SettingKind $tree.$_ }) -join ',' | Should Be 'int,float,bool,string,array,object,null'
    }
}

Describe 'Changing the settings tree' {
    It 'adds, changes and removes values, creating and pruning groups' {
        $tree = '{"A":1}' | ConvertFrom-Json
        Set-SettingValue $tree 'G.H.I' ([decimal]2)
        Set-SettingValue $tree 'A' 5
        Set-SettingValue $tree 'G.K' $true
        (ConvertTo-SettingsJson $tree) -replace '\s', '' | Should Be '{"A":5,"G":{"H":{"I":2.0},"K":true}}'
        Remove-SettingValue $tree 'G.H.I' | Should Be $true
        (ConvertTo-SettingsJson $tree) -replace '\s', '' | Should Be '{"A":5,"G":{"K":true}}'
        Remove-SettingValue $tree 'G.K' | Should Be $true
        (ConvertTo-SettingsJson $tree) -replace '\s', '' | Should Be '{"A":5}'
        Remove-SettingValue $tree 'Nope' | Should Be $false
        Remove-SettingValue $tree 'A' | Should Be $true
        ConvertTo-SettingsJson $tree | Should Be '{}'
    }
    It 'refuses to write through something that is not a group' {
        $tree = '{"A":1}' | ConvertFrom-Json
        { Set-SettingValue $tree 'A.B' 2 } | Should Throw '不是一個'
    }
    It 'writes JSON in the same layout the server files use' {
        $text = "{`n  `"GameModeType`": `"PvE`",`n  `"BloodDrainModifier`": 0.5,`n  `"CraftRateModifier`": 2.0,`n  `"ClanSize`": 4,`n  `"BatBoundItems`": true,`n  `"G`": {`n    `"H`": 1.0`n  }`n}"
        ConvertTo-SettingsJson ($text | ConvertFrom-Json) | Should Be $text
    }
}

Describe 'Checking typed input' {
    $float = [pscustomobject]@{ '最小值' = 0.25; '最大值' = 5 }
    $enum = $script:Doc['GameModeType']
    It 'accepts good numbers and converts them to the right type' {
        $result = ConvertTo-SettingValue -Kind 'float' -Text ' 2 ' -DocEntry $float
        $result.Ok | Should Be $true
        Format-SettingValue $result.Value | Should Be '2.0'
        (ConvertTo-SettingValue -Kind 'float' -Text '0.5' -DocEntry $float).Value | Should Be 0.5
        (ConvertTo-SettingValue -Kind 'float' -Text '.5' -DocEntry $float).Ok | Should Be $true
        $int = ConvertTo-SettingValue -Kind 'int' -Text '12' -DocEntry $null
        (Get-SettingKind $int.Value) | Should Be 'int'
    }
    It 'rejects text, wrong formats and out-of-range numbers' {
        (ConvertTo-SettingValue -Kind 'float' -Text 'abc' -DocEntry $float).Ok | Should Be $false
        (ConvertTo-SettingValue -Kind 'float' -Text '1,5' -DocEntry $float).Ok | Should Be $false
        (ConvertTo-SettingValue -Kind 'float' -Text '1e3' -DocEntry $float).Ok | Should Be $false
        (ConvertTo-SettingValue -Kind 'float' -Text '' -DocEntry $float).Ok | Should Be $false
        (ConvertTo-SettingValue -Kind 'float' -Text '99' -DocEntry $float).Error | Should Match '太大'
        (ConvertTo-SettingValue -Kind 'float' -Text '0.1' -DocEntry $float).Error | Should Match '太小'
        (ConvertTo-SettingValue -Kind 'int' -Text '2.5' -DocEntry $null).Error | Should Match '整數'
        (ConvertTo-SettingValue -Kind 'int' -Text 'two' -DocEntry $null).Ok | Should Be $false
        (ConvertTo-SettingValue -Kind 'int' -Text '99999999999' -DocEntry $null).Ok | Should Be $false
        (ConvertTo-SettingValue -Kind 'int' -Text '24' -DocEntry $script:Doc['GameTimeModifiers.DayStartHour']).Ok | Should Be $false
    }
    It 'only accepts true/false for yes-no settings and listed names for option settings' {
        (ConvertTo-SettingValue -Kind 'bool' -Text 'true' -DocEntry $null).Value | Should Be $true
        (ConvertTo-SettingValue -Kind 'bool' -Text 'yes' -DocEntry $null).Ok | Should Be $false
        (ConvertTo-SettingValue -Kind 'bool' -Text '1' -DocEntry $null).Ok | Should Be $false
        (ConvertTo-SettingValue -Kind 'string' -Text 'PvE' -DocEntry $enum).Value | Should Be 'PvE'
        (ConvertTo-SettingValue -Kind 'string' -Text 'pve' -DocEntry $enum).Ok | Should Be $false
        (ConvertTo-SettingValue -Kind 'string' -Text 'Coop' -DocEntry $enum).Error | Should Match 'PvP'
        (ConvertTo-SettingValue -Kind 'array' -Text '[]' -DocEntry $null).Ok | Should Be $false
    }
}

Describe 'Backup, save and restore' {
    $path = Join-Path $script:Sandbox 'save\ServerGameSettings.json'
    It 'creates the file without a backup when nothing existed' {
        $tree = '{"BloodDrainModifier":0.5}' | ConvertFrom-Json
        Save-UserSettings -Path $path -Settings $tree | Should Be $null
        (Read-SettingsJson -Path $path -What 'x').BloodDrainModifier | Should Be 0.5
        @(Get-SettingsBackups $path).Count | Should Be 0
    }
    It 'backs up the previous content with a timestamp before every change' {
        $before = [System.IO.File]::ReadAllText($path)
        $tree = Read-SettingsJson -Path $path -What 'x'
        Set-SettingValue $tree 'GameModeType' 'PvE'
        $backup = Save-UserSettings -Path $path -Settings $tree
        (Split-Path -Leaf $backup) | Should Match '^ServerGameSettings\.json\.\d{8}-\d{6}-\d{3}(-\d+)?\.bak$'
        [System.IO.File]::ReadAllText($backup) | Should Be $before
        Set-SettingValue $tree 'ClanSize' 6
        $second = Save-UserSettings -Path $path -Settings $tree
        $second | Should Not Be $backup
        @(Get-SettingsBackups $path).Count | Should Be 2
        (Read-SettingsJson -Path $path -What 'x').ClanSize | Should Be 6
        $newest = @(Get-SettingsBackups $path)[0]
        $newest.FullName | Should Be $second
        ((Get-Date) - (Get-SettingsBackupTime $newest)).TotalMinutes -lt 2 | Should Be $true
    }
    It 'restores the backup automatically when the written file is broken' {
        $before = [System.IO.File]::ReadAllText($path)
        $tree = Read-SettingsJson -Path $path -What 'x'
        Set-SettingValue $tree 'ClanSize' 9
        $message = ''
        try { [void](Save-UserSettings -Path $path -Settings $tree -Serializer { param($node) '{ "broken": ' }) } catch { $message = $_.Exception.Message }
        $message | Should Match '已自動還原'
        [System.IO.File]::ReadAllText($path) | Should Be $before
    }
    It 'restores the backup when the written content differs from what was intended' {
        $before = [System.IO.File]::ReadAllText($path)
        $tree = Read-SettingsJson -Path $path -What 'x'
        { Save-UserSettings -Path $path -Settings $tree -Serializer { param($node) '{ "Other": 1 }' } } | Should Throw '已自動還原'
        [System.IO.File]::ReadAllText($path) | Should Be $before
    }
    It 'restores a chosen backup and keeps the current content as a new backup' {
        $oldest = (Get-SettingsBackups $path | Select-Object -Last 1).FullName
        $current = [System.IO.File]::ReadAllText($path)
        $kept = Restore-SettingsBackup -Path $path -BackupPath $oldest
        [System.IO.File]::ReadAllText($kept) | Should Be $current
        @(Get-SettingLeaves (Read-SettingsJson -Path $path -What 'x')).Count | Should Be 1
    }
    It 'refuses to restore a broken backup and ignores backups it did not make' {
        $broken = New-TestFile 'save\ServerGameSettings.json.20200101-000000.bak' '{ nope'
        $before = [System.IO.File]::ReadAllText($path)
        { Restore-SettingsBackup -Path $path -BackupPath $broken } | Should Throw 'JSON'
        [System.IO.File]::ReadAllText($path) | Should Be $before
        [void](New-TestFile 'save\ServerGameSettings.json.bak' '{}')
        @(Get-SettingsBackups $path | Where-Object { $_.Name -eq 'ServerGameSettings.json.bak' }).Count | Should Be 0
    }
}

Describe 'Comparing with the server log' {
    $logText = @(
        'Loaded ServerGameSettings:', '{', '  "GameModeType": 1,', '  "BloodDrainModifier": 1.0', '}',
        'some other line',
        'Loaded ServerGameSettings:', '{', '  "GameModeType": 0,', '  "DeathContainerPermission": 2,', '  "CastleDamageMode": 2,',
        '  "BloodDrainModifier": 0.5,', '  "ClanSize": 4,', '  "BatBoundItems": true,', '  "GameTimeModifiers": {', '    "DayStartHour": 9', '  }', '}',
        'Final ServerGameSettings Values:', '{', '  "GameModeType": 1', '}'
    ) -join "`r`n"
    $logPath = New-TestFile 'server.log' $logText
    $loaded = Get-LoadedSettingsFromLog $logPath
    It 'reads the last Loaded ServerGameSettings block' {
        $loaded.Found | Should Be $true
        $loaded.Settings.BloodDrainModifier | Should Be 0.5
        $loaded.Settings.GameTimeModifiers.DayStartHour | Should Be 9
    }
    It 'reports applied and not applied values' {
        (Compare-SettingToLoaded -Path 'BloodDrainModifier' -Value ([decimal]0.5) -Loaded $loaded.Settings -DocEntry $null).Status | Should Be 'Applied'
        (Compare-SettingToLoaded -Path 'BloodDrainModifier' -Value ([decimal]0.25) -Loaded $loaded.Settings -DocEntry $null).Status | Should Be 'NotApplied'
        (Compare-SettingToLoaded -Path 'ClanSize' -Value ([decimal]4.0) -Loaded $loaded.Settings -DocEntry $null).Status | Should Be 'Applied'
        (Compare-SettingToLoaded -Path 'BatBoundItems' -Value $false -Loaded $loaded.Settings -DocEntry $null).Status | Should Be 'NotApplied'
        (Compare-SettingToLoaded -Path 'GameTimeModifiers.DayStartHour' -Value 9 -Loaded $loaded.Settings -DocEntry $null).Status | Should Be 'Applied'
    }
    It 'matches option names against the numeric codes in the log' {
        (Compare-SettingToLoaded -Path 'GameModeType' -Value 'PvE' -Loaded $loaded.Settings -DocEntry $script:Doc['GameModeType']).Status | Should Be 'Applied'
        $wrong = Compare-SettingToLoaded -Path 'GameModeType' -Value 'PvP' -Loaded $loaded.Settings -DocEntry $script:Doc['GameModeType']
        $wrong.Status | Should Be 'NotApplied'
        $wrong.LoadedText | Should Match 'PvE'
        (Compare-SettingToLoaded -Path 'DeathContainerPermission' -Value 'OnlySelf' -Loaded $loaded.Settings -DocEntry $script:Doc['DeathContainerPermission']).Status | Should Be 'Applied'
    }
    It 'says it cannot tell when the code of an option is not known, or the setting is not in the log' {
        (Compare-SettingToLoaded -Path 'CastleDamageMode' -Value 'Always' -Loaded $loaded.Settings -DocEntry $script:Doc['CastleDamageMode']).Status | Should Be 'Unknown'
        (Compare-SettingToLoaded -Path 'GameModeType' -Value 'PvE' -Loaded $loaded.Settings -DocEntry $null).Status | Should Be 'Unknown'
        (Compare-SettingToLoaded -Path 'NoSuchSetting' -Value 1 -Loaded $loaded.Settings -DocEntry $null).Status | Should Be 'Unknown'
    }
    It 'explains why when the log is missing, has no block, or the block is unfinished' {
        (Get-LoadedSettingsFromLog (Join-Path $script:Sandbox 'nope.log')).Reason | Should Match '找不到'
        (Get-LoadedSettingsFromLog (New-TestFile 'noblock.log' "hello`r`nworld")).Reason | Should Match '找不到「Loaded'
        (Get-LoadedSettingsFromLog (New-TestFile 'partial.log' "Loaded ServerGameSettings:`r`n{`r`n  `"A`": 1,")).Reason | Should Match '還沒寫完'
    }
}

Remove-Item -LiteralPath $script:Sandbox -Recurse -Force -ErrorAction SilentlyContinue
