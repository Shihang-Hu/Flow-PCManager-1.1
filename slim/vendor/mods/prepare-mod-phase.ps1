#requires -Version 5.1
# Prepare for mods: snapshot/stop Huawei services, repair legacy network state, verify file locks.
[CmdletBinding()]
param(
    [switch]$Restore, [switch]$CheckOnly, [int]$WaitSeconds = 25,
    [string]$PcmDir = 'C:\Program Files\Huawei\PCManager',
    [string]$StatePath = 'C:\ProgramData\HwPcMod\round3\modphase-state.json'
)
$ErrorActionPreference = 'Stop'
$pcDir = $PcmDir
$baseProcs = @('PCManager','PCManagerTray','HwMdcUI','HwMdcUIView','HwMdcCenter','HwMdcCenterHelper','MBAMessageCenter','MessageCenterUI','MateBookService','WeLook','WeLookUI','PcOptimizationCenter','PCOptimizationCenter','HwSettings','HwSmartAudio','MonitorManage','MonitorManageStart','HwTrayWndHelper','HwTrayWnd','SmartCameraUI','FreeTouchUI','HwSoundUI','HwSoundDsp','HwMdcTool','HiCenter','HwShareUI','OobeMain','UserOOBEBroker','HwrecSettings','HwrecSettings2-WPF')
# Discovery is deliberately deferred: -Restore must not enumerate processes.
$procs = @($baseProcs)
$lockTargets = @('ProductAdaptMgr.dll','HwSettings.exe','HwMdcUI.exe','ProductFeature.xml')
$repairLog = 'C:\ProgramData\HwPcMod\legacy-network-repair.json'
$rebootMarker = 'C:\ProgramData\HwPcMod\REBOOT-REQUIRED-NETWORK.txt'
$hosts = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$muroc = 'C:\Program Files\Intel\WiFi\bin\MurocApi.dll'
$murocShim = '78342F3F52EE1B5E5A91E134BC594FC100394F365B128053DAA45495EA82A7C2'

function Test-ModServicePath([string]$Name, [string]$PathName, [string]$PcmRoot) {
    if ($Name -in @('hidserv','HipsDaemon')) { return $false }
    $expanded = [Environment]::ExpandEnvironmentVariables($PathName).Trim()
    if ($expanded -notmatch '^(?:"(?<exe>[^"]+\.exe)"|(?<exe>[^"\r\n]+?\.exe))(?:\s|$)') { return $false }
    $exe = $Matches.exe
    if ($exe -notmatch '^[A-Za-z]:[\\/]') { return $false }
    try {
        $full = [IO.Path]::GetFullPath($exe)
        $roots = @($PcmRoot)
        foreach ($pf in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
            if ($pf) { $roots += Join-Path $pf 'Huawei' }
        }
        foreach ($root in $roots) {
            if ($root -and $root -match '^[A-Za-z]:[\\/]') {
                $boundary = [IO.Path]::GetFullPath($root).TrimEnd('\','/') + '\'
                if ($full.StartsWith($boundary, [StringComparison]::OrdinalIgnoreCase)) { return $true }
            }
        }
    } catch { return $false }
    return $false
}

function Get-ModServiceTargets([string]$PcmRoot) {
    $targets = @(Get-CimInstance Win32_Service -ErrorAction Stop | Where-Object {
        Test-ModServicePath $_.Name $_.PathName $PcmRoot
    } | ForEach-Object { $_.Name })
    foreach ($name in $targets) {
        $svc = Get-Service -Name $name -ErrorAction Stop
        foreach ($dependent in @($svc.DependentServices)) {
            if ([string]$dependent.Status -ne 'Stopped' -and $dependent.Name -notin $targets) {
                throw ('Service {0}: non-Huawei dependent {1} is {2}; refusing recursive stop' -f $name, $dependent.Name, $dependent.Status)
            }
        }
        foreach ($dependency in @($svc.ServicesDependedOn)) {
            if ($dependency.Name -notin $targets -and [string]$dependency.Status -ne 'Running') {
                throw ('Service {0}: required dependency {1} is not a running Huawei target' -f $name, $dependency.Name)
            }
        }
    }
    return $targets
}

function Wait-ModService([string]$Name, [string]$Status, [int]$TimeoutSeconds) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        $svc = Get-Service -Name $Name -ErrorAction Stop
        if ([string]$svc.Status -eq $Status) { return }
        if ($timer.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
            throw ('Service {0}: timeout waiting for {1}, current={2}' -f $Name, $Status, $svc.Status)
        }
        Start-Sleep -Milliseconds 100
    } while ($true)
}

function Save-ModServiceSnapshot([string[]]$Names, [string]$Path, [string]$PcmRoot) {
    if (Test-Path -LiteralPath $Path) { throw ('Pending service snapshot must be restored first: ' + $Path) }
    $state = @{ SchemaVersion = 2; Services = @{}; Tasks = @(); At = (Get-Date).ToString('o'); PcmDir = $PcmRoot }
    foreach ($name in $Names) {
        $svc = Get-Service -Name $name -ErrorAction Stop
        $status = [string]$svc.Status
        if ($status -notin @('Running','Stopped')) { throw ('Service is transitioning: ' + $name + ' ' + $status) }
        $reg = Get-ItemProperty -LiteralPath ('HKLM:\SYSTEM\CurrentControlSet\Services\' + $name) -ErrorAction Stop
        $state.Services[$name] = @{ StartType = [string]$svc.StartType; Status = $status; DelayedAutoStart = $reg.DelayedAutoStart }
    }
    foreach ($t in @(Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskName -like 'HwPcMod-UpdateLock*' })) {
        $state.Tasks += @{ Name = $t.TaskName; Path = $t.TaskPath; State = [string]$t.State }
    }
    $parent = Split-Path -Parent $Path
    $null = New-Item -ItemType Directory -Force -Path $parent -ErrorAction Stop
    $temp = Join-Path $parent ([IO.Path]::GetRandomFileName())
    try {
        [IO.File]::WriteAllText($temp, ($state | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($true)))
        # Same-directory rename is atomic and fails if another run already published a snapshot.
        [IO.File]::Move($temp, $Path)
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -ErrorAction Stop }
    }
    return $state
}

function Stop-ModServices($Services, [int]$TimeoutSeconds) {
    $pending = @($Services.Keys)
    while ($pending.Count) {
        $progress = $false
        foreach ($name in @($pending)) {
            $svc = Get-Service -Name $name -ErrorAction Stop
            $active = @($svc.DependentServices | Where-Object { [string]$_.Status -ne 'Stopped' })
            $outside = @($active | Where-Object { $_.Name -notin $Services.Keys })
            if ($outside.Count) { throw ('Service {0}: active external dependents: {1}' -f $name, ($outside.Name -join ',')) }
            if ($active.Count) { continue }
            if ([string]$svc.Status -notin @('Stopped','StopPending')) {
                $stoppedOk = $false
                for ($attempt = 1; $attempt -le 3; $attempt++) {
                    try { Stop-Service -Name $name -Force -ErrorAction Stop; $stoppedOk = $true; break }
                    catch {
                        Start-Sleep -Milliseconds 500
                        $now = Get-Service -Name $name -ErrorAction SilentlyContinue
                        if (-not $now -or [string]$now.Status -eq 'Stopped') { $stoppedOk = $true; break }
                        if ($attempt -ge 2) { try { $null = & sc.exe stop $name 2>&1 | Out-Null } catch { } }
                        Start-Sleep -Milliseconds 700
                    }
                }
                if (-not $stoppedOk) {
                    try { $now = Get-Service -Name $name -ErrorAction Stop; if ([string]$now.Status -in @('Stopped','StopPending')) { $stoppedOk = $true } } catch { }
                }
                if (-not $stoppedOk) { throw ('Stop-Service failed after retries: ' + (Get-ModServiceFailure $name 'cannot stop')) }
            }
            Wait-ModService $name 'Stopped' $TimeoutSeconds
            Set-Service -Name $name -StartupType Disabled -ErrorAction Stop
            $pending = @($pending | Where-Object { $_ -ne $name })
            $progress = $true
        }
        if (-not $progress) { throw ('Cannot stop services; active/cyclic dependencies: ' + ($pending -join ',')) }
    }
}

function Get-ModServiceFailure([string]$Name, [string]$Message) {
    try {
        $svc = Get-Service -Name $Name -ErrorAction Stop
        $deps = @($svc.ServicesDependedOn | ForEach-Object { '{0}({1}/{2})' -f $_.Name, $_.Status, $_.StartType }) -join ','
    } catch { $deps = 'unavailable: ' + $_.Exception.Message }
    return ('Service {0}; dependencies=[{1}]; {2}' -f $Name, $deps, $Message)
}

function Restore-ModServices([string]$Path, [string]$PcmRoot, [int]$TimeoutSeconds) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $state = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
    if ($null -eq $state.Services) { throw 'Invalid service snapshot' }
    $entries = @($state.Services.PSObject.Properties)
    $legacySnapshot = ($null -eq $state.SchemaVersion -or [int]$state.SchemaVersion -lt 2)
    if ($legacySnapshot) {
        # 旧安装器在停服之后才取快照，可能把核心服务记成 Disabled/Stopped。
        # 只对已知 PCManager 服务恢复安全默认；不扩大范围，不碰安全软件。
        $safeDefaults = @{
            'LCD_Service' = @{ StartType='Manual'; Status='Running' }
            'HwPCCoreService' = @{ StartType='Automatic'; Status='Running' }
            'MBAMainService' = @{ StartType='Automatic'; Status='Running' }
            'HwDistributedMainService' = @{ StartType='Automatic'; Status='Running' }
            'HiConnectivityService' = @{ StartType='Automatic'; Status='Running' }
            'RemotePC_Service' = @{ StartType='Automatic'; Status='Running' }
            'WUCS' = @{ StartType='Automatic'; Status='Running' }
            'WUCSProxy' = @{ StartType='Automatic'; Status='Running' }
            'HMSCoreService' = @{ StartType='Automatic'; Status='Running' }
        }
        foreach ($entry in $entries) {
            if (-not $safeDefaults.ContainsKey($entry.Name)) { continue }
            if ($entry.Value.Status -eq 'Stopped' -or $entry.Value.StartType -eq 'Disabled') {
                $d = $safeDefaults[$entry.Name]
                Write-Host ('legacy snapshot normalization: {0} {1}/{2} -> {3}/{4}' -f $entry.Name, $entry.Value.Status, $entry.Value.StartType, $d.Status, $d.StartType)
                $entry.Value.Status = $d.Status
                $entry.Value.StartType = $d.StartType
            }
        }
    }
    # Validate every saved target before allowing any service/registry write (including old snapshots).
    $inventory = @(Get-CimInstance Win32_Service -ErrorAction Stop)
    foreach ($entry in $entries) {
        $row = @($inventory | Where-Object { $_.Name -eq $entry.Name })
        if ($row.Count -ne 1 -or -not (Test-ModServicePath $entry.Name $row[0].PathName $PcmRoot)) { throw ('Unsafe or missing snapshot service: ' + $entry.Name) }
        if ($entry.Value.Status -notin @('Running','Stopped') -or $entry.Value.StartType -notin @('Automatic','Manual','Disabled')) { throw ('Invalid saved service state: ' + $entry.Name) }
    }
    $errors = @()
    # Phase 1: configure ALL start types before SCM can start any dependency.
    foreach ($entry in $entries) {
        $name = $entry.Name; $saved = $entry.Value
        try {
            $type = if ($saved.Status -eq 'Running' -and $saved.StartType -eq 'Disabled') { 'Manual' } else { $saved.StartType }
            Set-Service -Name $name -StartupType $type -ErrorAction Stop
            $reg = 'HKLM:\SYSTEM\CurrentControlSet\Services\' + $name
            if ($null -ne $saved.DelayedAutoStart) {
                Set-ItemProperty -LiteralPath $reg -Name DelayedAutoStart -Value ([int]$saved.DelayedAutoStart) -ErrorAction Stop
            } elseif ($null -ne (Get-ItemProperty -LiteralPath $reg -ErrorAction Stop).DelayedAutoStart) {
                Remove-ItemProperty -LiteralPath $reg -Name DelayedAutoStart -ErrorAction Stop
            }
        } catch { $errors += Get-ModServiceFailure $name $_.Exception.Message }
    }
    # Phase 2: let SCM resolve dependency ordering, never start an originally stopped service explicitly.
    foreach ($entry in $entries | Where-Object { $_.Value.Status -eq 'Running' }) {
        try {
            $svc = Get-Service -Name $entry.Name -ErrorAction Stop
            if ([string]$svc.Status -eq 'StopPending') { Wait-ModService $entry.Name 'Stopped' $TimeoutSeconds; $svc = Get-Service -Name $entry.Name -ErrorAction Stop }
            if ([string]$svc.Status -eq 'Stopped') {
                $started = $false
                for ($attempt = 1; $attempt -le 3; $attempt++) {
                    try { Start-Service -Name $entry.Name -ErrorAction Stop; $started = $true; break }
                    catch {
                        Start-Sleep -Milliseconds 700
                        $now = Get-Service -Name $entry.Name -ErrorAction Stop
                        if ([string]$now.Status -eq 'Running') { $started = $true; break }
                        if ($attempt -eq 3) { throw }
                    }
                }
                if (-not $started) { throw 'Start-Service did not reach Running' }
            }
            Wait-ModService $entry.Name 'Running' $TimeoutSeconds
        } catch { $errors += Get-ModServiceFailure $entry.Name $_.Exception.Message }
    }
    # Stop only originally stopped targets, in dependent-first order, without -Force.
    $pending = @($entries | Where-Object { $_.Value.Status -eq 'Stopped' } | ForEach-Object { $_.Name })
    while ($pending.Count) {
        $progress = $false
        foreach ($name in @($pending)) {
            try {
                $svc = Get-Service -Name $name -ErrorAction Stop
                if (@($svc.DependentServices | Where-Object { [string]$_.Status -ne 'Stopped' }).Count) { continue }
                if ([string]$svc.Status -eq 'StartPending') { Wait-ModService $name 'Running' $TimeoutSeconds; $svc = Get-Service -Name $name -ErrorAction Stop }
                if ([string]$svc.Status -notin @('Stopped','StopPending')) { Stop-Service -Name $name -NoWait -ErrorAction Stop }
                Wait-ModService $name 'Stopped' $TimeoutSeconds
            } catch { $errors += Get-ModServiceFailure $name $_.Exception.Message }
            $pending = @($pending | Where-Object { $_ -ne $name }); $progress = $true
        }
        if (-not $progress) {
            foreach ($name in $pending) { $errors += Get-ModServiceFailure $name 'Cannot stop: active dependents' }
            break
        }
    }
    # Phase 3: restore the unusual Running+Disabled configuration only after all starts.
    foreach ($entry in $entries) {
        try {
            if ($entry.Value.Status -eq 'Running' -and $entry.Value.StartType -eq 'Disabled') { Set-Service -Name $entry.Name -StartupType Disabled -ErrorAction Stop }
            $svc = Get-Service -Name $entry.Name -ErrorAction Stop
            $reg = Get-ItemProperty -LiteralPath ('HKLM:\SYSTEM\CurrentControlSet\Services\' + $entry.Name) -ErrorAction Stop
            if ([string]$svc.Status -ne $entry.Value.Status -or [string]$svc.StartType -ne $entry.Value.StartType -or $reg.DelayedAutoStart -ne $entry.Value.DelayedAutoStart) { throw 'Final status/start type/DelayedAutoStart verification failed' }
        } catch { $errors += Get-ModServiceFailure $entry.Name $_.Exception.Message }
    }
    foreach ($t in @($state.Tasks)) {
        try { if ($t.State -in @('Ready','Running')) { Enable-ScheduledTask -TaskName $t.Name -TaskPath $t.Path -ErrorAction Stop | Out-Null } }
        catch { $errors += ('Task restore failed: ' + $t.Name + ': ' + $_.Exception.Message) }
    }
    if ($errors.Count) { throw ($errors -join '; ') }
    Remove-Item -LiteralPath $Path -ErrorAction Stop
}

function Get-LockedBy([string[]]$names) {
    $res = @()
    # 只检查已知华为进程，避免遍历系统所有进程的 Modules（旧实现会明显拖慢/假死）。
    foreach ($pn in @($procs)) {
        foreach ($p in @(Get-Process -Name $pn -ErrorAction SilentlyContinue)) {
            try {
                foreach ($m in $p.Modules) {
                    foreach ($n in $names) {
                        if ($m.FileName -eq (Join-Path $pcDir $n)) { $res += ('{0}(pid={1}) holds {2}' -f $p.Name, $p.Id, $n) }
                    }
                }
            } catch { }
        }
    }
    $res | Select-Object -Unique
}

function Get-ModLegacyHostsInfo([string]$Text) {
    $domains = @('updatesaas.platform.dbankcloud.com','update.hicloud.com','update.dbankcdn.com','updatessl.dbankcdn.com')
    $markers = @([regex]::Matches($Text,'(?m)^[ \t]*#\s*===\s*PCM-(?:UPDATELOCK|KILLUPDATE)'))
    $mapped = @()
    $validLines = 0
    foreach ($line in @($Text -split "`r?`n")) {
        $plain = ($line -replace '#.*$','').Trim()
        if ($plain) { $validLines++ }
        if (-not $plain) { continue }
        $fields = @($plain -split '\s+')
        if ($fields.Count -lt 2) { continue }
        $ip = $null
        if (-not [Net.IPAddress]::TryParse($fields[0],[ref]$ip)) { continue }
        $isLocal = ([Net.IPAddress]::IsLoopback($ip) -or $ip.Equals([Net.IPAddress]::Any) -or $ip.Equals([Net.IPAddress]::IPv6Any))
        if (-not $isLocal) { continue }
        foreach ($alias in @($fields[1..($fields.Count - 1)])) {
            $a = $alias.TrimEnd('.').ToLowerInvariant()
            if ($domains -notcontains $a) { continue }
            if (-not (@($mapped | Where-Object { $_.Domain -eq $a }).Count)) { $mapped += [pscustomobject]@{ Domain = $a; Address = $fields[0] } }
        }
    }
    return [pscustomobject]@{ MarkerCount = @($markers).Count; Markers = @($markers | ForEach-Object { $_.Value.Trim() }); Mapped = @($mapped); Domains = @($domains); ValidLines = $validLines }
}

function Remove-ModLegacyHosts([string]$Text) {
    $domains = @('updatesaas.platform.dbankcloud.com','update.hicloud.com','update.dbankcdn.com','updatessl.dbankcdn.com')
    $domAlt = (@($domains | ForEach-Object { [regex]::Escape($_) }) -join '|')
    $new = [regex]::Replace($Text,'(?ms)^[ \t]*#\s*===\s*PCM-(?:UPDATELOCK|KILLUPDATE)-BEGIN[^\r\n]*\r?\n.*?^[ \t]*#\s*===\s*PCM-(?:UPDATELOCK|KILLUPDATE)-END[^\r\n]*\r?\n?','')
    $new = [regex]::Replace($new,'(?m)^[ \t]*#\s*===\s*PCM-(?:UPDATELOCK|KILLUPDATE)[^\r\n]*\r?\n?','')
    $new = [regex]::Replace($new,'(?mi)^[ \t]*(?:127(?:\.\d{1,3}){3}|0\.0\.0\.0|\[::1\]|::1|localhost)[ \t]+(?:' + $domAlt + ')(?:[ \t]+#.*)?[ \t]*\r?\n?','')
    return $new
}

function Save-ModHosts([string]$Path,[string]$Text) {
    $out = [ordered]@{ Mode = 'none'; Backup = $null; LockedBackup = $null; RebootRequired = $false; Attributes = $null; Error = $null }
    $attrs = $null
    try { if (Test-Path -LiteralPath $Path) { $attrs = (Get-Item -LiteralPath $Path).Attributes; $out.Attributes = [string]$attrs } } catch { }
    $hasBom = $false
    try {
        if (Test-Path -LiteralPath $Path) {
            $bytes = [IO.File]::ReadAllBytes($Path)
            $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        }
    } catch { }
    $enc = New-Object Text.UTF8Encoding($hasBom)
    $stamp = Get-Date -Format 'yyyyMMddHHmmss'
    try {
        $out.Backup = $Path + '.hwpcmod-repair-' + $stamp
        Copy-Item -LiteralPath $Path -Destination $out.Backup -Force -ErrorAction Stop
    } catch { $out.Backup = $null; $out.Error = $_.Exception.Message }
    $wrote = $false
    try {
        if ($attrs -and ($attrs -band [IO.FileAttributes]::ReadOnly)) { [IO.File]::SetAttributes($Path,($attrs -band (-bnot [IO.FileAttributes]::ReadOnly))) }
        [IO.File]::WriteAllText($Path,$Text,$enc)
        $out.Mode = 'direct'; $wrote = $true
    } catch { $out.Error = $_.Exception.Message }
    if (-not $wrote) {
        try {
            $locked = $Path + '.hwpcmod-locked-' + $stamp
            if (Test-Path -LiteralPath $Path) { Move-Item -LiteralPath $Path -Destination $locked -Force -ErrorAction Stop; $out.LockedBackup = $locked }
            [IO.File]::WriteAllText($Path,$Text,$enc)
            $out.Mode = 'renamed-new'; $wrote = $true
        } catch { $out.Error = $_.Exception.Message }
    }
    if (-not $wrote) {
        try {
            $tmp = $Path + '.hwpcmod-new'
            [IO.File]::WriteAllText($tmp,$Text,$enc)
            if (-not ('HwPcModMoveFileEx' -as [type])) {
                Add-Type @'
using System; using System.Runtime.InteropServices;
public class HwPcModMoveFileEx { [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern bool MoveFileEx(string a,string b,uint f); }
'@
            }
            if ([HwPcModMoveFileEx]::MoveFileEx($tmp,$Path,5)) { $out.Mode = 'reboot-required'; $out.RebootRequired = $true; $wrote = $true }
            else { $out.Error = 'MoveFileEx delayed replace failed' }
        } catch { $out.Error = $_.Exception.Message }
    }
    if ($wrote -and $out.Mode -ne 'reboot-required' -and $attrs) { try { [IO.File]::SetAttributes($Path,$attrs) } catch { } }
    return [pscustomobject]$out
}

function Repair-LegacyNetwork {
    $r = [ordered]@{ At=(Get-Date).ToString('o'); HostsMode='none'; HostsBlockRemoved=$false; HostsBackup=$null; HostsLockedBackup=$null; HostsAttributes=$null; HostsLines=0; RebootRequired=$false; IntelShimRenamed=$false; IntelShimKept=$false; IntelRegistry=@(); EVOTestModeRemoved=$false; TasksDisabled=@() }
    if (Test-Path -LiteralPath $hosts) {
        $text = [IO.File]::ReadAllText($hosts)
        $info = Get-ModLegacyHostsInfo $text
        $r.HostsLines = [int]$info.ValidLines
        if ($info.MarkerCount -gt 0 -or @($info.Mapped).Count -gt 0) {
            $new = Remove-ModLegacyHosts $text
            if ($new -cne $text) {
                $save = Save-ModHosts $hosts $new
                $r.HostsMode = $save.Mode
                $r.HostsBackup = $save.Backup
                $r.HostsLockedBackup = $save.LockedBackup
                $r.HostsAttributes = $save.Attributes
                if ($save.RebootRequired) {
                    $r.RebootRequired = $true
                    Set-Content -LiteralPath $rebootMarker -Value 'Legacy hosts block replacement scheduled for reboot.' -Encoding UTF8
                } elseif ($save.Mode -notin @('direct','renamed-new')) {
                    throw ('Cannot replace hosts file (direct/rename/delayed replace all failed): ' + $save.Error)
                }
                $r.HostsBlockRemoved = $true
            }
        }
    }
    if (Test-Path -LiteralPath $muroc) {
        $h = (Get-FileHash -LiteralPath $muroc -Algorithm SHA256).Hash
        if ($h -eq $murocShim) {
            # Keep the Huawei/Intel MurocApi compatibility shim. Removing it makes
            # PCManager unable to query Intel Wi-Fi/P2P channel capabilities.
            $r.IntelShimKept = $true
        }
    }
    foreach ($rk in @('HKLM:\SOFTWARE\Intel\Wireless','HKLM:\SOFTWARE\WOW6432Node\Intel\Wireless')) {
        try {
            $v = (Get-ItemProperty -LiteralPath $rk -Name PROSetBinDir -ErrorAction SilentlyContinue).PROSetBinDir
            if ($v -eq 'C:\Program Files\Intel\WiFi\bin\') { $r.IntelRegistry += $rk }
        } catch { }
    }
    try {
        $k = 'HKLM:\SOFTWARE\HUAWEI\PCManager'
        $v = (Get-ItemProperty -LiteralPath $k -Name EVOTestMode -ErrorAction SilentlyContinue).EVOTestMode
        if ($v -eq 1) { Remove-ItemProperty -LiteralPath $k -Name EVOTestMode -ErrorAction Stop; $r.EVOTestModeRemoved = $true }
    } catch { }
    foreach ($t in @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'HwPcMod-UpdateLock*' -and $_.State -ne 'Disabled' })) {
        try { Disable-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -ErrorAction Stop | Out-Null; $r.TasksDisabled += ($t.TaskPath + $t.TaskName) } catch { }
    }
    try { $r | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $repairLog -Encoding UTF8 } catch { }
    Write-Host ('legacy-network-repair: hosts=' + $r.HostsMode + '; hostsBackup=' + $r.HostsBackup + '; hostsAttrs=' + $r.HostsAttributes + '; reboot=' + $r.RebootRequired + '; intelShim=' + $r.IntelShimRenamed)
    return $r
}


try {
    if ($CheckOnly) {
        $dynProcs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { try { $_.Path -like '*\Huawei\*' } catch { $false } } | ForEach-Object { $_.ProcessName })
        $procs = @($baseProcs + $dynProcs) | Select-Object -Unique
        $locked = @(Get-LockedBy $lockTargets)
        $hasLegacy = $false; $legacyMarkers = 0; $legacyMapped = 0
        if (Test-Path -LiteralPath $hosts) {
            try {
                $legacyInfo = Get-ModLegacyHostsInfo ([IO.File]::ReadAllText($hosts))
                $legacyMarkers = [int]$legacyInfo.MarkerCount
                $legacyMapped = @($legacyInfo.Mapped).Count
                $hasLegacy = ($legacyMarkers -gt 0 -or $legacyMapped -gt 0)
            } catch { }
        }
        Write-Host ('legacyHostsBlock=' + [bool]$hasLegacy)
        Write-Host ('legacyHostsArtifacts: markers={0}; mappedDomains={1}' -f $legacyMarkers, $legacyMapped)
        if ($locked.Count) { Write-Host ('LOCKED: ' + ($locked -join '; ')); exit 3 }
        Write-Host 'LOCK-FREE'; exit 0
    }
    if ($Restore) {
        Restore-ModServices $StatePath $pcDir $WaitSeconds
        Write-Host 'RESTORED'; exit 0
    }
    if (Test-Path -LiteralPath $StatePath) { throw ('Pending service snapshot must be restored first: ' + $StatePath) }
    $svcs = @(Get-ModServiceTargets $pcDir)
    $state = Save-ModServiceSnapshot $svcs $StatePath $pcDir
    $dynProcs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { try { $_.Path -like '*\Huawei\*' } catch { $false } } | ForEach-Object { $_.ProcessName })
    $procs = @($baseProcs + $dynProcs) | Select-Object -Unique
    foreach ($n in $procs) { Get-Process -Name $n -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }
    Stop-ModServices $state.Services $WaitSeconds
    Start-Sleep -Milliseconds 800
    $repair = Repair-LegacyNetwork
    # The original snapshot is immutable until successful restore.
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    do {
        $locked = @(Get-LockedBy $lockTargets)
        if (-not $locked.Count) { Write-Host 'LOCK-FREE'; exit 0 }
        if ((Get-Date) -ge $deadline) { break }
        foreach ($n in $procs) { Get-Process -Name $n -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Seconds 1
    } while ($true)
    Write-Host ('LOCKED: ' + ($locked -join '; ')); exit 3
} catch {
    Write-Host ('mod phase FAILED: ' + $_.Exception.Message)
    exit 4
}
