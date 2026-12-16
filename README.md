# DynamicIsland

**[Download for Mac](https://github.com/gdfaler/DynamicIsland/releases/latest)** · [Install](#install) · [Features](#features) · [Visualizer](docs/guide.md#sound-visualizer) · [Permissions](#permissions) · [Codex](#codex-activity) · [Help](#help)

Play music, set a timer and switch audio outputs from the top of your Mac display. DynamicIsland fits around the MacBook camera and works on external displays too.

<p align="center">
  <img src="assets/expanded-music.png" width="624" alt="Expanded island with playback controls, artwork, an audio output picker and timer presets">
</p>

**Apple silicon** · macOS 14 or later · English and Russian · Native SwiftUI · [MIT](LICENSE)

## Install

1. Download the `.dmg` from the [latest release](https://github.com/gdfaler/DynamicIsland/releases/latest).
2. Drag **DynamicIsland** to **Applications** and open it. Look for the icon in the menu bar.
3. Start a track and hover over the island. Right-click the island and choose **Settings…**. Under **General → Language**, choose English, Русский or the system language.

The app is self-signed. Apple has not notarized it. If macOS blocks the first launch, review the [security notes](SECURITY.md) and [Apple’s guidance](https://support.apple.com/en-us/102445).

<details>
<summary>Install with Homebrew</summary>

This repository also serves as the Homebrew tap. Review the [cask](Casks/dynamicisland.rb) before trusting it. The cask removes the macOS quarantine flag.

```sh
brew tap gdfaler/dynamicisland https://github.com/gdfaler/DynamicIsland
brew trust gdfaler/dynamicisland
brew install --cask dynamicisland
```

</details>

Prefer to [build from source](CONTRIBUTING.md#build-and-run)? You only need the Command Line Tools.

## Features

**Start a timer while music plays.** A bubble appears beside the player. Click it to swap the two activities.

<p align="center">
  <img src="assets/split.png" width="380" alt="Compact player with a separate 25-minute timer bubble">
</p>

- **Music and video.** Pause, skip or drag the timeline in Music, Spotify and [supported browsers](docs/guide.md#permissions). Pin a player or let the island follow playback automatically. The bars take their colors from the artwork and can follow the sound.
- **Audio output.** Choose a connected device beside the battery. Connecting AirPods shows a case animation and available battery levels.
- **File shelf.** Drag files onto the island, switch apps or displays, then drag them out again.
- **Alerts.** Follow download progress, battery changes and audio device connections.
- **Displays.** Choose one display, all displays or the one under the cursor. Adjust size, hover and activities per display.
- **Menu bar.** Approach from either side to reveal covered items. Approach from below to open the island.

[Explore the controls and screenshots](docs/guide.md) · [See what changed](CHANGELOG.md)

## Permissions

Music, Spotify and browser controls use Automation. The visualizer starts with an animation. On macOS 14.2 or later, [enable live levels](docs/guide.md#sound-visualizer) from supported sites in Safari and Chrome. Optional system audio capture can include every tab in the selected browser.

[Set up permissions](docs/guide.md#permissions) · [Network access](SECURITY.md#network-access) · [Experimental player support](docs/guide.md#experimental-now-playing-from-any-app)

## Codex activity

The optional [Codex integration](docs/guide.md#codex-activity) shows when a turn starts and finishes. Enable **Settings → Activities → Codex approval alerts** for manual reviews. Review and approve requests in Codex.

## Help

[Report a bug](https://github.com/gdfaler/DynamicIsland/issues/new?template=bug_report.yml) · [Suggest a feature](https://github.com/gdfaler/DynamicIsland/issues/new?template=feature_request.yml) · [Report a vulnerability privately](SECURITY.md#reporting-a-vulnerability) · [Contribute](CONTRIBUTING.md)
