# Better Activity Monitor

Native macOS 26+ system monitor. Preserve the eight-page organization inspired by Windows Task Manager while using macOS controls, terminology and telemetry. Support English and Simplified Chinese.

## Project layout

- `Package.swift`, `Sources/BetterActivityMonitor/`, `Tests/BetterActivityMonitorTests/`: Swift 6.2+ executable and Swift Testing suite.
- `Application.swift` starts AppKit or the isolated `--benchmark` path. `MonitorWindow.swift` owns scheduling. The `Monitor` actor owns samplers, deltas and the SQLite history store.
- `Resources/Info.plist` declares the application identity. `scripts/GenerateIcon.swift` creates the icon at build time. `scripts/build.sh` tests or packages and ad-hoc signs the app.

## Constraints

- Prefer Apple frameworks. Use only MIT-compatible dependencies. Fix warnings at the source; do not suppress them.
- Use `Metric` and `MetricAvailability` for unavailable readings. Show `—` with the reason instead of a fabricated zero. Respect unified memory, launchd and the lack of hard CPU affinity on macOS.
- Before each process mutation, re-check PID, start time, ownership and executable UUID. Tree actions must not include new processes outside the confirmed selection.
- Keep collection, process control and disk I/O off the main thread. Use monotonic deltas, bounded chart history and reusable cells. Avoid per-frame allocations. Preserve low-power throttling and the pause/occlusion policy.
- Preserve existing settings and on-disk history. Use isolated temporary data in tests. Never commit build outputs, profiles, private telemetry, signing credentials or personal data.

## Verification

```bash
./scripts/build.sh test
./scripts/build.sh
"dist/Better Activity Monitor.app/Contents/MacOS/BetterActivityMonitor" --benchmark 100
open "dist/Better Activity Monitor.app"
```

For UI changes, exercise the affected interactions in the app. Check appearance, localization and narrow windows. For sampling changes, compare CPU time and footprint at the same cadence, including paused and occluded states. Local builds are ad-hoc signed, not notarized.

Use Conventional Commit subjects for project commits.
