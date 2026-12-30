# Contributing to DynamicIsland

Thanks for helping! Bug reports, ideas, translations and code are all welcome.

## Ways to help

- **Report a bug** — use the [bug report form](https://github.com/gdfaler/DynamicIsland/issues/new?template=bug_report.yml). Include your macOS version, Mac model, and whether the
  display has a notch.
- **Suggest a feature** — use the [feature request form](https://github.com/gdfaler/DynamicIsland/issues/new?template=feature_request.yml). Features that need a new permission or a
  private API are discussed first (see *Principles*).
- **Translate** — copy `Resources/ru.lproj/Localizable.strings` to `Resources/<lang>.lproj/`, translate the values (the
  English text is the key), and add the language to `CFBundleLocalizations` in `build.sh`.
- **Send code** — see below.

## Build and run

Use an Apple silicon Mac with macOS 14 or later. Install the Command Line Tools with `xcode-select --install`.

```sh
git clone https://github.com/gdfaler/DynamicIsland.git
cd DynamicIsland
./build.sh
open DynamicIsland.app
```

Quit the copy in this checkout before rebuilding it. The build script leaves installed copies and other previews running. It creates a persistent local signing certificate in the `dynamicisland-signing` keychain on the first build and reuses it for later builds. Local builds and published releases have different signing identities.

Quick type-check without building the app:

```bash
swiftc -parse-as-library -typecheck -swift-version 5 -target arm64-apple-macos14.0 Sources/*.swift
```

Regression checks (fakes stand in for the applications, no permissions are asked): `scripts/test.sh`.

Layout check without clicking around: `ISLAND_SNAPSHOT_DIR=/some/dir DynamicIsland.app/Contents/MacOS/DynamicIsland`
renders each island state to a PNG and quits.

## Project layout

See the [component map and update decision](docs/architecture.md) for state ownership, asynchronous callbacks and recovery. The regression suite uses local release responses, synthetic file progress and disposable app directories. The updater tests substitute the launcher, process lookup and signature verifier. They never replace the installed app.

| Area | Entry points in [Sources](Sources) |
|---|---|
| Menu, settings and localization | `App.swift`, `Settings.swift`, `SettingsWindow.swift`, `Welcome.swift`, `Localization.swift` |
| Windows, displays and cursor tracking | `IslandController.swift`, `Displays.swift` |
| Activity selection, shape and gestures | `IslandModel.swift`, `Activities.swift`, `IslandLayout.swift`, `IslandMotion.swift` |
| Compact and expanded UI | `IslandView.swift`, `ExpandedView.swift`, `Components.swift` |
| Playback and artwork | `NowPlaying.swift`, `Players.swift`, `Backdrop.swift` |
| Optional player integration | `MediaRemoteSource.swift`, [C bridge](Bridge/mrbridge.c) |
| Visualizer, volume and output devices | `AudioMeter.swift`, `Audio.swift`, `OutputPicker.swift` |
| Timer, battery, downloads and file shelf | `Countdown.swift`, `Power.swift`, `Downloads.swift`, `FileShelf.swift` |
| Codex notifications | `CodexEvent.swift`, `CodexMonitor.swift`, [hook installer](scripts/codex-hooks.py) |
| Updates and visual checks | `Updates.swift`, `SelfUpdater.swift`, `Snapshots.swift` |

Music and Spotify expose playback state and controls through AppleScript. For supported browsers, the app reads the page’s Media Session metadata and media elements. The visualizer colors five bands from the blurred cover. `VisualizerRouter.swift` selects direct browser levels from [WebSpectrum.js](Resources/WebSpectrum.js), optional per-app audio from `SystemAudioTap.swift` or the built-in animation. The [Yandex Music extension](Extensions/YandexMusic) connects the player in Chrome.

## Principles

1. **Documented APIs only** by default (the one existing exception is the experimental *Now Playing from any app* option). An experimental feature that needs a private API must be optional, off by
   default and clearly labelled.
2. **Light at rest.** The idle island must stay cheap: no timers or capture while nothing is shown.
3. **Optional features, minimal permissions.** Ask for a permission only when the feature that needs it is used.
4. **Looks matter.** Smooth animation, crisp text, a pure black island.

## Pull requests

- Branch from `main`, keep changes focused, and describe *what* and *why*.
- Check that it builds (`./build.sh`) and, for UI changes, attach a screenshot or the output of the snapshot run.
- New user-facing strings go through `L("…")` and get a Russian entry (`scripts/check-localization.sh` checks this).
- For user-facing changes, add a line under *Unreleased* in [the changelog](CHANGELOG.md). Create the heading if needed.
- Commit messages: a short imperative subject and, if useful, a bulleted body.

## Releasing (maintainers)

Releases are signed with a dedicated self-signed certificate (`DynamicIsland Release Signer`), so every release carries the
same code-signing identity to help preserve permissions across updates. The certificate and its
password are the secrets `SIGNING_CERT_P12` / `SIGNING_CERT_PASSWORD` of the GitHub *Environment* `release`, which needs
the maintainer's approval and only accepts `v*` tags. The workflow checks the built app carries the expected
certificate SHA-1 and fails otherwise; to rotate the certificate, create a new one, update the secrets and the
`RELEASE_CERT_SHA1` in `release.yml` (users are asked for the permissions once more).


Bump `VERSION` in `build.sh`, move *Unreleased* to the new version in `CHANGELOG.md`, tag `vX.Y` and push the tag — the
*Release* workflow builds the `.dmg`/`.zip` and attaches them to the GitHub release. Then update `version` and `sha256` in `Casks/dynamicisland.rb`.
