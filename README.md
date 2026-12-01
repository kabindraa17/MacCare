# MacCare

A native macOS storage analyzer and cleanup utility built with Swift 6 and SwiftUI.

MacCare helps you see what's using space on your Mac, find files that may be unnecessary, and recover space safely. You decide what happens to every file: MacCare never deletes anything permanently. Cleanup moves items to the Trash, so you can restore them in Finder.

All analysis happens on your Mac. There's no account, no telemetry, and no network access.

## Status

Under active development, in phases.

| Phase | Scope | Status |
| --- | --- | --- |
| 1. Foundation | Architecture, dashboard, folder access, scanner, progress and cancellation | Done |
| 2. File Management | File browser, selection, Quick Look, Finder integration, Move to Trash | Done |
| 3. Storage Analysis | Large and old files, folder size visualization | Done |
| 4. Advanced Cleanup | Duplicates (SHA-256), junk cleaner, developer cleanup | Planned |
| 5. Management and Diagnostics | Applications, cleanup history, diagnostics, settings | Planned |
| 6. Polish | Performance, accessibility, error handling | Planned |

## Requirements

- macOS 14 Sonoma or later
- Xcode 26 or later

## Building

1. Open `MacCare.xcodeproj` in Xcode.
2. Under *Signing & Capabilities*, choose your own development team.
3. Press ⌘R to run, or ⌘U to run the tests.

From the command line:

```sh
xcodebuild -project MacCare.xcodeproj -scheme MacCare -destination 'platform=macOS' -only-testing:MacCareTests test
```

## Permissions

MacCare runs in the **App Sandbox**, so it can only read folders you choose with the folder picker. It remembers those folders with security-scoped bookmarks, and you can remove them any time in Settings.

**Full Disk Access** is optional. Without it, macOS-protected data (such as Mail, Messages, Safari and other apps' containers) is reported as unreadable rather than estimated.

## Architecture

MVVM with Clean Architecture layers:

```
MacCare/
├── App/            Entry point, AppState, dependency container, navigation
├── Core/           Service protocols, errors, utilities
├── Domain/         Entities, repository protocols, use cases
├── Data/           Scanner actor, volume info, persistence, repositories
├── Features/       Dashboard, Storage Analyzer, Settings, …
└── Shared/         Reusable SwiftUI components and extensions
```

- Filesystem scanning runs in a background actor and can be cancelled.
- Large & Old Files and the Storage Analyzer's treemap work from the latest scan result, so
  changing a filter never rescans the disk. Filtering runs in the background against an index built
  once per result. Packages such as apps and photo libraries are listed as single items, never
  opened up, so files inside them can't be removed one by one. Ages use last-modified dates.
- Every Move to Trash goes through one cleanup engine. It applies hard safety rules (system paths,
  essential folders, scan-location roots, anything outside granted folders) and re-checks that each
  item hasn't changed since it was selected. It uses `FileManager.trashItem` only, never permanent
  deletion, and records every outcome in a local history.
- Services are behind protocols so tests can replace them with fakes.
- Tests use Swift Testing and run only against temporary folders, never real user data.
