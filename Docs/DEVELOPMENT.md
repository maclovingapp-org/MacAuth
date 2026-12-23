# Working on MacAuth

## Requirements

- macOS 26.0 or later on a Mac with Apple silicon
- Xcode 26 with the macOS 26 SDK (Swift 6)
- Network access on first build to fetch Sparkle 2.10.0 via Swift Package Manager

## Build and run

```sh
./script/build_and_run.sh            # stop old instance, build, stage dist/MacAuth.app, launch
./script/build_and_run.sh --verify   # …and confirm the process, bundle ID, and version
./script/build_and_run.sh --logs     # …and stream the privacy-redacted unified log
./script/build_and_run.sh --test     # core package tests + Xcode unit and UI tests
./script/build_and_run.sh --unit-tests
```

The app is always staged at `dist/MacAuth.app` so macOS privacy settings keep
recognizing it between builds. Builds are signed "to run locally" by default;
set `MACAUTH_TEAM_ID` to sign with your development team (this also enables the
data-protection Keychain; see [Docs/Security.md](Security.md)).



## Tests

| Suite | Command | Where it runs |
| --- | --- | --- |
| MacAuthCore (OTP vectors, Base32, parser, transfer import, backup, repository, lock and clipboard policy, redaction) | `swift test --package-path Packages/MacAuthCore` | macOS, or Linux via `script/test_core_linux.sh` |
| MacAuthTests (Vision QR detection, capture lifecycle, app workflows, SwiftData store) | `./script/build_and_run.sh --unit-tests` | macOS |
| MacAuthUITests (add, copy, search, delete/undo, lock, permission states, simulated scan, 500 accounts) | `./script/build_and_run.sh --test` | macOS |
| Release script | `script/test_release_local.sh` | macOS or Linux |

UI tests launch MacAuth with `-MacAuthUITesting YES`, which swaps in in-memory
stores and simulated authentication and capture permission, so tests never
touch your Keychain, your SwiftData store, or macOS privacy (TCC) settings.

## Supported setup formats

- `otpauth://totp/…` and `otpauth://hotp/…` Key URIs: SHA-1/256/512, 6 or 8
  digits, 15–300 s periods, required HOTP counter. Malformed or ambiguous
  input (duplicate parameters, bad Base32, unsupported values) is rejected
  with an explanation, never silently "fixed".
- `otpauth-migration://offline?data=…` transfer QR codes (compatibility
  importer, bounded protobuf decoding, multi-batch aware). Entries MacAuth
  can't represent exactly (for example MD5) are skipped and counted.
- Manual setup keys (Base32; case, spaces, and padding are normalized).
- MacAuth encrypted backups (`.macauthbackup`).

## Privacy model in brief

- Screen & System Audio Recording permission is requested only when you
  choose Scan from Screen, after an explanation. Everything else works without
  it. MacAuth never requests Camera, microphone, Accessibility, Input
  Monitoring, Full Disk Access, or any other permission.
- Captured frames, provisioning URIs, secrets, codes, and passwords are never
  written to disk, logs, or diagnostics.
- The clipboard is written only when you copy, and is cleared later only if it
  still holds exactly what MacAuth wrote.

Details: [Docs/Permissions.md](Permissions.md) ·
[Docs/Security.md](Security.md) ·
[Docs/Architecture.md](Architecture.md) ·
Docs/Release.md ·
Docs/Verification.md

## Status

MacAuth ships through [macloving.app](https://macloving.app/apps/macauth) as a
free app: Developer ID–signed, notarized, and updated with Sparkle through
MaclovingKit. Builds made with an empty `MACAUTH_SPARKLE_PUBLIC_KEY` (and UI test
runs) show "Local build — updates are off" and make no network requests. See Docs/Verification.md
for exactly what has and hasn't been verified.
