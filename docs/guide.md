# DynamicIsland guide

[Download and installation](../README.md#install) · [Player](#player-and-timer) · [Displays](#displays-and-files) · [Permissions](#permissions) · [Codex](#codex-activity) · [Updates](#updates)

## Player and timer

Music, Spotify and supported browsers report playback to the island. In version 1.5.0 the most recently started source becomes active. Drag the timeline to seek. If a page pauses to buffer, the timeline waits for playback to resume.

<p align="center">
  <img src="../assets/compact-music.png" width="380" alt="Compact island with the cover on the left and the visualizer on the right">
</p>

Click a timer preset to start a countdown. When two activities share the island, click the bubble to swap them. Swipe sideways on the trackpad to swap activities or change tracks. Swipe down to expand and up to collapse or dismiss an alert.

| Clock and timer presets | Running timer |
|:---:|:---:|
| ![Clock and six timer presets](../assets/expanded-clock.png) | ![Ten-minute timer with controls to add time, pause or cancel](../assets/expanded-timer.png) |

Click the output icon next to the battery to see connected devices. A checkmark identifies the active output. Switching devices preserves their volume settings.

<p align="center">
  <img src="../assets/alerts.png" width="380" alt="AirPods Pro output change alert">
</p>

## Displays and files

Click the menu bar icon or right-click the island, then choose **Settings…**. Choose the display with the notch, follow the cursor, use every display or pin the island to one monitor. On a display without a notch, choose when the virtual island appears.

Drop files or folders from Finder onto the island. Use the arrows to browse the shelf, drag the stack to transfer everything, or click × to remove a reference. A completed copy releases its references. Cancelling keeps them. Quitting or disabling the shelf clears the list. The original files stay in place.

## Permissions

| Feature | Access in DynamicIsland 1.5.0 |
|---|---|
| Music or Spotify | Grant Automation when the app asks to control the player. |
| Safari | Grant Automation and enable **Allow JavaScript from Apple Events** in the Develop menu. Safari’s advanced settings can show developer features. |
| Chrome, Brave, Edge or Arc | Grant Automation and enable **Allow JavaScript from Apple Events** under View → Developer in the browser. |
| Audio visualizer | Screen Recording grants access to the system audio stream through ScreenCaptureKit. Without access, the bars use a built-in animation. |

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
Use `./scripts/codex-hooks.py remove` to disconnect, or hide it in DynamicIsland under **Settings → Content**.

The hooks send JSON to the relay on standard input.
It posts only the event type and a hashed session/turn key over macOS distributed notifications.
No prompts, commands, replies or paths are forwarded or saved. These notifications are local and
unauthenticated, for display only. The relay never approves requests. Respond in Codex.

`UserPromptSubmit` starts a spinner. `PermissionRequest` highlights a request until the next
`PostToolUse` for that turn or its end. Parallel tool calls in the same turn can clear the hint early.
Each `Stop` shows “Finished” for that turn, even if the island restarted mid-turn or other chats are active.
It signals the end of a turn regardless of outcome. Duplicate notifications are suppressed.
`Interrupt` clears silently. If a client disappears, entries expire after one hour without events.
The app must be running to receive events. No transcript polling or completion percentage is involved.

## Experimental Now Playing from any app

The **Now Playing from any app** option in **Settings → Content** is off by default. It can add players such as VLC or Tidal when they share playback information with macOS. Seeking in this mode takes effect when you release the timeline.

This option uses Apple’s private MediaRemote framework. A local helper runs through `/usr/bin/perl` and sends playback information to the app. See [the bridge](../Bridge/mrbridge.c) and [the Swift source](../Sources/MediaRemoteSource.swift). A macOS update can break the integration. Turn it off to keep using Music, Spotify and browser controls independently.

## Updates

When an update is available, click the green arrow or choose **Update available…** in the menu. Confirm to download the release and restart the app. If the app cannot update in its current folder, use the [release page](https://github.com/gdfaler/DynamicIsland/releases/latest).

The updater writes its result to `~/Library/Logs/DynamicIsland-update.log`. See [update verification](../SECURITY.md#updating-in-place) for details.
