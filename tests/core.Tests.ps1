# Pester 3.4 tests (built into Windows). Run: tests\run-tests.bat
# Uses a throw-away local bare repo as "GitHub"; never touches the real repo or the real server.
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'lib\core.ps1')

$script:Sandbox = Join-Path ([System.IO.Path]::GetTempPath()) ('vrising-tests-' + [guid]::NewGuid().ToString('N'))

function Invoke-TestGit {
    param([string]$WorkDir, [string[]]$Arguments)
    $result = Invoke-Git -Arguments $Arguments -WorkDir $WorkDir
    if ($result.ExitCode -ne 0) { throw "test git failed: $($result.Command) => $($result.StdErr)" }
    return $result.StdOut
}

function New-FakeServer {
    param([string]$Name, [switch]$WithSaves)
    $root = Join-Path $script:Sandbox $Name
    [void](New-Item -ItemType Directory -Path $root -Force)
    [System.IO.File]::WriteAllText((Join-Path $root 'VRisingServer.exe'), 'fake')
    $defaults = Join-Path $root 'VRisingServer_Data\StreamingAssets\Settings'
    [void](New-Item -ItemType Directory -Path $defaults -Force)
    [System.IO.File]::WriteAllText((Join-Path $defaults 'ServerHostSettings.json'), "{`n  `"Name`": `"x`",`n  `"AutoSaveCount`": 10,`n  `"AutoSaveInterval`": 120`n}`n")
    if ($WithSaves) {
        $saveDir = Join-Path $root 'save-data\Saves\v4\world1'
        [void](New-Item -ItemType Directory -Path (Join-Path $saveDir '.TEMP') -Force)
        [void](New-Item -ItemType Directory -Path (Join-Path $root 'save-data\Settings') -Force)
        [void](New-Item -ItemType Directory -Path (Join-Path $root 'logs') -Force)
        [System.IO.File]::WriteAllText((Join-Path $root 'logs\VRisingServer.log'), 'log')
        [System.IO.File]::WriteAllText((Join-Path $saveDir 'SessionId.json'), '"abc"')
        [System.IO.File]::WriteAllText((Join-Path $root 'save-data\Settings\adminlist.txt'), "111`r`n")
        Add-FakeSave -ServerRoot $root -Number 0 -Content 'save-zero'
        Add-FakeSave -ServerRoot $root -Number 1 -Content 'save-one'
    }
    return $root
}

function Add-FakeSave {
    param([string]$ServerRoot, [int]$Number, [string]$Content)
    $path = Join-Path $ServerRoot "save-data\Saves\v4\world1\AutoSave_$Number.save.gz"
    [System.IO.File]::WriteAllBytes($path, [System.Text.Encoding]::UTF8.GetBytes($Content))
    # Higher number = newer, and always newer than files a download just wrote
    (Get-Item -LiteralPath $path).LastWriteTimeUtc = [datetime]::UtcNow.AddMinutes($Number)
}

function New-TestClone {
    param([string]$Name)
    $path = Join-Path $script:Sandbox $Name
    [void](Invoke-TestGit -WorkDir $script:Sandbox -Arguments @('clone', '--quiet', (Join-Path $script:Sandbox 'origin.git'), $path))
    [void](Invoke-TestGit -WorkDir $path -Arguments @('config', 'user.name', $Name))
    [void](Invoke-TestGit -WorkDir $path -Arguments @('config', 'user.email', "$Name@example.invalid"))
    return $path
}

# --- sandbox: bare "GitHub" + two players' clones + two fake servers
[void](New-Item -ItemType Directory -Path $script:Sandbox -Force)
[void](Invoke-TestGit -WorkDir $script:Sandbox -Arguments @('init', '--quiet', '--bare', '--initial-branch=main', 'origin.git'))
$seed = Join-Path $script:Sandbox 'seed'
[void](Invoke-TestGit -WorkDir $script:Sandbox -Arguments @('clone', '--quiet', (Join-Path $script:Sandbox 'origin.git'), $seed))
[System.IO.File]::WriteAllText((Join-Path $seed 'shared.json'), '{"serverName":"T","saveName":"world1","autoSaveCount":5,"keepSaveVersions":3}')
[System.IO.File]::WriteAllText((Join-Path $seed '.gitignore'), "config.json`n.state.json`nbackups/`nlogs/`n")
foreach ($arguments in @(@('checkout', '--quiet', '-B', 'main'), @('config', 'user.name', 'seed'), @('config', 'user.email', 'seed@example.invalid'),
        @('add', '.'), @('commit', '--quiet', '-m', 'seed'), @('push', '--quiet', 'origin', 'main'))) {
    [void](Invoke-TestGit -WorkDir $seed -Arguments $arguments)
}
$script:CloneA = New-TestClone 'playerA'
$script:CloneB = New-TestClone 'playerB'
$script:ServerA = New-FakeServer -Name 'serverA' -WithSaves
$script:ServerB = New-FakeServer -Name 'serverB'
$script:ConfigA = [pscustomobject]@{ serverPath = $script:ServerA; userName = '玩家A' }
$script:ConfigB = [pscustomobject]@{ serverPath = $script:ServerB; userName = '玩家B' }

function Use-PlayerA { Initialize-Tool -RepoRoot $script:CloneA }
function Use-PlayerB { Initialize-Tool -RepoRoot $script:CloneB }

Describe 'Input validation and helpers' {
    It 'quotes process arguments with spaces and quotes' {
        ConvertTo-ProcessArgument 'abc' | Should Be 'abc'
        ConvertTo-ProcessArgument 'a b' | Should Be '"a b"'
        ConvertTo-ProcessArgument 'a"b' | Should Be '"a\"b"'
        ConvertTo-ProcessArgument 'C:\dir with space\' | Should Be '"C:\dir with space\\"'
        ConvertTo-ProcessArgument '' | Should Be '""'
    }
    It 'accepts normal user names and rejects bad ones' {
        Test-UserNameValid '小明' | Should Be $true
        Test-UserNameValid '' | Should Be $false
        Test-UserNameValid 'a"b' | Should Be $false
        Test-UserNameValid ('x' * 31) | Should Be $false
    }
    It 'validates the server path by looking for VRisingServer.exe' {
        Test-ServerPathValid $script:ServerA | Should Be $true
        Test-ServerPathValid (Join-Path $script:Sandbox 'nope') | Should Be $false
        Test-ServerPathValid '' | Should Be $false
    }
    It 'returns null config when config.json is missing and throws when it is invalid' {
        Use-PlayerA
        Read-ToolConfig | Should Be $null
        [System.IO.File]::WriteAllText((Join-Path $script:CloneA 'config.json'), '{"serverPath":"C:\\nope-not-here","userName":"A"}')
        { Read-ToolConfig } | Should Throw 'VRisingServer.exe'
        [System.IO.File]::WriteAllText((Join-Path $script:CloneA 'config.json'), '{ this is not json')
        { Read-ToolConfig } | Should Throw 'JSON'
        Save-ToolConfig -ServerPath $script:ServerA -UserName '玩家A'
        (Read-ToolConfig).userName | Should Be '玩家A'
        Remove-Item -LiteralPath (Join-Path $script:CloneA 'config.json')
    }
    It 'rejects unsafe shared settings' {
        Use-PlayerA
        $path = Join-Path $script:CloneA 'shared.json'
        $original = [System.IO.File]::ReadAllText($path)
        try {
            [System.IO.File]::WriteAllText($path, '{"serverName":"T","saveName":"bad name\"","autoSaveCount":5,"keepSaveVersions":3}')
            { Read-SharedSettings } | Should Throw 'saveName'
            [System.IO.File]::WriteAllText($path, '{"serverName":"T","saveName":"world1","autoSaveCount":0,"keepSaveVersions":3}')
            { Read-SharedSettings } | Should Throw 'autoSaveCount'
        }
        finally { [System.IO.File]::WriteAllText($path, $original) }
        (Read-SharedSettings).keepSaveVersions | Should Be 3
    }
}

Describe 'Get-SyncDecision' {
    $state = [pscustomobject]@{ lastSyncedCommit = 'aaa'; localFingerprint = 'f1' }
    It 'NoRemote when the cloud has no save' { Get-SyncDecision -RemoteCommit $null -State $null -LocalFingerprint 'f1' | Should Be 'NoRemote' }
    It 'UpToDate when the cloud did not change' { Get-SyncDecision -RemoteCommit 'aaa' -State $state -LocalFingerprint 'f2' | Should Be 'UpToDate' }
    It 'Download when there is no local save' { Get-SyncDecision -RemoteCommit 'bbb' -State $null -LocalFingerprint '' | Should Be 'Download' }
    It 'Download when local is unchanged since last sync' { Get-SyncDecision -RemoteCommit 'bbb' -State $state -LocalFingerprint 'f1' | Should Be 'Download' }
    It 'Conflict when both sides changed' { Get-SyncDecision -RemoteCommit 'bbb' -State $state -LocalFingerprint 'f2' | Should Be 'Conflict' }
    It 'Conflict when local save was never synced' { Get-SyncDecision -RemoteCommit 'bbb' -State $null -LocalFingerprint 'f1' | Should Be 'Conflict' }
}

Describe 'Git failure explanations' {
    It 'explains common failures in plain words' {
        $make = { param($err) [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = $err; TimedOut = $false; Command = 'git x' } }
        (Get-GitFailureHint (& $make 'git@github.com: Permission denied (publickey).')).Reason | Should Match '登入'
        (Get-GitFailureHint (& $make 'fatal: unable to access: Could not resolve host: github.com')).Reason | Should Match '網路'
        (Get-GitFailureHint (& $make '! [rejected] main -> main (fetch first)')).Reason | Should Match '先一步'
        (Get-GitFailureHint (& $make 'remote: Repository not found.')).Reason | Should Match '權限'
        (Get-GitFailureHint (& $make 'something odd')).Fix | Should Match '截圖'
        (Get-GitFailureHint ([pscustomobject]@{ ExitCode = -1; StdOut = ''; StdErr = ''; TimedOut = $true; Command = 'git x' })).Reason | Should Match '沒有回應'
    }
    It 'throws a readable error with reason and fix when the remote is unreachable' {
        $broken = Join-Path $script:Sandbox 'broken'
        [void](Invoke-TestGit -WorkDir $script:Sandbox -Arguments @('clone', '--quiet', (Join-Path $script:Sandbox 'origin.git'), $broken))
        [void](Invoke-TestGit -WorkDir $broken -Arguments @('remote', 'set-url', 'origin', (Join-Path $script:Sandbox 'does-not-exist.git')))
        Initialize-Tool -RepoRoot $broken
        $message = ''
        try { Sync-MainBranch } catch { $message = $_.Exception.Message }
        $message | Should Match '原因：'
        $message | Should Match '解法：'
        $message | Should Match 'Git 原始訊息'
    }
    It 'reports a timeout instead of hanging' {
        Use-PlayerA
        $result = Invoke-Git -Arguments @('-c', 'alias.wait=!sleep 20', 'wait') -TimeoutSec 2
        $result.TimedOut | Should Be $true
    }
}

Describe 'Local save handling' {
    $shared = [pscustomobject]@{ serverName = 'T'; saveName = 'world1'; autoSaveCount = 5; keepSaveVersions = 3 }
    It 'picks the newest autosave' {
        (Get-LatestSaveFile (Join-Path $script:ServerA 'save-data\Saves\v4\world1')).Name | Should Be 'AutoSave_1.save.gz'
    }
    It 'returns null when there is no save' {
        Get-SaveDirectory $script:ConfigB $shared | Should Be $null
        Get-LocalSaveFingerprint $script:ConfigB $shared | Should Be ''
    }
    It 'snapshots only the newest save plus settings, never logs' {
        $target = Join-Path $script:Sandbox 'snapshot'
        [System.IO.File]::WriteAllText((Join-Path $script:ServerA 'save-data\Settings\ServerGameSettings.json.20260101-000000.bak'), '{}')
        [void](New-SaveSnapshot -Config $script:ConfigA -Shared $shared -Destination $target)
        $files = @(Get-ChildItem -LiteralPath $target -File -Recurse | ForEach-Object { $_.FullName.Substring($target.Length + 1) } | Sort-Object)
        ($files -join ';') | Should Be 'Saves\v4\world1\AutoSave_1.save.gz;Saves\v4\world1\SessionId.json;Settings\adminlist.txt'
    }
    It 'throws a clear error when snapshotting without any save' {
        { New-SaveSnapshot -Config $script:ConfigB -Shared $shared -Destination (Join-Path $script:Sandbox 'snapshot-empty') } | Should Throw '找不到存檔'
    }
    It 'creates host settings and lowers AutoSaveCount, keeping other content' {
        Set-AutoSaveCount -Config $script:ConfigA -Shared $shared | Should Match '10 調成 5'
        $text = [System.IO.File]::ReadAllText((Join-Path $script:ServerA 'save-data\Settings\ServerHostSettings.json'))
        $text | Should Match '"AutoSaveCount": 5,'
        $text | Should Match '"AutoSaveInterval": 120'
        Set-AutoSaveCount -Config $script:ConfigA -Shared $shared | Should Be $null
    }
}

Describe 'Lock' {
    It 'lets the first player lock and blocks the second' {
        Use-PlayerA
        $first = Lock-Server -Config $script:ConfigA
        $first.Acquired | Should Be $true
        Invoke-TestGit -WorkDir $script:CloneA -Arguments @('ls-tree', '--name-only', 'origin/main') | Should Match 'lock\.json'

        Use-PlayerB
        $second = Lock-Server -Config $script:ConfigB
        $second.Acquired | Should Be $false
        $second.Lock.user | Should Be '玩家A'
        Test-LockMine $second.Lock $script:ConfigB | Should Be $false
        Format-LockText $second.Lock | Should Match '玩家A'
    }
    It 'stores a valid connect address in the lock and drops a bad one' {
        Use-PlayerA
        Unlock-Server -Message 'reset' -ExpectedLock (Get-LockInfo) | Should Be $true
        (Lock-Server -Config $script:ConfigA -Address 'evil.example.com:9876').Acquired | Should Be $true
        (Get-LockInfo).address | Should Be ''
        Update-LockAddress -Config $script:ConfigA -Address '100.101.150.6:9876' | Should Be $true
        Update-LockAddress -Config $script:ConfigA -Address '100.101.150.6:9876' | Should Be $false
        Update-LockAddress -Config $script:ConfigA -Address 'not-an-address' | Should Be $false
        Use-PlayerB
        $seen = Lock-Server -Config $script:ConfigB
        $seen.Acquired | Should Be $false
        $seen.Lock.address | Should Be '100.101.150.6:9876'
        Update-LockAddress -Config $script:ConfigB -Address '100.70.1.1:9876' | Should Be $false
        Test-ConnectAddress '100.101.150.6:9876' | Should Be $true
        Test-ConnectAddress '192.168.1.5:9876' | Should Be $false
        Test-ConnectAddress '100.101.150.6:99999' | Should Be $false
        Test-ConnectAddress '100.101.150.6' | Should Be $false
    }
    It 'ignores a tampered address in lock.json' {
        Use-PlayerA
        $path = Join-Path $script:CloneA 'lock.json'
        $original = [System.IO.File]::ReadAllText($path)
        [System.IO.File]::WriteAllText($path, '{"user":"x","machine":"m","startedAt":"t","address":"8.8.8.8:9876 && calc"}')
        (Get-LockInfo).address | Should Be ''
        [System.IO.File]::WriteAllText($path, $original)
    }
    It 'recognises the owner of the lock' {
        Use-PlayerA
        Test-LockMine (Get-LockInfo) $script:ConfigA | Should Be $true
    }
    It 'unlocks and then lets the other player lock' {
        Use-PlayerA
        Unlock-Server -Message 'unlock A' -ExpectedLock (Get-LockInfo) | Should Be $true
        Unlock-Server -Message 'unlock A again' -ExpectedLock $null | Should Be $false
        Use-PlayerB
        (Lock-Server -Config $script:ConfigB).Acquired | Should Be $true
        $stale = [pscustomobject]@{ user = 'someone-else'; machine = 'PC'; startedAt = 'earlier' }
        { Unlock-Server -Message 'wrong owner' -ExpectedLock $stale } | Should Throw '換人'
        { Unlock-Server -Message 'no expectation' -ExpectedLock $null } | Should Throw '換人'
        Test-Path (Join-Path $script:CloneB 'lock.json') | Should Be $true
        Unlock-Server -Message 'unlock B' -ExpectedLock (Get-LockInfo) | Should Be $true
    }
    It 'fails cleanly when two players race for the lock' {
        Use-PlayerA
        Sync-MainBranch
        Use-PlayerB
        Sync-MainBranch
        (Lock-Server -Config $script:ConfigB).Acquired | Should Be $true
        # Player A has not seen B's lock yet (simulates pressing "open" at the same moment)
        Use-PlayerA
        Mock Sync-MainBranch { }
        $before = Invoke-TestGit -WorkDir $script:CloneA -Arguments @('rev-parse', 'HEAD')
        $message = ''
        try { [void](Lock-Server -Config $script:ConfigA) } catch { $message = $_.Exception.Message }
        $message | Should Match '沒有上鎖成功'
        $message | Should Match '解法：'
        Invoke-TestGit -WorkDir $script:CloneA -Arguments @('rev-parse', 'HEAD') | Should Be $before
        Test-Path (Join-Path $script:CloneA 'lock.json') | Should Be $false
        Invoke-TestGit -WorkDir $script:CloneA -Arguments @('status', '--porcelain') | Should Be ''
    }
    It 'cleans up the race test lock' {
        Use-PlayerB
        Unlock-Server -Message 'unlock B' -ExpectedLock (Get-LockInfo) | Should Be $true
    }
}

Describe 'Save upload and download' {
    $shared = [pscustomobject]@{ serverName = 'T'; saveName = 'world1'; autoSaveCount = 5; keepSaveVersions = 3 }
    It 'reports no cloud save before the first upload' {
        Use-PlayerA
        Get-RemoteSavesHead | Should Be $null
    }
    It 'uploads only the newest save and no logs or config' {
        Use-PlayerA
        $result = Publish-Saves -Config $script:ConfigA -Shared $shared
        $result.Uploaded | Should Be $true
        Get-RemoteSavesHead | Should Be $result.Commit
        $tree = (Invoke-TestGit -WorkDir $script:CloneA -Arguments @('ls-tree', '-r', '--name-only', $result.Commit)) -split "`r?`n"
        ($tree -contains 'Saves/v4/world1/AutoSave_1.save.gz') | Should Be $true
        ($tree -contains 'Saves/v4/world1/AutoSave_0.save.gz') | Should Be $false
        @($tree | Where-Object { $_ -match 'log|config\.json|\.TEMP' }).Count | Should Be 0
        (Invoke-TestGit -WorkDir $script:CloneA -Arguments @('log', '-1', '--format=%s', $result.Commit)) | Should Match '玩家A'
    }
    It 'does not upload again when nothing changed' {
        Use-PlayerA
        (Publish-Saves -Config $script:ConfigA -Shared $shared).Uploaded | Should Be $false
    }
    It 'downloads the save byte-for-byte on the other machine' {
        Use-PlayerB
        $head = Get-RemoteSavesHead
        Get-SyncDecision -RemoteCommit $head -State (Read-ToolState) -LocalFingerprint (Get-LocalSaveFingerprint $script:ConfigB $shared) | Should Be 'Download'
        [void](Receive-Saves -Config $script:ConfigB -Shared $shared -RemoteCommit $head)
        $source = Join-Path $script:ServerA 'save-data\Saves\v4\world1\AutoSave_1.save.gz'
        $copy = Join-Path $script:ServerB 'save-data\Saves\v4\world1\AutoSave_1.save.gz'
        (Get-FileHash $copy).Hash | Should Be (Get-FileHash $source).Hash
        [System.IO.File]::ReadAllText((Join-Path $script:ServerB 'save-data\Settings\adminlist.txt')) | Should Be "111`r`n"
        Get-SyncDecision -RemoteCommit $head -State (Read-ToolState) -LocalFingerprint (Get-LocalSaveFingerprint $script:ConfigB $shared) | Should Be 'UpToDate'
    }
    It 'replaces old local saves on download and keeps a backup' {
        Use-PlayerB
        Add-FakeSave -ServerRoot $script:ServerB -Number 2 -Content 'progress-by-B'
        [void](Publish-Saves -Config $script:ConfigB -Shared $shared)
        Use-PlayerA
        $head = Get-RemoteSavesHead
        $result = Receive-Saves -Config $script:ConfigA -Shared $shared -RemoteCommit $head
        $names = @(Get-ChildItem (Join-Path $script:ServerA 'save-data\Saves\v4\world1') -File -Filter 'AutoSave_*' | ForEach-Object { $_.Name })
        ($names -join ';') | Should Be 'AutoSave_2.save.gz'
        Test-Path (Join-Path $result.BackupPath 'Saves\v4\world1\AutoSave_1.save.gz') | Should Be $true
        Test-Path (Join-Path $result.BackupPath 'Saves\v4\world1\AutoSave_0.save.gz') | Should Be $true
    }
    It 'keeps only the newest keepSaveVersions commits on the saves branch' {
        Use-PlayerA
        foreach ($number in 3..6) {
            Add-FakeSave -ServerRoot $script:ServerA -Number $number -Content "save-$number"
            (Publish-Saves -Config $script:ConfigA -Shared $shared).Uploaded | Should Be $true
        }
        $head = Get-RemoteSavesHead
        Invoke-TestGit -WorkDir (Join-Path $script:Sandbox 'origin.git') -Arguments @('rev-list', '--count', 'saves') | Should Be '3'
        $subjects = (Invoke-TestGit -WorkDir $script:CloneA -Arguments @('log', '--format=%s', $head)) -split "`r?`n"
        $subjects[0] | Should Match 'AutoSave_6'
        $subjects[2] | Should Match 'AutoSave_4'
    }
    It 'refuses to overwrite cloud saves that changed behind our back' {
        Use-PlayerB
        Add-FakeSave -ServerRoot $script:ServerB -Number 9 -Content 'stale-writer'
        $realHead = Get-RemoteSavesHead
        Mock Get-RemoteSavesHead { return $null }
        $message = ''
        try { [void](Publish-Saves -Config $script:ConfigB -Shared $shared) } catch { $message = $_.Exception.Message }
        $message | Should Match '上傳存檔到 GitHub'
        Invoke-TestGit -WorkDir (Join-Path $script:Sandbox 'origin.git') -Arguments @('rev-parse', 'saves') | Should Be $realHead
    }
    It 'refuses to install an empty snapshot' {
        $empty = Join-Path $script:Sandbox 'empty-snapshot'
        [void](New-Item -ItemType Directory -Path $empty -Force)
        { Install-SaveSnapshot -Config $script:ConfigA -SnapshotDir $empty } | Should Throw '不完整'
    }
}

Describe 'Secure setting and connection address' {
    $server = New-FakeServer -Name 'serverSecure'
    $config = [pscustomobject]@{ serverPath = $server; userName = 'S' }
    $settingsPath = Join-Path $server 'save-data\Settings\ServerHostSettings.json'
    It 'turns Secure true into false and touches nothing else' {
        [void](New-Item -ItemType Directory -Path (Split-Path -Parent $settingsPath) -Force)
        $before = "{`r`n  `"Name`": `"My Server`",`r`n  `"Port`": 9876,`r`n  `"Secure`": true,`r`n  `"ListOnSteam`": false,`r`n  `"Rcon`": { `"Enabled`": false }`r`n}`r`n"
        [System.IO.File]::WriteAllText($settingsPath, $before)
        Set-SecureOff -Config $config | Should Match 'Secure 改成 false'
        [System.IO.File]::ReadAllText($settingsPath) | Should Be $before.Replace('"Secure": true', '"Secure": false')
    }
    It 'adds Authenticate false when missing, flips it when true, and keeps everything else' {
        $before = [System.IO.File]::ReadAllText($settingsPath)
        Set-AuthenticateOff -Config $config | Should Match 'Authenticate 改成 false'
        $json = [System.IO.File]::ReadAllText($settingsPath) | ConvertFrom-Json
        $json.Authenticate | Should Be $false
        $json.Name | Should Be 'My Server'
        $json.Rcon.Enabled | Should Be $false
        Set-AuthenticateOff -Config $config | Should Be $null
        $flipped = [System.IO.File]::ReadAllText($settingsPath).Replace('"Authenticate": false', '"Authenticate": true')
        [System.IO.File]::WriteAllText($settingsPath, $flipped)
        Set-AuthenticateOff -Config $config | Should Match 'false'
        [System.IO.File]::ReadAllText($settingsPath) | Should Be $flipped.Replace('"Authenticate": true', '"Authenticate": false')
        [System.IO.File]::WriteAllText($settingsPath, $before.Replace('"Secure": true', '"Secure": false'))
    }
    It 'does nothing when Secure is already false' {
        $before = [System.IO.File]::ReadAllText($settingsPath)
        Set-SecureOff -Config $config | Should Be $null
        [System.IO.File]::ReadAllText($settingsPath) | Should Be $before
    }
    It 'adds Secure false when the field is missing' {
        [System.IO.File]::WriteAllText($settingsPath, "{`n  `"Port`": 9876`n}`n")
        Set-SecureOff -Config $config | Should Match 'false'
        $json = [System.IO.File]::ReadAllText($settingsPath) | ConvertFrom-Json
        $json.Secure | Should Be $false
        $json.Port | Should Be 9876
    }
    It 'creates the settings file from the server default when missing' {
        Remove-Item -LiteralPath $settingsPath
        [System.IO.File]::WriteAllText((Join-Path $server 'VRisingServer_Data\StreamingAssets\Settings\ServerHostSettings.json'), "{`n  `"Port`": 9876,`n  `"Secure`": true,`n  `"AutoSaveCount`": 10`n}`n")
        Set-SecureOff -Config $config | Should Match 'false'
        ([System.IO.File]::ReadAllText($settingsPath) | ConvertFrom-Json).Secure | Should Be $false
    }
    It 'fails clearly when no settings file can be found at all' {
        $bare = Join-Path $script:Sandbox 'serverBare'
        [void](New-Item -ItemType Directory -Path $bare -Force)
        { Set-SecureOff -Config ([pscustomobject]@{ serverPath = $bare; userName = 'S' }) } | Should Throw '解法'
    }
    It 'reads the game port and falls back to 9876' {
        Get-ServerPort $config | Should Be 9876
        [System.IO.File]::WriteAllText($settingsPath, "{`n  `"Port`": 27015,`n  `"QueryPort`": 27016,`n  `"Secure`": false`n}`n")
        Get-ServerPort $config | Should Be 27015
        [System.IO.File]::WriteAllText($settingsPath, "{`n  `"Port`": 99999`n}`n")
        Get-ServerPort $config | Should Be 9876
        Get-ServerPort ([pscustomobject]@{ serverPath = (Join-Path $script:Sandbox 'nope'); userName = 'S' }) | Should Be 9876
    }
    It 'recognises Tailscale addresses only' {
        Test-TailscaleIPv4 '100.101.150.6' | Should Be $true
        Test-TailscaleIPv4 '100.64.0.1' | Should Be $true
        Test-TailscaleIPv4 '100.128.0.1' | Should Be $false
        Test-TailscaleIPv4 '192.168.1.5' | Should Be $false
        Test-TailscaleIPv4 'fd7a:115c:a1e0::1' | Should Be $false
        Test-TailscaleIPv4 '' | Should Be $false
    }
    It 'picks the IPv4 address from a running Tailscale status' {
        $result = ConvertFrom-TailscaleStatus '{"BackendState":"Running","TailscaleIPs":["fd7a:115c:a1e0::1","100.101.150.6"]}'
        $result.Ip | Should Be '100.101.150.6'
        (ConvertFrom-TailscaleStatus '{"BackendState":"Running","Self":{"TailscaleIPs":["100.70.1.2"]}}').Ip | Should Be '100.70.1.2'
    }
    It 'explains what to do when Tailscale is not usable' {
        $login = ConvertFrom-TailscaleStatus '{"BackendState":"NeedsLogin","TailscaleIPs":null}'
        $login.Ip | Should Be ''
        $login.Reason | Should Match '還沒登入'
        $login.Fix | Should Match 'Log in'
        (ConvertFrom-TailscaleStatus '{"BackendState":"Stopped"}').Fix | Should Match 'Connect'
        (ConvertFrom-TailscaleStatus '{"BackendState":"Starting"}').Reason | Should Match '啟動中'
        (ConvertFrom-TailscaleStatus '{"BackendState":"Running","TailscaleIPs":[]}').Ip | Should Be ''
        (ConvertFrom-TailscaleStatus 'not json at all').Reason | Should Match '看不懂'
    }
    It 'reports a missing Tailscale install with a fix' {
        Mock Find-TailscaleExe { return $null }
        $result = Get-ConnectAddress $config
        $result.Address | Should Be ''
        $result.Reason | Should Match '沒有安裝'
        $result.Fix | Should Match 'tailscale.com'
    }
    It 'builds IP:port from Tailscale and the settings file' {
        [System.IO.File]::WriteAllText($settingsPath, "{`n  `"Port`": 9876,`n  `"Secure`": false`n}`n")
        Mock Get-TailscaleIPv4 { return (New-TailscaleResult -Ip '100.101.150.6') }
        (Get-ConnectAddress $config).Address | Should Be '100.101.150.6:9876'
    }
}

Describe 'Online players from the server log' {
    $server = New-FakeServer -Name 'serverLog'
    $config = [pscustomobject]@{ serverPath = $server; userName = 'L' }
    $logPath = Join-Path $server 'logs\VRisingServer.log'
    [void](New-Item -ItemType Directory -Path (Split-Path -Parent $logPath) -Force)
    $log = @(
        "some other line",
        "User '{Steam 1507392431}' '76561198978928647', approvedUserIndex: 0, Character: '' connected as ID '0,1', Entity '559406,16'.",
        "NetConnection '{Steam 761108752}' was disconnected. Reason: 'AuthTicketNetworkIdentityFailure' PlatformId: 76561198292343723",
        "User '{Steam 761108752}' disconnected. approvedUserIndex: 1 Reason: AuthenticationError ",
        "User '{Steam 1507392431}' disconnected. approvedUserIndex: 0 Reason: LeftGame k_ESteamNetworkingConnectionState_ClosedByPeer",
        "User '{Steam 4289046011}' '76561198978928647', approvedUserIndex: 1, Character: 'Devin' connected as ID '0,1', Entity '559406,16'.",
        "User '{Steam 555}' '76561190000000001', approvedUserIndex: 2, Character: '' connected as ID '0,2', Entity '1,1'."
    ) -join "`r`n"
    It 'parses join, leave and failed-login events in order' {
        $events = Get-PlayerEvents ($log + "`r`n")
        ($events | ForEach-Object { $_.Type }) -join ',' | Should Be 'Join,AuthFailed,Leave,Join,Join'
        $events[3].Name | Should Be 'Devin'
        $events[3].PlatformId | Should Be '76561198978928647'
    }
    It 'returns no events for unrelated text' {
        (Get-PlayerEvents "hello`nworld").Count | Should Be 0
        (Get-PlayerEvents '').Count | Should Be 0
    }
    It 'tracks who is online and reports notable events' {
        $online = New-Object System.Collections.Specialized.OrderedDictionary
        $notable = Update-OnlinePlayers -Online $online -Events (Get-PlayerEvents $log)
        $online.Count | Should Be 2
        ($notable | ForEach-Object { $_.Type }) -join ',' | Should Be 'Join,AuthFailed,Leave,Join,Join'
        $notable[3].Display | Should Be 'Devin'
        $notable[4].Display | Should Match '76561190000000001'
    }
    It 'lists online names from the log file and ignores a half-written last line' {
        [System.IO.File]::WriteAllText($logPath, $log + "`r`nUser '{Steam 4289046011}' disconnected. approvedUs")
        $names = Get-OnlinePlayerNames $config
        $names.Count | Should Be 2
        $names[0] | Should Be 'Devin'
    }
    It 'reads only new lines from an offset and restarts when the log was replaced' {
        [System.IO.File]::WriteAllText($logPath, "line one`r`n")
        $first = Read-ServerLogChunk -Config $config -Offset 0
        $first.Text | Should Be "line one`r`n"
        [System.IO.File]::AppendAllText($logPath, "line two`r`npartial")
        $second = Read-ServerLogChunk -Config $config -Offset $first.NextOffset
        $second.Text | Should Be "line two`r`n"
        (Read-ServerLogChunk -Config $config -Offset $second.NextOffset).Text | Should Be ''
        [System.IO.File]::WriteAllText($logPath, "new`r`n")
        (Read-ServerLogChunk -Config $config -Offset $second.NextOffset).Text | Should Be "new`r`n"
    }
    It 'returns nothing when there is no log file' {
        $none = [pscustomobject]@{ serverPath = (Join-Path $script:Sandbox 'nope'); userName = 'L' }
        (Get-OnlinePlayerNames $none).Count | Should Be 0
    }
}

Remove-Item -LiteralPath $script:Sandbox -Recurse -Force -ErrorAction SilentlyContinue
