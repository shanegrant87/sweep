<img src="docs/icon.png" width="128" alt="Sweep icon">

# Sweep

A simple macOS cleanup app. Sweep scans for clutter and moves what you pick to the Trash, so you can undo until you empty it.

## What it cleans

**Safe to clean** (checked by default)

- User caches (except Apple's own), logs, and Xcode derived data
- Xcode device support files, and simulators for removed runtimes (removed with `simctl`, deleted for good)
- Developer caches: npm, Homebrew, CocoaPods, Yarn, pip, and Gradle
- Browser caches: Chrome, Brave, Edge, Arc, Firefox, and Safari (sign-ins are kept; open browsers start unchecked)
- Video app caches: Premiere, After Effects, and DaVinci Resolve
- Mail attachment copies

**Review first** (nothing picked, choose file by file)

- The Trash (deleted for good, needs Full Disk Access)
- Large files over 1 GB
- Downloads added more than 90 days ago
- Installers (.dmg, .pkg, .xip, .iso)
- iPhone and iPad backups (needs Full Disk Access)
- Duplicate files over 1 MB, keeping the oldest copy
- Apps with no sign of use in 6 months (apps with no evidence either way are left out)

## Build

Requires Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen generate
open Sweep.xcodeproj
```

## App icon

The icon is drawn in code. To change it, edit `Tools/make-icon.swift`, then run it and resize the output into `Sweep/Assets.xcassets/AppIcon.appiconset`.

## Install

Download the latest `Sweep-x.y.dmg` from [Releases](../../releases), open it, and drag Sweep to Applications. It's signed and notarized, so it opens without warnings.

## Release a new version

```bash
Tools/release.sh 1.1
```

Sweep checks for updates on its own (and from Sweep > Check for Updates), using Sparkle and the `appcast.xml` attached to the latest release. Update files are signed with an EdDSA key kept in the login keychain under the account `sweep`. Back it up with `generate_keys --account sweep -x <file>`: without it, new versions can't be delivered as updates.

This archives, signs with Developer ID, notarizes with the Apple account signed in to Xcode, builds the DMG, and publishes a GitHub release.
