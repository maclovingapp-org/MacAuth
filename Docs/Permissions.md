# Permissions

## The one privacy permission: Screen & System Audio Recording

**Why** — macOS requires it before an app can read pixels from another app's
window or from a display. MacAuth uses it only to read a QR code you choose.

**When it's requested** — never at launch. The rest of MacAuth works without
it. The first time you choose **Scan from Screen**, MacAuth shows an
explanation first:

> **Allow MacAuth to see the QR code you choose**
> macOS requires Screen & System Audio Recording permission before MacAuth can
> read a QR code shown in another app.
> - What MacAuth sees: only the window or display you select, for one still frame.
> - What MacAuth does not do: no audio, no continuous recording, no background capture, no cloud upload.
> - What is kept: only the account details you confirm. The captured image is discarded immediately after QR detection.

Buttons: **Continue to macOS Permission** (calls `CGRequestScreenCaptureAccess()`),
**Use an Image Instead**, **Not Now**.

**Purpose string** — `NSScreenCaptureUsageDescription` is set to “MacAuth uses
one selected screen image to find an authenticator QR code. It never records
audio or keeps the image.” macOS's own permission prompt may not display
custom text for this permission; the in-app explanation above always appears.

**What's captured** — after you pick content in the system picker
(`SCContentSharingPicker`), MacAuth takes exactly one still with
`SCScreenshotManager` at native resolution, audio off, no cursor. No stream is
kept; the picker is torn down on success, cancel, error, or task cancellation.
The image lives only in memory until QR detection finishes.

### States MacAuth tracks

macOS exposes only "granted or not" (`CGPreflightScreenCaptureAccess`), so
MacAuth derives:

| State | Meaning |
| --- | --- |
| Not requested yet | MacAuth has never asked |
| Allowed | preflight succeeds |
| Not allowed | asked before, still not granted |
| Waiting for MacAuth to reopen | you opened System Settings from MacAuth, but the running app still isn't allowed; macOS applies the change after a relaunch |
| Temporarily unavailable | allowed, but the capture service couldn't start |

### Recovery when access is off

MacAuth shows the current state, keeps every other way to add accounts
available, and lists:

1. Open System Settings, then choose Privacy & Security.
2. Choose Screen & System Audio Recording.
3. Turn on MacAuth.
4. If macOS asks, quit and reopen MacAuth.

Buttons: **Open System Settings**, **Check Again**, **Quit MacAuth**.

MacAuth appears in that list only after it has asked once. Because macOS 26
doesn't document a public deep link to that pane, **Open System Settings**
opens the System Settings app with `NSWorkspace` rather than an undocumented
URL. MacAuth never resets or edits TCC (no `tccutil`, no database edits) and
never re-prompts in a loop.

## Alternatives that need no permission

- **Import QR Image** — PNG, JPEG, HEIC, TIFF, or PDF via the open panel or
  drag and drop. The file is read once; no copy or security-scoped bookmark is kept.
- **Paste QR or Setup Link** — reads the clipboard only when you choose Paste.
- **Enter Setup Key** — type the key manually.

## Optional: device-owner authentication

Privacy Lock and sensitive actions use LocalAuthentication
(`.deviceOwnerAuthentication`: Touch ID, Apple Watch, or your password). This
is a user-enabled app feature, not an onboarding permission.

## Never requested

Camera, microphone, Accessibility, Input Monitoring, Full Disk Access,
Automation (Apple Events), Contacts, Location, Notifications, Bluetooth, and
Local Network. MacAuth never uses the camera; its QR workflow is screen- and
image-based.

## Entitlements

| Entitlement | Why |
| --- | --- |
| `com.apple.security.app-sandbox` | App Sandbox |
| `com.apple.security.files.user-selected.read-write` | read QR images and backups you choose; write backups where you choose |
| `keychain-access-groups` (`<team>.com.macloving.macauth` only) | MacAuth's own Keychain group, so signed builds carry an application identifier and use the data-protection Keychain; no group is shared with other apps |
| `com.apple.security.network.client` | Sparkle: fetch the signed HTTPS appcast and updates from macloving.app (no other requests) |
| `com.apple.security.temporary-exception.mach-lookup.global-name` (`…-spks`, `…-spki`) | Sparkle's documented requirement for installing updates from a sandboxed app |

Hardened Runtime is enabled with no exceptions. Screen capture, Keychain, and
LocalAuthentication need no additional entitlements.
