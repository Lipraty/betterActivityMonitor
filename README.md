# Better Activity Monitor

[简体中文](README.zh-CN.md)

A native macOS system monitor written in Swift and AppKit. Its page layout is inspired by Windows Task Manager. Measurements and controls use macOS APIs: Mach, libproc, IOKit, SystemConfiguration and launchd.

## Build and run

Requires macOS 26 or later, Swift 6.2+ and the macOS 26 SDK or later from Xcode or Command Line Tools. No third-party packages or external repositories are required.

```sh
./scripts/build.sh test
./scripts/build.sh
open "dist/Better Activity Monitor.app"
```

Open `Package.swift` in Xcode for development. `./scripts/build.sh` generates the icon and packages a local, ad-hoc signed app. It is not notarized.

To measure sampling time and the command-line process footprint without using your history database:

```sh
"dist/Better Activity Monitor.app/Contents/MacOS/BetterActivityMonitor" --benchmark 100
```

## Using the app

- **Processes, Users and Details** show grouped apps, account totals and individual processes. Hold Control to freeze the list while choosing a row. Process actions check identity again before acting.
- **Performance** shows 60-second charts for CPU, memory, disks, network and GPU. Search also finds collapsed network interfaces. Unavailable readings show `—` with a reason. Disk and network rates are not percentages.
- **App History** reports measured CPU time and disk I/O. **Startup Apps** covers LaunchAgents, not every login item. **Services** shows native launchd jobs.
- **Settings** controls appearance, language, sampling and background recording. Search includes nested preferences and menu choices.

`⌃⌘S` toggles the sidebar. `⌘1`–`⌘8` switch pages, `⌘F` searches the current page, `Esc` clears the search, `⌘P` pauses or resumes updates, and `⌘R` refreshes once.

## Energy and local data

The default interval is one second. Low Power Mode limits updates to at most once every four seconds. Hiding, minimizing or fully covering the window stops automatic sampling unless five-second background recording is enabled. Pausing always stops the timer. Unobserved intervals aren't backfilled.

The app stores usage history locally in `~/Library/Application Support/BetterActivityMonitor/app_history.db`. It flushes buffered measurements once a minute and on clean exit. The standalone app imports preferences from the native preview once and continues using the same database. Use **Settings → Diagnostics & data** to clear local history.

[MIT license](LICENSE)
