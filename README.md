# Codex Network Launchers for Windows

Portable installers for starting Codex Desktop with either:

- an automatically detected local HTTP/mixed proxy; or
- a clean direct connection with Codex proxy variables removed.

## Install

1. Download or clone this repository.
2. Keep all files in the same directory.
3. Double-click `安装启动器.cmd`.
4. Use one of the desktop shortcuts:
   - `Codex - Auto Proxy`
   - `Codex - Clean Direct`

The installer automatically uses the current Windows user's
`%USERPROFILE%\.codex\scripts` directory. No username edits are required.

## Auto Proxy launcher

`Start-CodexWithProxy.ps1`:

- does not start or stop proxy applications;
- detects Windows system proxy, Shadowsocks/Privoxy, v2rayN, and Qingyun
  candidates;
- validates candidates with an HTTPS `CONNECT` request;
- preserves unrelated settings in `%USERPROFILE%\.codex\.env`;
- updates `HTTP_PROXY` and `HTTPS_PROXY`;
- restarts Codex Desktop after validation.

Start your preferred proxy application before using this launcher.

## Clean Direct launcher

`Start-CodexDirect.ps1`:

- backs up the global Codex `.env`;
- removes `HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, and `NO_PROXY`, including
  lowercase variants;
- preserves unrelated `.env` settings;
- clears inherited proxy variables from the launcher process;
- starts Codex with `--no-proxy-server`.

It does not close proxy applications or change the Windows system proxy.

## Logs and backups

- Logs: `%USERPROFILE%\.codex\logs\`
- Direct launcher backup:
  `%USERPROFILE%\.codex\.env.direct-launcher.bak`
- Existing launcher scripts are backed up by the installer before replacement.

## Requirements

- Windows 10 or Windows 11
- Codex Desktop
- Windows PowerShell 5.1 or later

See `使用说明.txt` for the Chinese instructions.
