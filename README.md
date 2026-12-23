<p align="center">
  <a href="https://macloving.app/apps/macauth"><img src="Docs/icon.png" width="128" height="128" alt="MacAuth app icon"></a>
</p>

<h1 align="center">MacAuth for Mac</h1>

<p align="center"><strong>Two-factor codes on your Mac, kept private.</strong></p>

<p align="center">
  <img alt="macOS: 26+" src="https://img.shields.io/badge/macOS-26%2B-1f6feb">
  <img alt="Mac: Apple silicon" src="https://img.shields.io/badge/Mac-Apple%20silicon-444">
  <img alt="License: GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-2ea043">
  <img alt="Price: Free" src="https://img.shields.io/badge/Price-Free-8957e5">
</p>

<p align="center">
  <a href="https://macloving.app/download/macauth"><strong>Download</strong></a> ·
  <a href="https://macloving.app/apps/macauth">Website</a> ·
  <a href="#features">Features</a> ·
  <a href="#questions">Questions</a> ·
  <a href="https://macloving.app/support">Support</a>
</p>

Get two-factor sign-in codes right on your Mac and set up new accounts from a QR code in a few clicks.

<!-- screenshot: Docs/screenshot-light.png and Docs/screenshot-dark.png go here once they exist -->

## What it does

MacAuth generates the verification codes websites ask for when you sign in with two-factor authentication. It's for anyone who signs in from a Mac all day and wants those codes close at hand.

It works with the standard time-based and counter-based codes most services use, in six or eight digits. Favorites, groups and search keep a long list of accounts manageable.

Use it to:

- Sign in without reaching for your phone
- Turn on two-factor for a new site without typing a long key
- Move to another Mac without setting every account up again

## Features

- **Scan from Screen:** Pick the window or display showing a QR code, then confirm the account.
- **Other ways to add:** Import a QR image, paste a setup link or type the key by hand.
- **Account transfer:** Bring accounts over from Google Authenticator with its transfer QR codes.
- **Privacy Lock:** Ask for Touch ID, Apple Watch or your password when idle, inactive or asleep.
- **Encrypted backups:** Save your accounts to a file protected by AES-256 and a password you choose.
- **Careful clipboard:** Copied codes can clear themselves, and only if nothing newer has been copied since.
- **Menu bar access:** Search and copy codes from the menu bar without opening the main window.

## Install

1. [Download MacAuth](https://macloving.app/download/macauth) from macloving.app.
2. Open the disk image and drag MacAuth to Applications.
3. Open it. MacAuth checks macloving.app for updates and installs them when you agree.

The download is signed and notarized by Apple. It's free, with no Macloving account.

## Requirements

- macOS 26 or later
- A Mac with Apple silicon

### Permissions

| Permission | Why |
| --- | --- |
| Screen & System Audio Recording | Only when you choose Scan from Screen, to read one still image of the window or display you pick. No audio and no continuous recording. |

## Privacy

- **Network:** Only macloving.app, to check for updates, and Macloving's file storage when it downloads one. Issuer marks are generated on your Mac, so no icons are fetched.
- **Your data:** Each secret key is its own Keychain item on this Mac, readable only while the Mac is unlocked. Account details stay in a local database. Screen images stay in memory only until the QR code is read. There's no account and no analytics. Sync between your Macs is off until you turn it on, and then goes through your own iCloud Keychain.

Read the full [privacy policy](https://macloving.app/privacy).

## Questions

### What if I forget my backup password?

That backup can't be opened. MacAuth has no way to recover the password, and it asks you to confirm you've stored it safely before saving.

### Does it need my camera?

No. MacAuth never uses the camera. QR codes come from your screen or from an image or PDF file.

### What if I'd rather not allow screen recording?

Only Scan from Screen needs it. Everything else in MacAuth works without it.

### What happens to accounts it can't import?

Transfer entries MacAuth can't represent exactly, such as MD5 ones, are skipped and counted, and malformed setup links are rejected with an explanation.

## Build from source

You need Xcode 27 or later.

```bash
git clone https://github.com/maclovingapp-org/MacAuth.git
cd MacAuth
open MacAuth.xcodeproj
```

Pick the **MacAuth** scheme, choose your own team under Signing & Capabilities, and press Run.

[Docs/DEVELOPMENT.md](Docs/DEVELOPMENT.md) explains how the code is laid out and tested.

## Help and contributing

- Found a bug or have an idea? [Open an issue](https://github.com/maclovingapp-org/MacAuth/issues).
- Want to send a change? Read [CONTRIBUTING.md](CONTRIBUTING.md) first.
- Found a security problem? Please report it privately. [SECURITY.md](SECURITY.md) explains how.

## More free Mac apps from Macloving

- [BrowserPick](https://github.com/maclovingapp-org/BrowserPick): The right browser for every link.
- [Clonewell](https://github.com/maclovingapp-org/Clonewell): Keeps a complete, verified copy of your Mac on another disk, up to date on a schedule and simple to restore.
- [Crossmount](https://github.com/maclovingapp-org/Crossmount): Read and write Windows and Linux disks on your Mac, right in Finder.
- [Edgehop](https://github.com/maclovingapp-org/Edgehop): Use one keyboard and mouse for your Mac and the PC beside it, moving the pointer across the shared screen edge.

See [all apps](https://macloving.app/apps).

## License

MacAuth is released under the [GPL-3.0 license](LICENSE). Third-party parts keep their own licenses.

The Macloving and MacAuth names, logos and icons are not covered by that license. Please use your own if you publish a changed version.

© 2026 Macloving, a Space Cherries LLC product.
