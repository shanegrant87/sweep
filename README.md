<img src="docs/icon.png" width="128" alt="Sweep icon">

# Sweep

A simple macOS cleanup app. Sweep scans for clutter and moves what you pick to the Trash, so you can undo until you empty it.

## What it cleans

**Safe to clean** (checked by default)

- User caches, logs, and Xcode derived data
- Xcode device support files and simulators for removed runtimes
- Developer caches: npm, Homebrew, CocoaPods, Yarn, pip, and Gradle
- Video app caches: Premiere, After Effects, and DaVinci Resolve
- Mail attachment copies
- The Trash (deleted for good, needs Full Disk Access)

**Review first** (nothing picked, choose file by file)

- Large files over 1 GB
- Downloads added more than 90 days ago
- Installers (.dmg, .pkg, .xip, .iso)
- iPhone and iPad backups (needs Full Disk Access)
- Duplicate files over 1 MB, keeping the oldest copy
- Apps not opened in 6 months

## Build

Requires Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen generate
open Sweep.xcodeproj
```

## App icon

The icon is drawn in code. To change it, edit `Tools/make-icon.swift`, then run it and resize the output into `Sweep/Assets.xcassets/AppIcon.appiconset`.
