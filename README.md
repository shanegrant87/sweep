# Sweep

A simple macOS cleanup app. Sweep scans for clutter and moves what you pick to the Trash, so you can undo until you empty it.

## What it cleans

- User caches (`~/Library/Caches`)
- Logs (`~/Library/Logs`)
- Xcode derived data
- iOS simulators for runtimes that are no longer installed
- Downloads added more than 90 days ago (off by default)
- The Trash (deleted for good, needs Full Disk Access)

## Build

Requires Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen generate
open Sweep.xcodeproj
```
