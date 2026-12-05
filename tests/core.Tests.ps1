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

Remove-Item -LiteralPath $script:Sandbox -Recurse -Force -ErrorAction SilentlyContinue
