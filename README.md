# MacCare

A native macOS storage analyzer and cleanup utility built with Swift 6 and SwiftUI.

MacCare helps you see what's using space on your Mac, find files that may be unnecessary, and recover space safely. You decide what happens to every file. Cleanup only ever moves items to the Trash, so you can restore them. The one permanent action is **Delete** in the Trash section, which always asks first and names what it will delete.

All analysis happens on your Mac. There's no account, no telemetry, and no network access.

## Status

Under active development, in phases.

| Phase | Scope | Status |
| --- | --- | --- |
| 1. Foundation | Architecture, dashboard, folder access, scanner, progress and cancellation | Done |
| 2. File Management | File browser, selection, Quick Look, Finder integration, Move to Trash | Done |
| 3. Storage Analysis | Large and old files, folder size visualization | Done |
| 4. Advanced Cleanup | Duplicates (SHA-256), junk cleaner, developer cleanup | Done |
| 5. Management and Diagnostics | Applications, cleanup history, diagnostics, settings | Done |
| 6. Polish | Performance, accessibility, error handling | Done |
| 7. Smart Care | One-step cleanup, similar photos, more junk types, end-to-end UI tests | Done |
| 8. Menu Bar and Monitoring | Menu bar, low-storage notifications, automatic scans, opening at login, Trash reminder | Done |
| 9. Scan Comparison | What grew or shrank since the previous scan of a folder | Done |
| 10. Unused Apps and Startup Items | Apps not opened in months, launch agents and login items | Done |
| 11. Trash | What's in the Trash, Put Back, and Delete for good | Done |
| 12. Security Check | How startup items and apps are signed, where they run from, and macOS's own protections | Done |
| 13. iCloud Downloads | Remove downloads of files safely in iCloud, and find files that aren't uploaded | Done |
| 14. Welcome and Animation | First-launch welcome guide, and animations for every feature, scanning and cleaning | Done |
| 15. Downloads | Installers for installed apps, unpacked archives, copies, unfinished and old downloads | Done |
| 16. Faster Scanning | Scan several folders at once, fewer at a time on hard disks and network volumes | In progress |

## Requirements

- macOS 14 Sonoma or later
- Xcode 26 or later

## Building

1. Open `MacCare.xcodeproj` in Xcode.
2. Under *Signing & Capabilities*, choose your own development team.
3. Press ⌘R to run, or ⌘U to run the tests.

From the command line:

```sh
# Unit tests
xcodebuild -project MacCare.xcodeproj -scheme MacCare -destination 'platform=macOS' -only-testing:MacCareTests test

# End-to-end UI tests (several minutes; they take over the screen while they run)
xcodebuild -project MacCare.xcodeproj -scheme MacCare -destination 'platform=macOS' -only-testing:MacCareUITests test
```

The UI tests launch MacCare with `MACCARE_UI_TESTING=1`, which only Debug builds understand. MacCare
then builds a throwaway Home folder inside its own container, with known large files, duplicates,
similar photos, caches and a Node project. The folder picker returns that folder, and Move to Trash
uses a Trash folder inside it, so the tests never touch your files or your Trash. They never post
notifications or change your login items either. The first run asks for Accessibility permission for
the test runner.

Leave the Mac alone while the UI tests run. If another app comes to the front, MacCare can launch
without its window or miss a click, and tests fail for reasons that have nothing to do with the code.

The animations are [Lottie](https://github.com/airbnb/lottie-ios) files in
`MacCare/Resources/Animations`, played with the `lottie-spm` package, MacCare's only dependency.
They're generated, not drawn by hand: change `Tools/Animations/generate_animations.py` and run it
again with `python3 Tools/Animations/generate_animations.py`. With Reduce Motion on, and in UI
tests, each shows a still frame.

## Permissions

MacCare runs in the **App Sandbox**, so it can only read folders you choose with the folder picker. It remembers those folders with security-scoped bookmarks, and you can remove them any time in Settings.

**Full Disk Access** is optional. Without it, macOS-protected data (such as Mail, Messages, Safari and other apps' containers) is reported as unreadable rather than estimated, and MacCare can't list the Trash. The Trash section then shows only the items MacCare moved there, which it can still find by their paths, and says Full Disk Access shows the rest. It also needs access to your Home folder.

**Notifications** are only requested when you turn on a setting that sends them: low-storage alerts, or reports after automatic scans. If you turn notifications off in System Settings, Settings in MacCare says so and links to the right page.

**Open MacCare at login** uses `SMAppService`, so macOS keeps the setting and lists MacCare in System Settings > General > Login Items. macOS may ask you to approve it there first.

**Applications** needs two folders: the Applications folder, to move apps to the Trash, and your Home folder, to find the files apps keep in Library. The module explains which is missing and offers to add it.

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

- Filesystem scanning runs in a background actor and can be cancelled. Folders stored only in
  iCloud or another cloud service (marked "dataless" by macOS) are never opened, since listing one
  makes macOS download it first, which can take minutes or hang. They take no space on this Mac, so
  they're shown with an iCloud badge and no size. File categories come from name extensions rather
  than a content-type lookup per file.
- Scans list several folders at once: up to 8 workers on an SSD (two fewer than the Mac's
  processors), and 2 on a hard disk or network volume, as macOS reports the volume. A worker that
  finishes picks up the next folder any other worker reaches, and a worker waiting for others gives
  its turn away, so a single large folder doesn't hold the rest up. Results don't depend on the
  number of workers: children are sorted by size then name, the hard link counted is the one whose
  path sorts first, and a capped list of unreadable items keeps the first by path. On a warm disk
  this is about 3.5× faster for 40,000 files.
- Large & Old Files and the Storage Analyzer's treemap work from the latest scan result, so
  changing a filter never rescans the disk. Filtering runs in the background against an index built
  once per result. Packages such as apps and photo libraries are listed as single items, never
  opened up, so files inside them can't be removed one by one. Ages use last-modified dates.
- The Smart Junk Cleaner and Developer Cleanup apply rules to the latest scan result, so they read
  nothing extra from disk. Each rule explains what the items are and what removing them does, and
  rates them Safe, Review or Caution. Ratings are advice: nothing is checked until you choose.
  Caches that hold iCloud, account or security state are never listed, each item appears in only
  one module, and MacCare warns when an app that uses the items is running. Project folders such as
  `node_modules` or `build` are listed only next to their project file (`package.json`,
  `pubspec.yaml`, `build.gradle`, …), and never inside Library, hidden folders, apps or other
  dependencies. Unfinished downloads are rated Review, or Caution if they changed in the last day,
  since a download still running looks the same.
- Smart Care combines the Smart Junk Cleaner, Developer Cleanup and Large & Old Files on one
  screen for the latest scan. Items rated Safe are checked for you once per scan; everything else,
  including large files, stays unchecked until you choose. Cleaning uses the same review and cleanup
  engine as every other module.
- Similar Photos makes a small thumbnail of each image with ImageIO (from the image itself, never
  an embedded preview, which can be letterboxed or out of date) and reduces it to a 64-bit
  difference hash, so resized, recompressed and slightly edited versions of a photo hash alike.
  Each group is built around its highest-resolution photo, the one to keep, and every other photo
  in it differs from that one in only a few bits, so chains of gradually changing shots are never
  merged. Nothing is checked automatically, and photos inside a Photos library are never included.
- Monitoring runs only while MacCare is open. Closing the window keeps MacCare running in the menu
  bar, and opening it at login keeps it watching. The menu bar window shows the startup disk's free
  space, the latest scan with Scan Again, and shortcuts into the main window. There's only ever one
  main window: the menu bar and notifications bring it back instead of opening another.
- The startup disk is checked every five minutes, when the Mac wakes, and when you switch to another
  app. A low-storage notification is sent once when free space reaches the level you chose, again if
  it gets worse, and once a day while the disk stays almost full, never more than once an hour.
  Nothing is sent again until free space recovers and drops again. What was reported is saved, so
  quitting and reopening MacCare never repeats an alert, and an alert is only recorded once it can
  be shown, so the first one isn't lost while MacCare is still asking for permission.
- Automatic scans run daily or weekly on one scan location, and only measure. A new scan clears
  every checkbox and every feature's results, so a scan that's due waits until MacCare isn't in
  front, nothing is checked, no cleanup, search or Put Back is running, and no duplicate or similar
  photo search found something in the last day. Settings explains what it's waiting for. A scan you
  stop, or one that fails, waits a full interval before the next try. When a scan finishes, a
  notification reports what Smart Care found, and clicking it opens Smart Care.
- Moving items to the Trash doesn't free space; emptying the Trash does, and MacCare never empties
  it. So the Dashboard and the menu bar show how much MacCare moved is still in the Trash, with a way
  to show those items in Finder, and the low-storage notification says how much emptying the Trash
  would free. Items MacCare sees in the Trash always count, and items put back or no longer in the
  Trash never do. Without Full Disk Access, macOS hides the Trash, so items MacCare can't check count
  only for a week after they were moved, the reminder says it can't be sure, and notifications don't
  mention them. Items that can't count again (gone, put back, or old and unchecked) aren't looked up
  again until MacCare reopens, and checks when MacCare comes to the front happen at most every 30
  seconds, so a long history stays cheap.
- Each scan saves the size of every folder of 10 MB or more, up to four levels deep, and keeps the
  last three of each scan location. The next scan of the same folder is compared with the previous
  one: the Dashboard lists folders that grew or shrank by 100 MB or more, biggest first, and the
  automatic-scan notification leads with the biggest growth. When one subfolder accounts for three
  quarters of a change, the subfolder is shown instead, so the list points at where the space went.
  Packages count as single items, and a change in the scan settings for hidden files or exclusions
  is noted, since it changes what's counted. Folders with a small net change are still looked into,
  so growth in one subfolder and shrinking in another are both listed. A folder MacCare could read
  in one scan but not the other (for example after turning on Full Disk Access) is flagged, and
  notifications never report it as growth. Cleanups update the comparison and its saved sizes, so
  the card always matches the rest of the Dashboard, and the next scan shows what changed since
  the cleanup. Clicking a change opens that folder in the Storage
  Analyzer, or the nearest folder above it if it's gone. Full scan results aren't kept between
  launches, so after MacCare reopens, changes open in Finder instead.
- The Duplicate Finder groups files from the scan by size, rules out most of them by comparing a
  sample from the start and end of each file, then confirms the rest with a full SHA-256 of their
  contents. Hashing runs in parallel in the background and can be stopped. Files that changed since
  the scan or while being read, and extra hard links to the same file, are left out. Library and
  hidden files are skipped unless you include them.
- MacCare always keeps at least one copy of a duplicate. The list won't let you check the last
  copy, and right before moving each file the cleanup engine confirms that another copy still
  exists unchanged; if it can't, the file stays.
- Every Move to Trash goes through one cleanup engine. It applies hard safety rules (system paths,
  essential folders, scan-location roots, anything outside granted folders) and re-checks that each
  item hasn't changed since it was selected. It uses `FileManager.trashItem` only, never permanent
  deletion, and records every outcome in a local history.
- Folders protected in Settings are a hard rule in the cleanup engine, alongside the system rules:
  a protected folder, anything inside it, and any folder containing it are never moved, whichever
  feature selected them. The engine reads them before every cleanup.
- Cleanup History records every outcome, including skips and failures, and checks where each trashed
  item is now. Put Back moves an item from the Trash to where it was only if nothing is there now,
  its folder still exists, the original location passes the same safety rules, and the item in the
  Trash is the one MacCare moved (matched by file system identifier). It never replaces anything.
  Retention in Settings removes old records only, never items.
- Applications lists apps from `/Applications` and `~/Applications`, finds each app's files in
  Library by bundle identifier (and, rated less certain, by name), and uninstalls through the same
  review and cleanup engine. Apps that come with macOS and running apps can't be removed. Items
  that may hold your data, such as Application Support and containers, start unchecked. Leftovers
  are Library files named after bundle identifiers that Launch Services can't find on this Mac;
  ones sharing a developer with an installed app are rated Caution.
- Applications can show only apps not opened in 3, 6 or 12 months, from the last-opened date
  Spotlight records. An app never opened counts from when it was added, so a new app isn't called
  unused, and apps that come with macOS never are. When Spotlight has no record of any app being
  opened, MacCare says so instead of guessing. The Dashboard links to the apps not opened in six
  months.
- Startup lists launch agents and daemons (in your Library folder, for all users, and system
  ones) and the login items and agents inside apps, with the app each belongs to and whether the
  program it starts is gone. Apple's own items are left out. MacCare only reads these files: it
  never loads or unloads anything, and only items in your own Library folder can be moved to the
  Trash, which takes effect after you log out or restart. The App Sandbox doesn't let MacCare see
  which items you've allowed, or the apps that open at login, so Startup links to System Settings.
- The Trash section lists what's directly in the Trash, as Finder shows it, with sizes and when
  each item was trashed. Put Back works for items MacCare moved, through Cleanup History and its
  checks; Finder knows where other items came from, so those get Show in Finder. Delete is the only
  permanent action in MacCare: it asks first, naming the items and their size, then deletes an
  item only if it's directly inside the Trash folder and is still the item that was listed.
- iCloud Downloads lists files from the latest scan, at least 10 MB by default, that are downloaded
  copies of files stored in iCloud Drive or another cloud service, using the status macOS keeps
  for each one (reading it never downloads anything). Removing a download frees its space; the file
  stays in iCloud and downloads again when opened. Only files fully uploaded with nothing waiting
  can be checked, and right before each one MacCare checks again that it's in a granted folder, not
  in a protected one, still fully uploaded and unchanged; macOS also refuses for anything not
  uploaded. Nothing is deleted or moved to the Trash. If macOS doesn't let MacCare remove a
  download, the results say so and show the files in Finder, where Remove Download works. Files
  that aren't uploaded, for example because iCloud storage is full, are called out with the reason,
  since this Mac has the only copy.
- Downloads sorts what's directly inside the Downloads folder of the latest scan (a folder there
  counts as one item) into installers, archives already unpacked, files downloaded more than once,
  unfinished downloads, and downloads not added or opened in a chosen time (6 months by default),
  each listed once. Installers (`.dmg`, `.pkg`, `.xip`, and archives named after an app) are
  matched to the apps in `/Applications` and `~/Applications` by name, ignoring versions and words
  like "universal" or "installer"; one newer than the installed app, or with no matching app, is
  flagged. An archive counts as unpacked when a folder, app or file named like it is next to it.
  Copies are confirmed by SHA-256, and the copy kept is the one without a copy number, then the
  oldest; a copy is moved only if the kept one is still there, unchanged. When a download was
  added comes from the file system, and when it was last opened from Spotlight. Everything goes to
  the Trash through the usual review.
- Security Check isn't an antivirus: it reports facts MacCare checked and never calls anything
  malware. It checks who signed each startup item's program (including items named like parts of
  macOS, which Startup leaves out) and each app, offline, with the Security framework, and rates
  what it finds Needs Attention, Unusual or Looks Normal, with the reasons. Needs Attention means
  a broken signature, an unsigned program no app claims, an Apple-style name not signed by Apple, a
  program in a temporary or shared folder, a script in your own folders, or a command that
  downloads or decodes something. A startup item belongs to an app when it's inside it, named
  after it, or signed by the same developer team. Homebrew's programs are explained, not flagged.
  The first check reads each app's program; Check Every File also checks everything inside apps.
  Signatures are never cached, since an app's folder keeps its date when a file inside it changes.
  Without the network, notarization usually can't be confirmed, so it's only mentioned when it is.
  It also shows whether XProtect (its version and when it was updated), FileVault, System
  Integrity Protection, Gatekeeper, the firewall and security responses are on, from files and the
  tools macOS includes; anything the sandbox blocks says "Can't check". Only items in your own
  Library folder can be moved to the Trash, through the usual review.
- System Diagnostics rates startup-disk free space (counting purgeable space macOS can free), and
  from the latest scan lists broken symbolic links (checked on disk; links MacCare can't follow are
  counted, not reported as broken), unfinished downloads, unreadable items, and how much the Trash
  holds. Package contents, the Trash and app containers are never listed.
- Settings are stored as JSON and decoded leniently, so adding a setting never invalidates an older
  file. Scan settings (hidden files, exclusions, large-file size) apply to the next scan.
- Selection totals are worked out when read, not on every change, so checking a large group (which
  checks its items one by one) stays fast: 20,000 items take under half a second.
- Rows that VoiceOver reads as one element report whether they're checked and offer Check and
  Uncheck actions. Scans, duplicate searches, cleanups and Put Back announce when they finish.
- Errors are shown one at a time, in order; repeats are shown once. A full disk gets a plain
  explanation. Scan locations MacCare can't open (moved, deleted, unmounted, or in the Trash) are
  flagged in Settings with a way to locate them again, and are left out of the folders features
  may change.
- Services are behind protocols so tests can replace them with fakes.
- Tests use Swift Testing and run only against temporary folders, never real user data.
