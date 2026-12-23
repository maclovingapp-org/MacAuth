# Architecture

## Modules

```
MacAuth.app (SwiftUI + narrow AppKit bridges)
├─ App/        MacAuthApp (scenes: main WindowGroup, Settings, optional MenuBarExtra), commands
├─ Stores/     @MainActor @Observable state: AppModel, VaultStore, CodeBoard,
│              LockController, CaptureCoordinator, Preferences, ToastCenter, DiagnosticsCenter
├─ Services/   system adapters behind protocols
│   ├─ Keychain/     KeychainSecretStore (SecretStore)
│   ├─ Persistence/  SwiftData schema + SwiftDataMetadataStore (@ModelActor, MetadataStore)
│   ├─ Capture/      ScreenCaptureService (SCContentSharingPicker + SCScreenshotManager),
│   │                QRDetector (Vision), CaptureAuthorizationProvider (CGPreflight/Request)
│   ├─ Import/       ImageLoader (ImageIO, PDF)
│   ├─ Auth/         DeviceOwnerAuthenticator (LocalAuthentication)
│   ├─ Pasteboard/   SystemPasteboard (PasteboardAccess)
│   └─ Updates/      UpdateService (Sparkle 2)
├─ Views/      Seal (design system), Main, AddAccount, Capture, Lock, Settings,
│              MenuBar, Onboarding, Shared
└─ Support/    logging/signposts, bundle info, launch configuration, test fixtures

Packages/MacAuthCore (no UI, no third-party runtime dependency)
├─ OTP/           Base32, OTPGenerator (RFC 4226/6238 over CryptoKit HMAC), formatting
├─ Provisioning/  otpauth parser, bounded protobuf reader, transfer importer, manual entry
├─ Backup/        BackupArchive (AES-GCM container), PasswordKDF (PBKDF2 via CommonCrypto)
├─ Accounts/      AccountMetadata, SecretStore/MetadataStore protocols, AccountRepository actor,
│                 SecretFingerprint, in-memory stores
├─ Security/      LockStateMachine, ClipboardGuard
├─ Timeline/      CodeTiming, ClockJumpDetector
├─ Search/        AccountSearchIndex, SidebarSelection
├─ Sync/          SyncPlanner, sync records (iCloud Keychain merging)
├─ Capture/       CaptureAuthorization model, QRPayloadInterpreter
└─ Diagnostics/   DiagnosticsReport, DiagnosticRing
```

Everything security-sensitive that doesn't need an Apple UI framework lives in
MacAuthCore so it can be audited in isolation and tested on any platform
(including Linux, against Apple's open-source swift-crypto).

## State ownership

- `AppModel` (one per app) composes all stores and owns workflows: scan,
  import, paste, confirm, copy, reveal, delete/undo, backup, diagnostics.
- `VaultStore` mirrors the repository's `VaultSnapshot` on the main actor and
  maintains the search index (rebuilt once per snapshot change).
- `SyncService` (optional iCloud sync) reads and writes sync records through
  `KeychainSyncStore` every 20 seconds and after local changes, while unlocked.
- `CodeBoard` owns the **single** shared timeline and the in-memory code cache.
- `LockController` feeds system events into the pure `LockStateMachine`.
- Window-local state (filter pill, selection, search text, the open letter) is
  `@State`/`@SceneStorage` in each window, so a second window has
  independent selection. Sheets are routed by a per-window UUID
  (`WindowPresentation.windowID`); menu commands target the focused window via
  `FocusedValues`.

## Interface: Sealed Stack

MacAuth draws its own interface in the style of its icon: cream envelope paper,
red sealing wax and soft pressed shadows, with a "night paper" dark mode. The
main window is one fixed-width stack of envelopes (one per account) with
search, filter pills and a floating wax toolbar; clicking an envelope opens it
as a letter with the account's details.

Everything lives in `Views/Seal`: colours and fonts (`SealTheme`, with the
bundled Instrument Serif for titles, account names and seal letters), the wax
seal and countdown ring (`WaxSeal`), buttons, fields, switches, choosers and
sections (`SealControls`), menus, right-click menus, tooltips and dialogs
(`SealOverlay`), and sheets (`SealSheet`). Views use these instead of standard
controls, alerts, sheets, context menus or the Settings scene. Only parts that
macOS owns stay native: Touch ID and password prompts, the screen-sharing
picker, open and save panels, the menu bar's menus, Sparkle's update window
and the shared MaclovingAbout window. Onboarding is the shared
MaclovingOnboarding template with MacAuth's style.

## Concurrency

- Swift 6 language mode with complete strict-concurrency checking.
- Stores and views are `@MainActor`. Persistence and Keychain work happens in
  `AccountRepository` (an actor), `SwiftDataMetadataStore` (a `@ModelActor`),
  and `KeychainSecretStore` (nonisolated, stateless). Only `Sendable` value
  types cross actor boundaries.
- CPU work (QR detection, PBKDF2) runs in detached tasks or nonisolated functions.
- `@unchecked Sendable` appears only on three narrow, documented wrappers:
  `SecretBytes` (immutable after init), `PickedContent` (an immutable
  system-created `SCContentFilter`), and `ImageLoader.LoadedImage` (an
  immutable `CGImage`).

## Metadata/Keychain transactions

`AccountRepository` makes each operation all-or-nothing from the user's view:

| Operation | Order | Crash recovery on next launch |
| --- | --- | --- |
| Add | metadata(`pendingAdd`) → Keychain item → metadata(`active`) | `pendingAdd` + item exists → promote; no item → drop metadata |
| Delete | metadata(`pendingDelete`) → *undo window* → Keychain removal → metadata removal | finish the deletion; if the Keychain refuses, restore the account and report |
| HOTP advance | compute code at counter *n* → persist *n+1* → return code | a code is shown only if *n+1* was persisted |

Reconciliation lists Keychain identifiers (attributes only, no secret data).
If that listing fails for a transient reason (e.g. locked Keychain), nothing is
changed. Accounts whose item is definitively missing are flagged, never
deleted. Keychain items without metadata are counted in Diagnostics and left
untouched.

Duplicates are detected with a keyed fingerprint:
`HMAC-SHA256(k, domain ‖ type ‖ algorithm ‖ digits ‖ period ‖ secret)`, where
`k` is a random key stored as its own Keychain item.

## Code timeline

One task ticks once per second, aligned to wall-clock seconds, and only while
codes are visible, the app is visible, and MacAuth is unlocked. On each tick
it finds visible TOTP accounts whose time step changed and regenerates them in
one repository call. Countdown rings are small subviews that read the shared
`now`, so only they redraw each second. A `ClockJumpDetector` compares wall and
monotonic time to show a Date & Time hint after large clock changes.

## Capture lifecycle

1. **Scan from Screen** → `CaptureCoordinator.refreshAuthorization()` (preflight only).
2. Not determined → education sheet → *Continue to macOS Permission* →
   `CGRequestScreenCaptureAccess()`. Denied / restart required → recovery sheet.
3. Allowed → `ScreenCaptureService`:
   - installs a continuation, then presents `SCContentSharingPicker.shared`
     (single window or single display, MacAuth excluded, selection locked);
   - on selection, a display capture briefly hides MacAuth so it isn't in the frame;
   - `SCScreenshotManager.captureImage` captures **one** still at native pixel
     size (`capturesAudio = false`, no cursor, no `SCStream`);
   - the picker is deactivated and the observer removed on every path
     (success, cancel, error, task cancellation);
   - `QRDetector` runs Vision QR-only detection with a bounded tiled retry and
     returns strings; the `CGImage` goes out of scope immediately.
4. Payloads → `QRPayloadInterpreter` → confirmation sheet → explicit save.
