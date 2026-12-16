# DynamicIsland guide

[Download and installation](../README.md#install) · [Player](#player-and-timer) · [Displays](#displays-and-files) · [Visualizer](#sound-visualizer) · [Permissions](#permissions) · [Codex](#codex-activity) · [Updates](#updates)

## Player and timer

Music, Spotify and supported browsers report playback to the island. Automatic mode keeps the current player while it plays, then follows the most recently started player. Click the player name or swipe over the artwork or player name to pin a source. Each browser contributes its active media page. A pin changes the target of the controls, survives a restart and temporarily falls back to automatic selection if the source disappears. Choose **Automatic** to clear it.

Drag the timeline to seek. If a page pauses to buffer, the playhead waits for playback to resume. After 350 ms, a glint moves from the playhead to the end of the timeline. The compact view shows three dots tinted by the artwork.

<p align="center">
  <img src="../assets/compact-music.png" width="380" alt="Compact island with the cover on the left and the visualizer on the right">
</p>

Click a timer preset to start a countdown. When two activities share the island, click the bubble to swap them. Swipe sideways on the trackpad to swap activities or change tracks. Swipe down to expand and up to collapse or dismiss an alert.

| Clock and timer presets | Running timer |
|:---:|:---:|
| ![Clock and six timer presets](../assets/expanded-clock.png) | ![Ten-minute timer with controls to add time, pause or cancel](../assets/expanded-timer.png) |

Click the output icon next to the battery to see connected devices. A checkmark identifies the active output. Switching devices preserves their volume settings. A case-opening animation shows battery levels available from macOS when AirPods become the output. The app reads the local Bluetooth report on connection or output change and omits missing readings.

<p align="center">
  <img src="../assets/alerts.png" width="380" alt="AirPods Pro output change alert">
</p>

## Displays and files

Click the menu bar icon or right-click the island, then choose **Settings…**. Choose the display with the notch, follow the cursor, use every display or pin the island to one monitor. In **Settings → Displays → Customize**, choose a monitor to adjust scale, hover, fullscreen behavior and visible activities. Displays without a notch have their own appearance setting. Per-display preferences survive reconnection and can be reset individually.

Approach along the menu bar from either side to move the nearest edge out of the way. From the right the bubble merges into the island first. Approach from below to interact with the island and its bubble.

Drop files or folders from Finder onto the island. Use the arrows to browse the shelf, drag the stack to transfer everything, or click × to remove a reference. A completed copy releases its references. Cancelling keeps them. Quitting or disabling the shelf clears the list. The original files stay in place.

## Sound visualizer

The default **No capture** mode animates the bars in the colors of the cover. For live levels on macOS 14.2 or later, open **Settings → Music → Animation** and choose **Follow player audio**.

- **YouTube and YouTube Music.** In Safari and Chrome, enable browser automation as described [below](#permissions). In Safari, if the current song loaded before DynamicIsland connected, live levels may start with the next song.
- **Yandex Music.** Safari may download up to 8 MB of additional audio per track for analysis in the tab. In Chrome, download and unpack the [source archive for 1.6.0](https://github.com/gdfaler/DynamicIsland/archive/refs/tags/v1.6.0.zip). Open `chrome://extensions`, enable **Developer mode**, click **Load unpacked** and select [Extensions/YandexMusic](../Extensions/YandexMusic). Keep that folder in place and reload the player. The extension runs only on `music.yandex.ru`.
- **Music, Spotify and other browser playback.** Turn on **Capture player audio if needed** to allow macOS audio capture when direct levels are unavailable. A browser can include sound from **all its tabs**, including calls. Some apps may hide sensitive content during capture. Leave this switch off to use only direct levels and the built-in animation.

The visualizer does not record the screen or save audio. See [Security](../SECURITY.md) for details.

## Permissions

| Feature | Access in DynamicIsland 1.6.0 |
|---|---|
| Music or Spotify | Grant Automation when the app asks to control the player. |
| Safari | Grant Automation and enable **Allow JavaScript from Apple Events** in the Develop menu. Safari’s advanced settings can show developer features. |
| Chrome, Brave, Edge or Arc | Grant Automation and enable **Allow JavaScript from Apple Events** under View → Developer in the browser. |
| Audio visualizer | The optional audio fallback may prompt for System Audio Recording. Direct browser levels work without that permission. |

You can decline a permission and keep using other features. See [Security](../SECURITY.md) for artwork downloads and update checks.

## Codex activity

<p align="center">
  <img src="../assets/codex.png" width="510" alt="Codex working below the music controls during a turn">
</p>

Use DynamicIsland 1.5.0 or later, the Command Line Tools and Python 3. From the [source checkout](../CONTRIBUTING.md#build-and-run), review and run the [installer](../scripts/codex-hooks.py).

```sh
./scripts/codex-hooks.py install
```

Review the five new commands in **Settings → Hooks** in Codex or enter `/hooks` in the CLI, then start a new turn.

The installer compiles a local relay under `$CODEX_HOME/dynamicisland`
(default `~/.codex/dynamicisland`), backs up an existing `hooks.json`, and keeps unrelated hooks.
Use `./scripts/codex-hooks.py remove` to disconnect, or hide it in DynamicIsland under **Settings → Activities**.

The hooks send JSON to the relay on standard input.
It posts only the event type and a hashed session/turn key over macOS distributed notifications.
No prompts, commands, replies or paths are forwarded or saved. These notifications are local and
unauthenticated, for display only. The relay never approves requests. Respond in Codex.

`UserPromptSubmit` starts a spinner. With **Settings → Activities → Codex approval alerts** enabled,
`PermissionRequest` highlights a request until the next
`PostToolUse` for that turn or its end. Automatic reviews can also trigger this event, so alerts start off. Parallel tool calls can clear the hint early.
Each `Stop` shows “Finished” for that turn, even if the island restarted mid-turn or other chats are active.
It signals the end of a turn regardless of outcome. Duplicate notifications are suppressed.
`Interrupt` clears silently. If a client disappears, entries expire after one hour without events.
The app must be running to receive events. No transcript polling or completion percentage is involved.

## Experimental Now Playing from any app

The **Now Playing from any app** option in **Settings → Music** is off by default. It can add players such as VLC or Tidal when they share playback information with macOS. Seeking in this mode takes effect when you release the timeline.

This option uses Apple’s private MediaRemote framework. A local helper runs through `/usr/bin/perl` and sends playback information to the app. See [the bridge](../Bridge/mrbridge.c) and [the Swift source](../Sources/MediaRemoteSource.swift). A macOS update can break the integration. Turn it off to keep using Music, Spotify and browser controls independently.

## Updates

When an update is available, click the green arrow or choose **Update available…** in the menu. Confirm to download the release and restart the app. If the app cannot update in its current folder, use the [release page](https://github.com/gdfaler/DynamicIsland/releases/latest).

The updater writes its result to `~/Library/Logs/DynamicIsland-update.log`. See [update verification](../SECURITY.md#updating-in-place) for details.
