[CmdletBinding()]
param(
    [string]$TargetUserProfile = $env:USERPROFILE,
    [string]$DesktopPath = [Environment]::GetFolderPath("Desktop"),
    [switch]$NoPause
)

$ErrorActionPreference = "Stop"
$PackageDirectory = Split-Path -Parent $MyInvocation.MyCommand.Path
$SourceProxyLauncher = Join-Path $PackageDirectory "Start-CodexWithProxy.ps1"
$SourceDirectLauncher = Join-Path $PackageDirectory "Start-CodexDirect.ps1"
$CodexHome = Join-Path $TargetUserProfile ".codex"
$TargetScriptDirectory = Join-Path $CodexHome "scripts"
$TargetLogDirectory = Join-Path $CodexHome "logs"
$TargetProxyLauncher = Join-Path $TargetScriptDirectory "Start-CodexWithProxy.ps1"
$TargetDirectLauncher = Join-Path $TargetScriptDirectory "Start-CodexDirect.ps1"

function Write-Step {
    param(
        [int]$Percent,
        [string]$Message
    )

    Write-Progress -Id 1 -Activity "Installing Codex network launchers" -Status $Message -PercentComplete $Percent
    Write-Host ("[{0,3}%] {1}" -f $Percent, $Message)
}

function Backup-ExistingFile {
    param([string]$Path)

    if (Test-Path -LiteralPath $Path) {
        $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
        $backup = "{0}.{1}.bak" -f $Path, $stamp
        Copy-Item -LiteralPath $Path -Destination $backup -Force
        Write-Host ("       Existing file backed up to: {0}" -f $backup)
    }
}

function New-LauncherShortcut {
    param(
        [string]$ShortcutPath,
        [string]$ScriptPath,
        [string]$Description,
        [string]$IconLocation
    )

    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($ShortcutPath)
    $shortcut.TargetPath = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    $shortcut.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $ScriptPath
    $shortcut.WorkingDirectory = Split-Path -Parent $ScriptPath
    $shortcut.Description = $Description
    $shortcut.IconLocation = $IconLocation
    $shortcut.Save()
}

function Resolve-CodexIcon {
    try {
        $running = Get-Process -Name "Codex" -ErrorAction SilentlyContinue |
            Where-Object {
                try { $_.Path -and (Test-Path -LiteralPath $_.Path) } catch { $false }
            } |
            Select-Object -First 1
        if ($running) {
            return ($running.Path + ",0")
        }

        $package = Get-AppxPackage -Name "OpenAI.Codex" -ErrorAction SilentlyContinue |
            Sort-Object Version -Descending |
            Select-Object -First 1
        if ($package.InstallLocation) {
            $candidate = Join-Path $package.InstallLocation "app\Codex.exe"
            if (Test-Path -LiteralPath $candidate) {
                return ($candidate + ",0")
            }
        }
    }
    catch {}

    return ((Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe") + ",0")
}

try {
    Write-Step -Percent 10 -Message "Checking portable package files..."
    foreach ($required in @($SourceProxyLauncher, $SourceDirectLauncher)) {
        if (-not (Test-Path -LiteralPath $required)) {
            throw "Required package file is missing: $required"
        }
    }

    Write-Step -Percent 25 -Message "Creating Codex script and log directories..."
    New-Item -ItemType Directory -Path $TargetScriptDirectory -Force | Out-Null
    New-Item -ItemType Directory -Path $TargetLogDirectory -Force | Out-Null
    New-Item -ItemType Directory -Path $DesktopPath -Force | Out-Null

    Write-Step -Percent 45 -Message "Backing up existing launcher scripts..."
    Backup-ExistingFile -Path $TargetProxyLauncher
    Backup-ExistingFile -Path $TargetDirectLauncher

    Write-Step -Percent 60 -Message "Installing launcher scripts for the current Windows user..."
    Copy-Item -LiteralPath $SourceProxyLauncher -Destination $TargetProxyLauncher -Force
    Copy-Item -LiteralPath $SourceDirectLauncher -Destination $TargetDirectLauncher -Force

    Write-Step -Percent 80 -Message "Creating desktop shortcuts..."
    $icon = Resolve-CodexIcon
    New-LauncherShortcut `
        -ShortcutPath (Join-Path $DesktopPath "Codex - Auto Proxy.lnk") `
        -ScriptPath $TargetProxyLauncher `
        -Description "Detect the active local proxy, update Codex proxy settings, and start Codex Desktop." `
        -IconLocation $icon
    New-LauncherShortcut `
        -ShortcutPath (Join-Path $DesktopPath "Codex - Clean Direct.lnk") `
        -ScriptPath $TargetDirectLauncher `
        -Description "Remove Codex proxy environment settings and start Codex with a direct connection." `
        -IconLocation $icon

    Write-Step -Percent 95 -Message "Verifying installed files..."
    foreach ($installed in @(
        $TargetProxyLauncher,
        $TargetDirectLauncher,
        (Join-Path $DesktopPath "Codex - Auto Proxy.lnk"),
        (Join-Path $DesktopPath "Codex - Clean Direct.lnk")
    )) {
        if (-not (Test-Path -LiteralPath $installed)) {
            throw "Installation verification failed: $installed"
        }
    }

    Write-Step -Percent 100 -Message "Installation completed."
    Write-Progress -Id 1 -Activity "Installing Codex network launchers" -Completed
    Write-Host ""
    Write-Host "Installation completed successfully." -ForegroundColor Green
    Write-Host ("Scripts:  {0}" -f $TargetScriptDirectory)
    Write-Host ("Shortcuts: {0}" -f $DesktopPath)
    Write-Host ""
    Write-Host "Use 'Codex - Auto Proxy' after manually starting a proxy."
    Write-Host "Use 'Codex - Clean Direct' to remove Codex proxy settings and start without a proxy."

    if (-not $NoPause) {
        [void](Read-Host "Press Enter to close")
    }
    exit 0
}
catch {
    Write-Progress -Id 1 -Activity "Installing Codex network launchers" -Completed
    Write-Host ""
    Write-Host ("Installation failed: " + $_.Exception.Message) -ForegroundColor Red
    if (-not $NoPause) {
        [void](Read-Host "Press Enter to close")
    }
    exit 1
}
