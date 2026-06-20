[CmdletBinding()]
param(
    [switch]$ValidateOnly
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "Continue"

$CodexHome = Join-Path $env:USERPROFILE ".codex"
$EnvPath = Join-Path $CodexHome ".env"
$LogDirectory = Join-Path $CodexHome "logs"
$LogPath = Join-Path $LogDirectory "codex-proxy-launcher.log"
$ConnectHost = "chatgpt.com"
$ConnectPort = 443
$TotalTimeoutSeconds = 20
$PerPortTimeoutMilliseconds = 4000
$CodexAppId = "OpenAI.Codex_2p2nqsd0c76g0!App"

function Write-LauncherLog {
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
        # Logging must never prevent proxy setup.
    }
}

function Show-Step {
    param(
        [int]$Percent,
        [string]$Status
    )

    Write-Progress -Id 1 -Activity "Preparing Codex network connection" -Status $Status -PercentComplete $Percent
    Write-Host ("[{0,3}%] {1}" -f $Percent, $Status)
}

function Fail-Launcher {
    param([string]$Message)

    Write-Progress -Id 1 -Activity "Preparing Codex network connection" -Completed
    Write-Host ""
    Write-Host "ERROR: $Message" -ForegroundColor Red
    Write-LauncherLog -Message $Message -Level "ERROR"
    if (-not $ValidateOnly) {
        [void](Read-Host "Press Enter to close")
    }
    exit 1
}

function Get-ListeningEndpoints {
    $result = @()
    $lines = & netstat.exe -ano -p tcp 2>$null
    foreach ($line in $lines) {
        if ($line -match "^\s*TCP\s+127\.0\.0\.1:(\d+)\s+\S+\s+LISTENING\s+(\d+)\s*$") {
            $result += [pscustomobject]@{
                Address = "127.0.0.1"
                Port = [int]$Matches[1]
                ProcessId = [int]$Matches[2]
            }
        }
    }
    return $result
}

function Get-LocalProxyPortsFromText {
    param([string]$Text)

    $ports = @()
    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $ports
    }

    foreach ($part in ($Text -split ";")) {
        if ($part -match "(?i)(?:https?=)?(?:https?://)?(?:127\.0\.0\.1|localhost):(\d+)") {
            $ports += [int]$Matches[1]
        }
    }
    return @($ports | Select-Object -Unique)
}

function Get-ProcessSafe {
    param([int]$ProcessId)

    try {
        return Get-Process -Id $ProcessId -ErrorAction Stop
    }
    catch {
        return $null
    }
}

function Add-Candidate {
    param(
        [System.Collections.ArrayList]$List,
        [string]$Source,
        [int]$Port,
        [int]$ProcessId,
        [bool]$IsSystemProxy,
        [bool]$IsExplicit,
        [datetime]$ProcessStart
    )

    if ($Port -lt 1 -or $Port -gt 65535) {
        return
    }

    $duplicate = $List | Where-Object { $_.Port -eq $Port } | Select-Object -First 1
    if ($null -ne $duplicate) {
        if ($IsSystemProxy) {
            $duplicate.IsSystemProxy = $true
            $duplicate.Source = "Windows system proxy / " + $duplicate.Source
        }
        if ($IsExplicit) {
            $duplicate.IsExplicit = $true
        }
        if ($ProcessStart -gt $duplicate.ProcessStart) {
            $duplicate.ProcessStart = $ProcessStart
        }
        return
    }

    [void]$List.Add([pscustomobject]@{
        Source = $Source
        Port = $Port
        ProcessId = $ProcessId
        IsSystemProxy = $IsSystemProxy
        IsExplicit = $IsExplicit
        ProcessStart = $ProcessStart
    })
}

function Add-SystemProxyCandidates {
    param(
        [System.Collections.ArrayList]$Candidates,
        [object[]]$Listeners
    )

    try {
        $settings = Get-ItemProperty -LiteralPath "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
        if ($settings.ProxyEnable -eq 1) {
            foreach ($port in (Get-LocalProxyPortsFromText -Text ([string]$settings.ProxyServer))) {
                $listener = $Listeners | Where-Object { $_.Port -eq $port } | Select-Object -First 1
                if ($null -ne $listener) {
                    $process = Get-ProcessSafe -ProcessId $listener.ProcessId
                    $started = if ($null -ne $process) { $process.StartTime } else { [datetime]::MinValue }
                    Add-Candidate -List $Candidates -Source "Windows system proxy" -Port $port `
                        -ProcessId $listener.ProcessId -IsSystemProxy $true -IsExplicit $true -ProcessStart $started
                }
            }
        }
    }
    catch {
        Write-LauncherLog -Message ("Unable to read Windows system proxy: " + $_.Exception.Message) -Level "WARN"
    }
}

function Add-ShadowsocksCandidates {
    param(
        [System.Collections.ArrayList]$Candidates,
        [object[]]$Listeners,
        [object[]]$Processes
    )

    $privoxyProcesses = @($Processes | Where-Object { $_.ProcessName -ieq "ss_privoxy" })
    foreach ($process in $privoxyProcesses) {
        $processListeners = @($Listeners | Where-Object { $_.ProcessId -eq $process.Id })
        $configDirectory = $null
        try {
            if ($process.Path) {
                $configDirectory = Split-Path -Parent $process.Path
            }
        }
        catch {}

        if ($configDirectory -and (Test-Path -LiteralPath $configDirectory)) {
            $configs = Get-ChildItem -LiteralPath $configDirectory -Filter "privoxy_*.conf" -File -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending
            foreach ($config in $configs) {
                $listenLine = Select-String -LiteralPath $config.FullName -Pattern "^\s*listen-address\s+127\.0\.0\.1:(\d+)\s*$" |
                    Select-Object -First 1
                $forwardLine = Select-String -LiteralPath $config.FullName -Pattern "^\s*forward-socks5[t]?\s+/\s+127\.0\.0\.1:\d+" |
                    Select-Object -First 1
                if ($listenLine -and $forwardLine -and $listenLine.Line -match ":(\d+)\s*$") {
                    $port = [int]$Matches[1]
                    if ($processListeners.Port -contains $port) {
                        Add-Candidate -List $Candidates -Source "Shadowsocks HTTP (Privoxy)" -Port $port `
                            -ProcessId $process.Id -IsSystemProxy $false -IsExplicit $true -ProcessStart $process.StartTime
                    }
                }
            }
        }
    }
}

function Add-V2rayNCandidates {
    param(
        [System.Collections.ArrayList]$Candidates,
        [object[]]$Listeners,
        [object[]]$Processes
    )

    $v2rayProcesses = @($Processes | Where-Object { $_.ProcessName -match "(?i)^v2rayN$" })
    foreach ($process in $v2rayProcesses) {
        $processListeners = @($Listeners | Where-Object { $_.ProcessId -eq $process.Id })
        $root = $null
        try {
            if ($process.Path) {
                $root = Split-Path -Parent $process.Path
            }
        }
        catch {}

        $explicitPorts = @()
        if ($root -and (Test-Path -LiteralPath $root)) {
            $configPaths = @(
                (Join-Path $root "binConfigs\config.json"),
                (Join-Path $root "guiConfigs\guiNConfig.json")
            )
            foreach ($configPath in $configPaths) {
                if (-not (Test-Path -LiteralPath $configPath)) {
                    continue
                }
                try {
                    $json = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
                    if ($json.inbounds) {
                        foreach ($inbound in $json.inbounds) {
                            if (($inbound.protocol -match "(?i)^(http|mixed)$") -and
                                (!$inbound.listen -or $inbound.listen -in @("127.0.0.1", "localhost")) -and
                                $inbound.port) {
                                $explicitPorts += [int]$inbound.port
                            }
                        }
                    }
                    if ($json.Inbound -and $json.Inbound.LocalPort) {
                        $explicitPorts += [int]$json.Inbound.LocalPort
                    }
                }
                catch {
                    Write-LauncherLog -Message ("Unable to parse v2rayN config " + $configPath) -Level "WARN"
                }
            }
        }

        foreach ($port in @($explicitPorts | Select-Object -Unique)) {
            if ($processListeners.Port -contains $port) {
                Add-Candidate -List $Candidates -Source "v2rayN HTTP/mixed" -Port $port `
                    -ProcessId $process.Id -IsSystemProxy $false -IsExplicit $true -ProcessStart $process.StartTime
            }
        }

        foreach ($listener in $processListeners) {
            Add-Candidate -List $Candidates -Source "v2rayN listener" -Port $listener.Port `
                -ProcessId $process.Id -IsSystemProxy $false -IsExplicit $false -ProcessStart $process.StartTime
        }
    }
}

function Add-QingyunCandidates {
    param(
        [System.Collections.ArrayList]$Candidates,
        [object[]]$Listeners,
        [object[]]$Processes
    )

    $qingyunProcesses = @($Processes | Where-Object {
        $path = ""
        try { $path = [string]$_.Path } catch {}
        $_.ProcessName -match "(?i)qingyun|qycloud|qingcloud" -or
        $path -match "(?i)QingyunLite|qingyun"
    })

    foreach ($process in $qingyunProcesses) {
        foreach ($listener in @($Listeners | Where-Object { $_.ProcessId -eq $process.Id })) {
            Add-Candidate -List $Candidates -Source "Qingyun listener" -Port $listener.Port `
                -ProcessId $process.Id -IsSystemProxy $false -IsExplicit $false -ProcessStart $process.StartTime
        }
    }
}

function Test-HttpConnectProxy {
    param(
        [int]$Port,
        [int]$TimeoutMilliseconds
    )

    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $connect = $client.BeginConnect("127.0.0.1", $Port, $null, $null)
        if (-not $connect.AsyncWaitHandle.WaitOne($TimeoutMilliseconds)) {
            return $false
        }
        $client.EndConnect($connect)
        $client.ReceiveTimeout = $TimeoutMilliseconds
        $client.SendTimeout = $TimeoutMilliseconds
        $stream = $client.GetStream()
        $request = "CONNECT ${ConnectHost}:${ConnectPort} HTTP/1.1`r`nHost: ${ConnectHost}:${ConnectPort}`r`nProxy-Connection: Keep-Alive`r`n`r`n"
        $bytes = [System.Text.Encoding]::ASCII.GetBytes($request)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()

        $buffer = New-Object byte[] 512
        $read = $stream.Read($buffer, 0, $buffer.Length)
        if ($read -le 0) {
            return $false
        }
        $response = [System.Text.Encoding]::ASCII.GetString($buffer, 0, $read)
        return $response -match "^HTTP/\d(?:\.\d)?\s+200(?:\s|$)"
    }
    catch {
        return $false
    }
    finally {
        $client.Close()
    }
}

function Update-CodexEnv {
    param([int]$Port)

    if (-not (Test-Path -LiteralPath $CodexHome)) {
        New-Item -ItemType Directory -Path $CodexHome -Force | Out-Null
    }

    $existingLines = @()
    if (Test-Path -LiteralPath $EnvPath) {
        $existingLines = @(Get-Content -LiteralPath $EnvPath)
    }

    $preserved = @($existingLines | Where-Object {
        $_ -notmatch "^\s*(?i:HTTP_PROXY|HTTPS_PROXY)\s*="
    })
    while ($preserved.Count -gt 0 -and [string]::IsNullOrWhiteSpace($preserved[-1])) {
        if ($preserved.Count -eq 1) {
            $preserved = @()
        }
        else {
            $preserved = @($preserved[0..($preserved.Count - 2)])
        }
    }

    $newLines = @($preserved)
    if ($newLines.Count -gt 0) {
        $newLines += ""
    }
    $newLines += 'HTTP_PROXY="http://127.0.0.1:{0}"' -f $Port
    $newLines += 'HTTPS_PROXY="http://127.0.0.1:{0}"' -f $Port

    $temporaryPath = Join-Path $CodexHome (".env.{0}.tmp" -f ([guid]::NewGuid().ToString("N")))
    $backupPath = Join-Path $CodexHome ".env.proxy-launcher.bak"
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllLines($temporaryPath, $newLines, $encoding)

    $written = [System.IO.File]::ReadAllLines($temporaryPath)
    $expectedHttp = 'HTTP_PROXY="http://127.0.0.1:{0}"' -f $Port
    $expectedHttps = 'HTTPS_PROXY="http://127.0.0.1:{0}"' -f $Port
    if (($written -notcontains $expectedHttp) -or ($written -notcontains $expectedHttps)) {
        Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
        throw "Temporary .env validation failed."
    }

    if (Test-Path -LiteralPath $EnvPath) {
        [System.IO.File]::Replace($temporaryPath, $EnvPath, $backupPath, $true)
    }
    else {
        [System.IO.File]::Move($temporaryPath, $EnvPath)
    }

    $final = [System.IO.File]::ReadAllLines($EnvPath)
    if (($final -notcontains $expectedHttp) -or ($final -notcontains $expectedHttps)) {
        throw "Final .env validation failed."
    }
}

try {
    Write-LauncherLog -Message ("Launcher started. ValidateOnly=" + $ValidateOnly)
    Show-Step -Percent 5 -Status "Checking running proxy applications..."

    $listeners = @(Get-ListeningEndpoints)
    $processes = @(Get-Process -ErrorAction SilentlyContinue)
    $candidates = New-Object System.Collections.ArrayList

    Add-SystemProxyCandidates -Candidates $candidates -Listeners $listeners
    Show-Step -Percent 15 -Status "Reading Shadowsocks HTTP proxy configuration..."
    Add-ShadowsocksCandidates -Candidates $candidates -Listeners $listeners -Processes $processes
    Show-Step -Percent 25 -Status "Reading v2rayN HTTP/mixed configuration..."
    Add-V2rayNCandidates -Candidates $candidates -Listeners $listeners -Processes $processes
    Show-Step -Percent 35 -Status "Inspecting Qingyun listening ports..."
    Add-QingyunCandidates -Candidates $candidates -Listeners $listeners -Processes $processes

    if ($candidates.Count -eq 0) {
        Fail-Launcher -Message "No supported running proxy with a local listening port was found. Start a proxy application first."
    }

    $orderedCandidates = @($candidates | Sort-Object `
        @{ Expression = "IsSystemProxy"; Descending = $true },
        @{ Expression = "ProcessStart"; Descending = $true },
        @{ Expression = "IsExplicit"; Descending = $true },
        @{ Expression = "Port"; Descending = $false })

    # Avoid spending the full timeout on unrelated auxiliary listeners.
    $orderedCandidates = @($orderedCandidates | Select-Object -First 16)
    Write-LauncherLog -Message ("Candidates: " + (($orderedCandidates | ForEach-Object {
        "{0}:{1} pid={2} system={3} explicit={4}" -f $_.Source, $_.Port, $_.ProcessId, $_.IsSystemProxy, $_.IsExplicit
    }) -join "; "))

    $deadline = (Get-Date).AddSeconds($TotalTimeoutSeconds)
    $working = @()
    for ($index = 0; $index -lt $orderedCandidates.Count; $index++) {
        if ((Get-Date) -ge $deadline) {
            break
        }
        $candidate = $orderedCandidates[$index]
        $percent = 40 + [math]::Floor((($index + 1) / [math]::Max(1, $orderedCandidates.Count)) * 35)
        Show-Step -Percent $percent -Status ("Testing {0} on 127.0.0.1:{1}..." -f $candidate.Source, $candidate.Port)
        $remaining = [int][math]::Max(250, (($deadline - (Get-Date)).TotalMilliseconds))
        $timeout = [math]::Min($PerPortTimeoutMilliseconds, $remaining)
        if (Test-HttpConnectProxy -Port $candidate.Port -TimeoutMilliseconds $timeout) {
            $working += $candidate
            Write-LauncherLog -Message ("CONNECT succeeded: {0}:{1}" -f $candidate.Source, $candidate.Port)
            if ($candidate.IsSystemProxy) {
                break
            }
        }
        else {
            Write-LauncherLog -Message ("CONNECT failed: {0}:{1}" -f $candidate.Source, $candidate.Port) -Level "WARN"
        }
    }

    if ($working.Count -eq 0) {
        Fail-Launcher -Message "Local proxy ports were found, but none could establish an HTTPS CONNECT tunnel within 20 seconds. Existing .env was not changed."
    }

    $selected = $working | Sort-Object `
        @{ Expression = "IsSystemProxy"; Descending = $true },
        @{ Expression = "ProcessStart"; Descending = $true },
        @{ Expression = "IsExplicit"; Descending = $true } |
        Select-Object -First 1

    Show-Step -Percent 80 -Status ("Selected {0} on port {1}." -f $selected.Source, $selected.Port)
    Write-LauncherLog -Message ("Selected proxy: {0}:{1}" -f $selected.Source, $selected.Port)

    Show-Step -Percent 88 -Status "Updating the global Codex .env file..."
    Update-CodexEnv -Port $selected.Port
    Write-LauncherLog -Message ("Updated .env with port " + $selected.Port)

    if ($ValidateOnly) {
        Show-Step -Percent 100 -Status "Validation completed; Codex was not restarted."
        Write-Progress -Id 1 -Activity "Preparing Codex network connection" -Completed
        Write-Host ""
        Write-Host ("SUCCESS: {0}, port {1}. .env updated." -f $selected.Source, $selected.Port) -ForegroundColor Green
        exit 0
    }

    Show-Step -Percent 94 -Status "Closing existing Codex processes..."
    Get-Process -Name "Codex" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    $stopDeadline = (Get-Date).AddSeconds(8)
    while ((Get-Process -Name "Codex" -ErrorAction SilentlyContinue) -and (Get-Date) -lt $stopDeadline) {
        Start-Sleep -Milliseconds 200
    }

    Show-Step -Percent 98 -Status "Starting Codex Desktop..."
    Start-Process -FilePath "explorer.exe" -ArgumentList ("shell:AppsFolder\" + $CodexAppId)
    Write-LauncherLog -Message "Codex Desktop launch requested."

    Show-Step -Percent 100 -Status ("Ready: {0}, port {1}." -f $selected.Source, $selected.Port)
    Write-Progress -Id 1 -Activity "Preparing Codex network connection" -Completed
    Write-Host ""
    Write-Host ("SUCCESS: Codex is using {0} on port {1}." -f $selected.Source, $selected.Port) -ForegroundColor Green
    Start-Sleep -Seconds 2
}
catch {
    Fail-Launcher -Message $_.Exception.Message
}
