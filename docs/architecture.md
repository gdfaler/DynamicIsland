# DynamicIsland architecture

This page describes the current source tree. See the [changelog](../CHANGELOG.md) for the changes included in each release.

## C4 component view · macOS application

The scope is the SwiftUI and AppKit application. Each row names a component, the state it owns and the direction of its calls or events. All components below run in one process.

| Component | Responsibility | Direction and mechanism |
|---|---|---|
| [AppDelegate](../Sources/App.swift) | Creates the shared services and applies preferences | → IslandController via a model factory. → DownloadMonitor and UpdateChecker via distinct Combine settings publishers |
| [IslandController](../Sources/IslandController.swift) | Tracks screens, window placement and pointer events | → One IslandWindow and [IslandModel](../Sources/IslandModel.swift) per display via AppKit callbacks |
| [Player adapters](../Sources/Players.swift) | Read player state and issue commands | → [NowPlaying](../Sources/NowPlaying.swift) via MediaSource callbacks. NowPlaying → selected adapter for playback control |
| NowPlaying | Owns the selected source, playhead, buffering state and cover | → IslandActivities and display models through Combine. A source, track and URL key deduplicates polls. A separate request ID rejects late artwork even after returning to the same track |
| [VisualizerRouter](../Sources/VisualizerRouter.swift) | Chooses direct levels, permitted process audio or animation | → [AudioMeter](../Sources/AudioMeter.swift) via frames or process IDs. [EqualizerBarsView](../Sources/Components.swift) → AudioMeter reports visibility |
| [DownloadMonitor](../Sources/Downloads.swift) | Owns the active progress subscription and file names | → IslandActivities via published state. → AppDelegate via a completion callback. Disabling invalidates the subscription before withdrawal callbacks can fire |
| [IslandActivities](../Sources/Activities.swift) | Combines playback, downloads, timer, Codex and shelf activity and remembers the shared selection | → IslandModel via Combine. Each model applies its display profile and manages local hover, alerts and expansion |
| IslandModel | Owns presentation on one display | → [IslandLayout](../Sources/IslandLayout.swift) for geometry. → [IslandView](../Sources/IslandView.swift) and [ExpandedView](../Sources/ExpandedView.swift) via SwiftUI observation |
| [UpdateChecker](../Sources/Updates.swift) | Owns update scheduling, the latest release and reminders | → AppDelegate and display models through callbacks and Combine. A manual check supersedes a pending automatic check. Menu and Settings share one manual request and result dialog |
| [SelfUpdater](../Sources/SelfUpdater.swift) | Verifies a confirmed download and prepares replacement | → AppDelegate via phase and failure callbacks. Launches a temporary shell script to finish after the application exits |

The application stores preferences in UserDefaults. Native players and browser tabs receive Apple Events. Supported tabs provide numeric levels through [WebSpectrum.js](../Resources/WebSpectrum.js). Optional Core Audio taps are scoped to selected processes, which can include every tab in a browser. The Codex relay publishes status through local distributed notifications. GitHub Releases supplies update metadata and archives over HTTPS. See [security and permissions](../SECURITY.md).

## ADR 001 · Confirm the installed copy before committing an update

**Accepted on 2026-12-30.** The updater owns the replacement and recovery decision. The installed application must exit before its bundle can be replaced. A separate preview can start or stop during that interval.

**Alternatives considered.** Testing a newly seen process name can select a preview. Comparing the text printed by a process listing can misidentify paths with non-ASCII characters. A permanent helper would add another component to sign, deploy and maintain.

**Decision.** Require a known signing identity for both bundles. Verify the archive digest, bundle metadata and code signature. Require a matching signing certificate unless the installed copy is explicitly ad hoc. Use the existing short-lived installer and reserve the destination with an atomic directory creation. Compare the staged executable and Info.plist with the verified download. After launch, query the executable file with macOS `lsof` and confirm that the same PID still holds it five seconds later. Recheck the files before releasing the backup.

**Consequences.** A failed launch or confirmed early exit restores the previous copy. An ambiguous observation retains both copies and records the outcome. An existing backup or reservation blocks another replacement. The installer sends no termination signal to other processes. The five-second check establishes process survival. A future requirement to verify UI readiness would justify an explicit startup acknowledgement.

**Verification.** Run [the regression suite](../scripts/test.sh). It simulates early exit, a second preview, mismatched staging, lost process identity, unavailable lookup, concurrent installation and recovery. For a release, repeat successful installation and early exit on disposable signed bundles in a path containing spaces and non-ASCII characters. Check the backup, installed version, [update log](guide.md#updates) and the continued operation of the unrelated preview.
