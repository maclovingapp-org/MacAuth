# Security

## Threat model

**In scope**

- Casual or opportunistic access to an unlocked Mac (someone glancing at the
  screen, using the Mac briefly, or reading the clipboard).
- Leaks through side channels MacAuth controls: logs, crash text, diagnostics,
  temporary files, caches, screenshots of captured frames, clipboard history.
- Malformed or hostile QR codes, setup links, transfer codes, and backup files.
- Loss of this Mac (users need an encrypted way to move their accounts).

**Out of scope / non-goals**

- Malware running as the same user, or anyone with the Mac's login password.
  They can read the login Keychain or drive the UI; no app can prevent that.
- A compromised macOS, kernel, or hardware.
- Guaranteeing that a Swift process's memory is cryptographically wiped.
- Defeating every possible screen capture of MacAuth's own window.

## Secret lifecycle

1. **Intake** — secrets arrive from a QR payload string, a pasted link, the
   manual form, or a decrypted backup. They are decoded straight into
   `SecretBytes` (owned buffer, zeroed on deallocation, redacted in every
   description, never converted back to `String` except for an authenticated
   reveal). Raw payload strings are dropped once parsed; nothing is kept as
   import history.
2. **Confirmation** — the secret stays in memory in the pending draft until
   you save or cancel. Locking MacAuth closes these sheets.
3. **Storage** — one Keychain generic-password item per account
   (`service = com.macloving.macauth.otp`, `account = <UUID>`). The metadata store
   holds only non-secret fields plus a keyed duplicate fingerprint.
4. **Use** — while unlocked, `AccountRepository` caches `SecretBytes` for
   visible accounts to generate codes. Locking purges the cache.
5. **Removal** — delete hides the account for a short Undo window, then removes
   the Keychain item before the metadata. A failed Keychain removal restores
   the account and says so.

Honest limitation: CryptoKit, Foundation bridging (`Data` for the Keychain),
JSON encoding of backups, and SwiftUI text fields make transient copies MacAuth
cannot zero. Wiping is best effort.

## Keychain choices

- `kSecClassGenericPassword`, one item per account, never synchronized
  (`kSecAttrSynchronizable = false`). Optional iCloud sync uses separate items;
  see below.
- **Data-protection Keychain** (preferred) with
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`: readable only while the Mac is
  unlocked and never migrated to another device. This requires a signing
  identity with an application identifier (set `MACAUTH_TEAM_ID`).
- **Login Keychain fallback** for ad-hoc "Sign to Run Locally" builds, which
  the data-protection Keychain rejects with `errSecMissingEntitlement`. Access
  classes don't apply there; the login Keychain is still encrypted at rest and
  locked with the user's session. macOS may ask to allow access after each
  rebuild because the ad-hoc signature changes. The mode in use is shown in
  Settings › Security and in Diagnostics.
- A locked or unavailable Keychain is reported as such; MacAuth never deletes
  or flags data because of a transient Keychain error.

## iCloud sync (optional)

- Off by default; offered in Settings › Sync and on the onboarding privacy
  page. Turning it on requires Touch ID or the Mac password; turning it off
  never does.
- Uses iCloud Keychain only: no server, no CloudKit container, nothing sent to
  Macloving. Each account becomes one synchronizable item in MacAuth's own
  Keychain group (service `<bundle id>.sync.account`, account = UUID) holding a
  JSON record of its synced details and its secret; each group is one item
  under `<bundle id>.sync.group`. Items use `kSecAttrSynchronizable = true` and
  `kSecAttrAccessibleWhenUnlocked` (synced items can't be "this device only").
  iCloud Keychain encrypts them end to end; a new Mac receives them only after
  it is approved with the account password or a trusted device.
- The local, never-synced secret items stay the source of truth; sync copies
  between them and the synced items. The duplicate-fingerprint key and usage
  times never sync.
- Requires the data-protection Keychain, so it is unavailable in ad-hoc builds.
  It runs only while MacAuth is unlocked.
- Merging (`SyncPlanner`, MacAuthCore): per item, MacAuth compares this Mac's
  content, iCloud's, and a digest of the content both last agreed on (stored in
  preferences; digests only, no names or secrets). The side that changed wins;
  if both changed, the newer edit wins. Deleting leaves a deletion record, so a
  deleted account doesn't come back from another Mac; an edit made here after
  another Mac deleted the account restores it.
- Trade-off people should know: with sync on, every Mac signed in to the Apple
  Account holds the secrets, and someone who controls the Apple Account and
  knows a device passcode could reach them.

## Privacy Lock

- Off by default. When turned on, MacAuth starts locked and defaults to
  locking after 5 minutes of inactivity. Other options: when MacAuth isn't the
  active app, after 1 or 15 minutes, or only manually. Locking on sleep/screen
  lock is on by default. Manual lock (⌘L) is always available.
- Unlock uses LocalAuthentication `.deviceOwnerAuthentication` (Touch ID,
  Apple Watch, or the Mac password).
- While locked: the window shows only the lock surface; codes, names, counts,
  and search results aren't in the view hierarchy; the menu bar extra shows
  only an unlock button; the code cache, cached secrets, revealed keys, and
  sensitive sheets are cleared; MacAuth's own clipboard copy is cleared
  (configurable).
- Changing Privacy Lock settings while locked (including turning it off from
  the Settings window) first requires unlocking.
- Fresh authentication is required for every setup-key reveal or copy, backup
  export, and deletion of more than one account.

## Clipboard

- Codes are copied only on an explicit action (button, click, context menu,
  Return/double-click, or ⌘C). Never automatically, never on generation.
- Only the unspaced digits are written, marked with the
  `org.nspasteboard.ConcealedType`/`TransientType` conventions so clipboard
  managers that honor them skip the item.
- Optional clearing after 15/30/60 seconds, and on lock: MacAuth clears only
  if the pasteboard's change count *and* contents still match what it wrote.
  Anything you copy afterwards is never removed. Copied setup keys are always
  cleared after one minute.
- The pasteboard is read only when you choose Paste, or at a scheduled clear
  to compare ownership.

## Encrypted backup format (`.macauthbackup`, version 1)

| Field | Size | Notes |
| --- | --- | --- |
| magic | 8 | `MACAUTHB` |
| version | 2 | big-endian, currently 1; newer versions are refused |
| kdf | 1 | 1 = PBKDF2-HMAC-SHA256 |
| iterations | 4 | calibrated to ~0.5 s on the exporting Mac, minimum 600,000; 100,000–20,000,000 accepted on import |
| saltLength + salt | 1 + 16…64 | 32 random bytes |
| nonce | 12 | random |
| ciphertext ‖ tag | rest | AES-256-GCM; the whole header is authenticated as AAD |

- PBKDF2 comes from CommonCrypto (`CCKeyDerivationPBKDF`); AES-GCM from CryptoKit.
- Plaintext is a JSON document of accounts (secrets as raw bytes), wiped from
  owned buffers after encryption/decryption.
- Wrong password and tampering are indistinguishable by design
  (“incorrect password, or the file was changed or damaged”).
- Passwords must be at least 10 characters; there is no hint and no recovery.
- Import merges: duplicates (same secret and parameters) are skipped; a
  summary reports added / skipped / invalid / failed counts.
- Tests cover round trip, wrong password, every-length truncation, bit flips
  in each header field and the ciphertext, iteration downgrade, future
  versions, unknown KDFs, and invalid decrypted contents.

## Provisioning parser hardening

- Input length bounds before parsing (4 KB links, 16 KB transfer codes).
- Strict Base32; secrets must be 80–1024 bits (short-but-valid keys warn).
- Duplicate parameters, unknown algorithms, unsupported digits, out-of-range
  periods, and missing or malformed HOTP counters are errors.
- Issuer label/parameter mismatch is a visible warning.
- Transfer codes: bounded protobuf reader (varint length, field lengths,
  ≤ 200 entries, ≤ 12 KB), version check, batch validation; unsupported
  entries are skipped and counted, never guessed.
- Error messages never echo the secret or the raw payload.

## Logging, diagnostics, and redaction

- `Logger` categories: app, vault, keychain, capture, lock, backup, updates.
  Only enum categories and numeric status codes are logged, as `.public`.
- Signposts (launch, repository load, OTP batch refresh, screen still, QR
  detection, bulk import) carry no metadata.
- Diagnostics (Help › Diagnostics…) contain version, macOS, architecture,
  permission state, Keychain mode, schema version, counts, update status, and
  recent error *categories*. No issuer/account text, secrets, codes, URIs,
  images, or paths. Tests assert this with sentinel values.

## Screen-capture exclusion

Settings › Capture & Privacy offers "Ask macOS to hide MacAuth windows from
screen sharing" (`NSWindow.sharingType = .none`). It is off by default and
labeled best effort: some capture paths may still see MacAuth's windows, and
MacAuth makes no stronger claim.

## Updates

Sparkle 2.10.0 (exact pin), started by MaclovingKit with the free-app feed
`https://macloving.app/api/v1/apps/macauth/appcast.xml`. EdDSA signature
verification is always on and Apple code signing is required for distributed
builds. As a free app MacAuth never signs in to Macloving and never touches the
shared Macloving Keychain group. Its only Keychain access group is its own,
`YOURTEAMID.com.macloving.macauth`: it gives Developer ID builds the
application identifier the data-protection Keychain needs, and keeps OTP
secrets private to MacAuth. Update checks send only what
Sparkle sends (app version, macOS version). With an empty public key, or in UI
tests, Sparkle is never instantiated. See Release.md.
