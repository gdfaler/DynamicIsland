<div align="center">

<img src="assets/social-preview.png" width="820" alt="DynamicIsland">

# DynamicIsland

**Turns the MacBook notch into an iPhone-style dynamic island.**

Music, a timer, battery, volume and output devices — right around the camera cutout.
Native SwiftUI, documented system facilities by default (one clearly labelled experimental option aside), no third-party dependencies.

<img src="assets/expanded-music.png" width="640" alt="Expanded island with the player and visualizer">

</div>

---

## Features

- 🎵 **Music from several sources** — Music, Spotify, and the **browser (Safari, Chrome, Brave, Edge, Arc: YouTube, YouTube Music, SoundCloud, etc.)**. The one that started playing most recently becomes active.
- 🎚 **Playback control** — pause, resume and skip from the island. Drag the timeline to seek as you move in Music,
  Spotify and supported browsers. The playhead waits while a web player buffers. The experimental system player seeks on release.
- **Audio output** — open the island and click the audio icon beside the battery to choose a connected macOS
  output. The current device has a checkmark. The island leaves each device’s volume settings alone.
- 📊 **A visualizer driven by the real sound** — the bars dance to the spectrum of the music that's playing (FFT via vDSP), the bars are cut out of the track's artwork blurred beyond recognition, so each cover gives its own colors.
- 🫧 **Split island** — with two things going on at once (say, music and a timer), the second one detaches into a
  bubble beside the island, as on iPhone; click the bubble to swap them.
- **File shelf** — drag files or folders from Finder onto the island, then drag the name or icon to another app.
  Use the arrows to browse, the stack to drag everything, and × to remove a reference. All displays share one shelf.
  A completed copy releases its references. Cancelling keeps them. Originals stay in place. Disabling File shelf
  or quitting clears the in-memory list.
- 👆 **Trackpad gestures** — swipe sideways over the island for the next/previous track (or to swap the two
  activities), down to expand, up to collapse or dismiss an alert.
- ⬇️ **Download progress** — for files going to Downloads from apps that report their progress to macOS (the same
  thing the Dock shows).
- **Codex activity** (optional) — see when Codex is working, needs approval or has finished. See [setup](#codex-activity).
- ⏱ **Timer** — quick-start for 1–45 minutes, with a sound and a pop-out alert when it finishes.
- 🔋 **Alerts** — charger plugged in, low battery (20/10/5 %), volume change, output-device change (headphones, AirPods, speaker, HDMI…).
- 🖱 **Expand on hover** or by clicking — a panel with the player, clock and timer.
- 🖥 **Several displays** — choose where the island lives: the notch display (automatic), following the cursor, on every display, or pinned to one. It measures each display's notch and fits itself to it.
- 🪟 **Works without a notch** — on displays without a cutout the island sits on a virtual notch at the top centre, scaled to the display: hidden until needed, always visible, or always visible with expand-on-click.
- 🌍 **Localized** — English and Russian.
- ⚙️ **Settings** — the menu bar icon or a right-click on the island: what to show, which display, the look without a notch, expand on hover, haptics, running in fullscreen, launch at login.

At rest the island blends into the notch and stays out of the way; it stretches only when there's something to show.

## Screenshots

<div align="center">

| Compact player | Clock | Timer |
|:---:|:---:|:---:|
| <img src="assets/compact-music.png" width="260"> | <img src="assets/expanded-clock.png" width="260"> | <img src="assets/expanded-timer.png" width="260"> |

**Alerts** (charging, volume, device, timer):

<img src="assets/alerts.png" width="360" alt="Brief alerts">

</div>

## Requirements

- An Apple Silicon Mac. A notch is not required: without one the island uses a virtual notch.
- **macOS 14** or newer.
- **Command Line Tools** to build (`xcode-select --install`). Full Xcode is not required.

## Install

- **Download** the `.dmg` or `.zip` from [Releases](https://github.com/gdfaler/DynamicIsland/releases), drag the app to
  Applications. It's self-signed and not notarized, so the first time: right-click → **Open**, or run
  `xattr -cr /Applications/DynamicIsland.app`.
- **Homebrew** (this repository is its own tap; needs a current Homebrew):
  ```bash
  brew tap gdfaler/dynamicisland https://github.com/gdfaler/DynamicIsland
  brew trust gdfaler/dynamicisland     # recent Homebrew asks you to trust third-party taps
  brew install --cask dynamicisland
  ```
  The cask also clears the quarantine flag, so no right-click → Open is needed.
- **From source**: see below.

The island tells you when a new version is out (a green arrow with the version) and can **install it in place**: click
the arrow (or the chip in the expanded island, or *Update available…* in the menu), confirm, and the app downloads the
release from this repository, checks it against the SHA-256 GitHub publishes for it, replaces itself and restarts. The
check is one request to the public GitHub Releases API every 12 hours; turn it off with *Check for updates
automatically*. The old version is kept until the new one has started and stayed up, and is put back otherwise (the
outcome is logged to `~/Library/Logs/DynamicIsland-update.log`). A copy that can't modify its own folder (or a development build) is only pointed to the release page.

## Build & run

```bash
git clone https://github.com/gdfaler/DynamicIsland.git
cd DynamicIsland
./build.sh
open DynamicIsland.app
```

`build.sh` compiles `Sources/*.swift` into `DynamicIsland.app`, draws the icon and signs the app.
So the app doesn't ask for permissions again on every rebuild, the script creates a persistent self-signed
certificate **once** in a separate keychain (`dynamicisland-signing`) and signs with it — this way the granted
permissions (Screen Recording, Automation) survive rebuilds.

The app lives in the menu bar (it takes no Dock icon). You can move it to `/Applications` — permissions are tied
to the signature, not the path, so they won't fall off.

Prebuilt `.dmg`/`.zip` builds are on the Releases page (`./package.sh` makes them). The app isn't notarized:
on first launch right-click → Open, or run `xattr -cr /Applications/DynamicIsland.app`.

## Codex activity

With DynamicIsland 1.5.0 or later, run `./scripts/codex-hooks.py install` from the source checkout. This step requires
the Command Line Tools and Python 3. In Codex, review the five new commands in **Settings → Hooks** or enter
`/hooks` in the CLI, then start a new turn. The command compiles a local relay under `$CODEX_HOME/dynamicisland`
(default `~/.codex/dynamicisland`), backs up an existing `hooks.json`, and keeps unrelated hooks.
Use `./scripts/codex-hooks.py remove` to disconnect, or hide it in DynamicIsland under **Settings → Content**.

The [Codex hooks](https://learn.chatgpt.com/docs/hooks) send JSON to the relay on standard input.
It posts only the event type and a hashed session/turn key over macOS distributed notifications.
No prompts, commands, replies or paths are forwarded or saved. These notifications are local and
unauthenticated, for display only. The relay never approves requests. Respond in Codex.

`UserPromptSubmit` starts a spinner. `PermissionRequest` highlights a request until the next
`PostToolUse` for that turn or its end. Parallel tool calls in the same turn can clear the hint early.
Each `Stop` shows “Finished” for that turn, even if the island restarted mid-turn or other chats are active.
It signals the end of a turn regardless of outcome. Duplicate notifications are suppressed.
`Interrupt` clears silently. If a client disappears, entries expire after one hour without events.
The app must be running to receive events. No transcript polling or completion percentage is involved.

## Experimental: Now Playing from any app

Off by default (Settings → Content). macOS doesn't give third-party apps the system's "Now Playing", so by default the
island reads Music, Spotify and browsers through their own documented interfaces. The experimental option adds
**any other app** (VLC, Tidal, a podcast player…) through the private MediaRemote framework. Since macOS 15.4 only
Apple-signed processes may use it, so the app runs a small helper through `/usr/bin/perl` (Apple's own binary) and
reads its output; the code is in `Bridge/mrbridge.c` and `Sources/MediaRemoteSource.swift`. It can stop working after
a macOS update — when it does, turn it off; nothing else is affected.

## Permissions

The app works with documented facilities only and asks for the minimum — every prompt appears on its own, the
first time a feature needs it:

| Feature | Permission | Where to grant |
|---|---|---|
| Music / Spotify | Automation | a prompt appears on the first track |
| Music from the browser | Automation for the browser **+** Allow JavaScript from Apple Events | the prompt, plus Safari: Develop menu (Settings → Advanced → "Show features for web developers"); Chrome/Brave/Edge/Arc: View → Developer |
| Sound visualizer | Screen Recording (only the audio is used, video isn't read) | a prompt on the first playback; can be turned off in the menu |

If you don't use a feature, you don't need to grant its permission — everything else keeps working.

## How it works

macOS doesn't give third-party apps the system's locked-down "Now Playing", so the island gets by with
**documented facilities only**, without private APIs and without touching system processes:

- **Music and Spotify** — their own AppleScript interface (track, position, artwork, commands) plus the
  track-change notification (`com.apple.Music.playerInfo`, `com.spotify.client.PlaybackStateChanged`).
- **Safari / web** — the public `do JavaScript`: the island reads `navigator.mediaSession` and the
  `<video>/<audio>` tags straight from the page, and skips tracks with the site player's own buttons.
  Commands try the last known tab first and check the media element key again if the tab moved.
- **Visualizer** — system audio via **ScreenCaptureKit**, spectrum computed with **vDSP** (FFT), 5 bands
  (bass → treble) normalized by span so they don't stick at the maximum.
- **Battery/power** — IOKit Power Sources; **volume/devices** — CoreAudio; all notification-driven, no polling.

## Project layout

```
Sources/
  App.swift            entry point, menu bar menu, settings toggles
  IslandController.swift  an island window per display, display modes, cursor tracking
  Displays.swift       per-display notch measurement, identity and scaling
  IslandModel.swift    the island's state and geometry
  IslandView.swift     the island shape and collapsed views
  ExpandedView.swift   the expanded panel: player, clock, timer
  NowPlaying.swift     the music-source aggregator
  Players.swift        sources: Music/Spotify (AppleScript) and Safari/Chromium browsers (JavaScript hook)
  AudioMeter.swift     audio capture (ScreenCaptureKit) + spectrum (vDSP)
  Audio.swift          volume and output devices (CoreAudio)
  OutputPicker.swift   native audio output menu
  Power.swift          battery and power (IOKit)
  Countdown.swift      the timer
  Components.swift     equalizer (bars masked by the blurred artwork), battery, artwork, etc.
  Backdrop.swift       the artwork blurred for the visualizer
  FileShelf.swift      temporary file references, drag source and drop feedback
  CodexEvent.swift     optional local relay and event format
  CodexMonitor.swift   Codex activity and completion alerts
  Localization.swift   L() — string lookup
  Activities.swift     what the collapsed island shows (split island) and swipe recognition
  Downloads.swift      download progress published by other apps (NSProgress)
  Theme.swift          the notch shape, colors, animations
  Snapshots.swift      state snapshots for layout checks (ISLAND_SNAPSHOT_DIR)
Resources/             localizations (<lang>.lproj/Localizable.strings)
build.sh               build, icon, persistent signature
package.sh             builds dist/*.dmg and *.zip for a release
MakeIcon.swift         the app-icon generator
```

## Limitations

- On displays without a cutout the island is a virtual one (a black pill over the menu bar that shows only when active or hovered).
- The app is self-signed and distributed without Apple notarization.
- Players outside Music, Spotify and supported browsers require the optional experimental Now Playing integration.

## Contributing

Bug reports, feature ideas, translations and pull requests are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md).
Security issues: [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
