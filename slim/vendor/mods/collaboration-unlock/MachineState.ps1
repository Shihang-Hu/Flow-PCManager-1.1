# Machine-only adapters. TestRoot uses CLIXML fixtures and never accesses Windows state.
function Initialize-MachineState {
    param([string]$Sandbox)
    $script:Sandbox = $Sandbox
    if ($Sandbox) {
        $script:Sandbox = [IO.Path]::GetFullPath($Sandbox)
        if (-not (Test-Path -LiteralPath $script:Sandbox -PathType Container)) { throw 'TestRoot must already exist.' }
        $fixture = Join-Path $script:Sandbox 'machine.clixml'
        if (-not (Test-Path -LiteralPath $fixture)) { throw 'TestRoot requires machine.clixml (Registry, Services, Tasks hashtables).' }
        $script:Machine = Import-Clixml -LiteralPath $fixture
    }
}
function Save-MachineFixture {
    if ($script:Sandbox) { $script:Machine | Export-Clixml -LiteralPath (Join-Path $script:Sandbox 'machine.clixml') }
}
function Read-MachineValue([string]$View, [string]$Key, [string]$Name) {
    if ($script:Sandbox) {
        $id = "$View|$Key|$Name"
        if ($script:Machine.Registry.ContainsKey($id)) { return $script:Machine.Registry[$id] }
        return @{ View=$View; Key=$Key; Name=$Name; KeyExists=$false; Exists=$false; Kind=$null; Value=$null }
    }
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::$View)
    try {
        $k = $base.OpenSubKey($Key)
        try {
            $exists = $null -ne $k -and $k.GetValueNames() -contains $Name
            return @{ View=$View; Key=$Key; Name=$Name; KeyExists=($null -ne $k); Exists=$exists; Kind=$(if ($exists) { [string]$k.GetValueKind($Name) } else { $null }); Value=$(if ($exists) { $k.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) } else { $null }) }
        } finally { if ($k) { $k.Dispose() } }
    } finally { $base.Dispose() }
}
function Write-MachineValue($Record) {
    if ($script:Sandbox) {
        $id = "$($Record.View)|$($Record.Key)|$($Record.Name)"
        if ($Record.Exists -or $Record.KeyExists) { $script:Machine.Registry[$id] = $Record } else { $script:Machine.Registry.Remove($id) }
        Save-MachineFixture
        return
    }
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::$($Record.View))
    try {
        $k = $base.OpenSubKey($Record.Key, $true)
        if ($Record.Exists) {
            if (-not $k) { $k = $base.CreateSubKey($Record.Key) }
            $k.SetValue($Record.Name, $Record.Value, [Microsoft.Win32.RegistryValueKind]::$($Record.Kind))
        } elseif ($k) { $k.DeleteValue($Record.Name, $false) }
        if ($k) { $k.Dispose(); $k = $null }
        if (-not $Record.KeyExists) {
            $k = $base.OpenSubKey($Record.Key)
            if ($k -and $k.ValueCount -eq 0 -and $k.SubKeyCount -eq 0) {
                $k.Dispose(); $k = $null
                $base.DeleteSubKey($Record.Key, $false)
            }
        }
    } finally { if ($k) { $k.Dispose() }; $base.Dispose() }
}
function Set-MachineValue([string]$View, [string]$Key, [string]$Name, [string]$Kind, $Value) {
    Write-MachineValue @{ View=$View; Key=$Key; Name=$Name; KeyExists=$true; Exists=$true; Kind=$Kind; Value=$Value }
}
function Read-MachineService([string]$Name) {
    if ($script:Sandbox) {
        if ($script:Machine.Services.ContainsKey($Name)) { return $script:Machine.Services[$Name] }
        return @{ Name=$Name; Exists=$false }
    }
    $s = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if (-not $s) { return @{ Name=$Name; Exists=$false } }
    $delayed = Read-MachineValue 'Registry64' "SYSTEM\CurrentControlSet\Services\$Name" 'DelayedAutoStart'
    return @{ Name=$Name; Exists=$true; StartType=[string]$s.StartType; Status=[string]$s.Status; Delayed=$delayed }
}
function Set-MachineService([string]$Name, [string]$StartType, [string]$Status) {
    if ($script:Sandbox) {
        if (-not $script:Machine.Services.ContainsKey($Name)) { throw "Missing service: $Name" }
        $script:Machine.Services[$Name].StartType = $StartType
        $script:Machine.Services[$Name].Status = $Status
        Save-MachineFixture
        return
    }
    $s = Get-Service -Name $Name -ErrorAction Stop
    if ([string]$s.StartType -ne $StartType) { Set-Service -Name $Name -StartupType $StartType -ErrorAction Stop }
    if ($Status -eq 'Running' -and [string]$s.Status -eq 'Stopped') { Start-Service -Name $Name -ErrorAction Stop }
    elseif ($Status -eq 'Stopped' -and [string]$s.Status -ne 'Stopped') { Stop-Service -Name $Name -ErrorAction Stop }
    elseif ($Status -notin @('Running','Stopped')) { throw "Unsupported service status: $Name $Status" }
}
function Restore-MachineService($Record) {
    if (-not $Record.Exists) { return }
    Set-MachineService $Record.Name $Record.StartType $Record.Status
    if ($Record.ContainsKey('Delayed')) { Write-MachineValue $Record.Delayed }
}
function Save-FirstState([string]$Path, $Value) {
    # CreateNew protects the original snapshot, including concurrent/repeated installs.
    $memory = [System.Management.Automation.PSSerializer]::Serialize($Value, 30)
    $stream = [IO.File]::Open($Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($memory)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
    } finally { $stream.Dispose() }
}
function Assert-SandboxPath([string]$Path) {
    if ($script:Sandbox) {
        $full = [IO.Path]::GetFullPath($Path)
        $prefix = $script:Sandbox.TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
        if (-not $full.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw "Path escapes TestRoot: $Path" }
    }
}
