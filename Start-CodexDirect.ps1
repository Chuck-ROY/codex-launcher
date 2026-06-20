[CmdletBinding()]
param(
    [switch]$ValidateOnly
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "Continue"

$CodexHome = Join-Path $env:USERPROFILE ".codex"
$EnvPath = Join-Path $CodexHome ".env"
$BackupPath = Join-Path $CodexHome ".env.direct-launcher.bak"
$LogDirectory = Join-Path $CodexHome "logs"
$LogPath = Join-Path $LogDirectory "codex-direct-launcher.log"
$ProxyVariableNames = @(
    "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
    "http_proxy", "https_proxy", "all_proxy", "no_proxy"
)

function Write-DirectLog {
    param(
        [string]$Message,
        [ValidateSet("INFO", "WARN", "ERROR")]
        [string]$Level = "INFO"
    )

    try {
        if (-not (Test-Path -LiteralPath $LogDirectory)) {
            New-Item -ItemType Directory -Path $LogDirectory -Force | Out-Null
        }
        $line = "{0} [{1}] {2}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss.fff"), $Level, $Message
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    }
    catch {
        # Logging must not block direct startup.
    }
}

function Show-Step {
    param(
        [int]$Percent,
        [string]$Status
    )

    Write-Progress -Id 1 -Activity "Starting Codex with a direct connection" -Status $Status -PercentComplete $Percent
    Write-Host ("[{0,3}%] {1}" -f $Percent, $Status)
}

function Fail-DirectLauncher {
    param([string]$Message)

    Write-Progress -Id 1 -Activity "Starting Codex with a direct connection" -Completed
    Write-Host ""
    Write-Host "ERROR: $Message" -ForegroundColor Red
    Write-DirectLog -Message $Message -Level "ERROR"
    if (-not $ValidateOnly) {
        [void](Read-Host "Press Enter to close")
    }
    exit 1
}

function Resolve-CodexExecutable {
    $running = Get-Process -Name "Codex" -ErrorAction SilentlyContinue |
        Where-Object {
            try { $_.Path -and (Test-Path -LiteralPath $_.Path) } catch { $false }
        } |
        Select-Object -First 1
    if ($running) {
        return $running.Path
    }

    try {
        $package = Get-AppxPackage -Name "OpenAI.Codex" -ErrorAction Stop |
            Sort-Object Version -Descending |
            Select-Object -First 1
        if ($package.InstallLocation) {
            $candidate = Join-Path $package.InstallLocation "app\Codex.exe"
            if (Test-Path -LiteralPath $candidate) {
                return $candidate
            }
        }
    }
    catch {
        Write-DirectLog -Message ("Get-AppxPackage lookup failed: " + $_.Exception.Message) -Level "WARN"
    }

    $windowsApps = Join-Path $env:ProgramFiles "WindowsApps"
    try {
        $candidate = Get-ChildItem -LiteralPath $windowsApps -Directory -Filter "OpenAI.Codex_*_x64__2p2nqsd0c76g0" -ErrorAction Stop |
            Sort-Object Name -Descending |
            ForEach-Object { Join-Path $_.FullName "app\Codex.exe" } |
            Where-Object { Test-Path -LiteralPath $_ } |
            Select-Object -First 1
        if ($candidate) {
            return $candidate
        }
    }
    catch {
        Write-DirectLog -Message ("WindowsApps lookup failed: " + $_.Exception.Message) -Level "WARN"
    }

    throw "Unable to locate the installed Codex Desktop executable."
}

function Remove-CodexProxySettings {
    if (-not (Test-Path -LiteralPath $CodexHome)) {
        New-Item -ItemType Directory -Path $CodexHome -Force | Out-Null
    }

    if (-not (Test-Path -LiteralPath $EnvPath)) {
        Write-DirectLog -Message "Global .env does not exist; no proxy entries to remove."
        return
    }

    Copy-Item -LiteralPath $EnvPath -Destination $BackupPath -Force
    $existingLines = @([System.IO.File]::ReadAllLines($EnvPath))
    $proxyPattern = "^\s*(?i:HTTP_PROXY|HTTPS_PROXY|ALL_PROXY|NO_PROXY)\s*="
    $preservedLines = @($existingLines | Where-Object { $_ -notmatch $proxyPattern })

    while ($preservedLines.Count -gt 0 -and [string]::IsNullOrWhiteSpace($preservedLines[-1])) {
        if ($preservedLines.Count -eq 1) {
            $preservedLines = @()
        }
        else {
            $preservedLines = @($preservedLines[0..($preservedLines.Count - 2)])
        }
    }

    if ($preservedLines.Count -eq 0) {
        Remove-Item -LiteralPath $EnvPath -Force
        Write-DirectLog -Message "Removed global .env because it contained no non-proxy settings."
        return
    }

    $temporaryPath = Join-Path $CodexHome (".env.{0}.direct.tmp" -f ([guid]::NewGuid().ToString("N")))
    $transactionBackupPath = Join-Path $CodexHome (".env.{0}.replace.bak" -f ([guid]::NewGuid().ToString("N")))
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllLines($temporaryPath, $preservedLines, $encoding)
    [System.IO.File]::Replace($temporaryPath, $EnvPath, $transactionBackupPath, $true)
    Remove-Item -LiteralPath $transactionBackupPath -Force -ErrorAction SilentlyContinue

    $remaining = [System.IO.File]::ReadAllLines($EnvPath)
    if ($remaining | Where-Object { $_ -match $proxyPattern }) {
        throw "Proxy variables remain in the global .env after cleanup."
    }
    Write-DirectLog -Message "Removed proxy entries from global .env and preserved unrelated settings."
}

function Clear-CurrentProcessProxyEnvironment {
    foreach ($name in $ProxyVariableNames) {
        [Environment]::SetEnvironmentVariable($name, $null, [EnvironmentVariableTarget]::Process)
        Remove-Item -LiteralPath ("Env:\" + $name) -ErrorAction SilentlyContinue
    }
    Write-DirectLog -Message "Cleared proxy variables from the launcher process environment."
}

try {
    Write-DirectLog -Message ("Direct launcher started. ValidateOnly=" + $ValidateOnly)

    Show-Step -Percent 10 -Status "Locating Codex Desktop..."
    $codexExecutable = Resolve-CodexExecutable
    Write-DirectLog -Message ("Resolved Codex executable: " + $codexExecutable)

    Show-Step -Percent 35 -Status "Backing up and removing Codex proxy settings..."
    Remove-CodexProxySettings

    Show-Step -Percent 60 -Status "Clearing inherited proxy environment variables..."
    Clear-CurrentProcessProxyEnvironment

    if ($ValidateOnly) {
        Show-Step -Percent 100 -Status "Direct-start configuration validated; Codex was not restarted."
        Write-Progress -Id 1 -Activity "Starting Codex with a direct connection" -Completed
        Write-Host ""
        Write-Host "SUCCESS: proxy settings were removed. Codex was not restarted." -ForegroundColor Green
        exit 0
    }

    Show-Step -Percent 75 -Status "Closing existing Codex processes..."
    Get-Process -Name "Codex" -ErrorAction SilentlyContinue |
        Stop-Process -Force -ErrorAction SilentlyContinue
    $stopDeadline = (Get-Date).AddSeconds(8)
    while ((Get-Process -Name "Codex" -ErrorAction SilentlyContinue) -and (Get-Date) -lt $stopDeadline) {
        Start-Sleep -Milliseconds 200
    }

    Show-Step -Percent 90 -Status "Starting Codex without a proxy..."
    Start-Process -FilePath $codexExecutable -ArgumentList "--no-proxy-server" -WorkingDirectory (Split-Path -Parent $codexExecutable)
    Write-DirectLog -Message "Codex direct launch requested with --no-proxy-server."

    Show-Step -Percent 100 -Status "Codex direct startup requested."
    Write-Progress -Id 1 -Activity "Starting Codex with a direct connection" -Completed
    Write-Host ""
    Write-Host "SUCCESS: Codex is starting with proxy variables cleared and --no-proxy-server." -ForegroundColor Green
    Start-Sleep -Seconds 2
}
catch {
    Fail-DirectLauncher -Message $_.Exception.Message
}
