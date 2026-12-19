# Security Policy

## Why security matters here

CurveFan runs a privileged helper (`curvefan-helper`) as root that writes directly to the System Management Controller (SMC) to control fan speed. A vulnerability in the IPC layer between the app and the helper could allow an unprivileged process to manipulate fan hardware. This document explains the threat model, the defenses already in place, and how to report a security issue.

## Supported versions

Only the latest release receives security fixes. Older releases are not patched.

## Threat model

| Threat | Defense |
|--------|---------|
| Unprivileged local process sends commands to the helper socket | Socket is created under umask 077 and kept owned by the console user (mode 0600); helper checks `LOCAL_PEERCRED` before processing any command |
| Another process of the console user (malware, script) drives the root helper | Peer must be root, or present a valid code signature whose cdhash matches the app build pinned at install time in a root-owned file (`LOCAL_PEERTOKEN` + `SecCodeCheckValidity`) |
| Install script or helper binary swapped before running as root | Root script is passed inline (no temp file); the app bundle is snapshotted into a root-only staging directory and everything (helper, signature checks, pinned cdhash) comes from that snapshot |
| Local peer exhausts helper resources | Max 8 concurrent connections, 5 s socket timeouts, max 128 keys per batch read |
| Malformed IPC input causes undefined behavior in the helper | All inputs are validated before use (see below) |
| Fan set to 0 RPM / unsafe value, causing thermal damage | RPM values are clamped to the fan's hardware `minRPM`–`maxRPM` range; values outside that range are rejected |
| Helper process keeps manual fan control after app crashes | Helper restores macOS automatic fan control on `SIGTERM`/`SIGINT`; app restores on quit; helper watchdog restores auto if no IPC arrives for 30 s while a fan is manual (app SIGKILLed or hung) |
| Environment overrides redirect the root daemon | `CURVEFAN_SOCKET_PATH` / `CURVEFAN_HELPER_FAKE_SMC` are honoured only by DEBUG builds |
| SMC key injection via crafted key strings | Key names are validated: 1–4 bytes, printable ASCII only |

## IPC security details

The helper listens on a Unix domain socket at `/var/run/curvefan-helper.socket`.

**Peer authorization** (`PeerAuth.peerIsAuthorized` in `CurveFanHelper/Sources/PeerAuth.swift`): each accepted connection has its credentials checked via `getsockopt(LOCAL_PEERCRED)`. Root is accepted. The console user is accepted only if the peer's code signature (resolved from its audit token via `LOCAL_PEERTOKEN`) is valid and its cdhash is listed in `/Library/Application Support/CurveFan/allowed-cdhashes` — a root-owned, non-group/other-writable file written by the installer (`HelperInstaller` or `setup.sh`). All other connections are closed immediately without reading any data. After an app update the app detects the refusal and asks once to re-authorize the helper; the `ping` response reports a helper revision so outdated helpers are replaced too.

**Input validation** before any SMC operation:
- `validateSMCKey`: rejects keys that are not 1–4 printable ASCII bytes.
- `validateFanIndex`: rejects fan indices outside 0…(fanCount−1), where fanCount is read live from SMC.
- RPM bounds check in `writeFanRPM`: the requested RPM must equal its clamped value; anything outside the fan's reported range returns an error rather than writing.

## Reporting a vulnerability

**Do not open a public GitHub issue for security vulnerabilities.**

Report privately via one of:
- GitHub private vulnerability reporting: go to the repository → Security tab → "Report a vulnerability"
- Email: beastorange253@gmail.com

Please include:
- A description of the vulnerability and its potential impact
- Steps to reproduce
- Your macOS version and Apple Silicon chip generation (M1/M2/M3/M4/M5)
- Whether the issue is in the app, the helper, or the IPC protocol

We will acknowledge receipt within 72 hours and aim to release a fix within 14 days for critical issues.

## Known limitations

- Binaries are only **ad-hoc signed** (hardened runtime). Without a Developer ID the app bundle itself is the root of trust at install time: a same-user process that replaces the whole bundle before the user approves the password prompt is not detected. Moving to `SMAppService.daemon` with a Developer ID–signed helper and a team-ID requirement in `PeerAuth` would close this.
- Connections are capped and time out, but not rate limited.
