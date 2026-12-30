# Changelog

## 1.7.0

### Player and island

- Choose music sources, download progress and visualizer behavior in a quick tour on first launch. Existing installations keep their settings.
- Hide the island during fullscreen browser video. Move the pointer to the top center to bring it back.
- See artwork respond to the pointer and change focus between tracks. The visualizer grows from the center and turns into five gray dots on mute.
- Seek without haptic ticks and get a brief green glint when power connects. The macOS indicator handles ordinary volume changes.
- Reduce unnecessary redraws on inactive displays and keep the selected activity consistent across screens.

### Reliability

- Keep the current cover and visualizer colors when returning to a track while its previous artwork request is still pending.
- Discard late file names and completion alerts when download progress is turned off, including quick off/on changes.
- Show one result for repeated manual update checks. Stop before installation if signing information cannot be read.
- Check the actual replacement during launch, leave other previews running and keep a backup if the result is uncertain.

## 1.6.0

- Pick a player from the expanded island or leave it on **Automatic**. Switching from Spotify to a browser now updates the controls and the visualizer together.
- See three dots while a video buffers, or expand the island to see a glint on the remaining timeline. Connecting AirPods shows a case animation and available battery readings.
- Reach covered menu bar items by approaching from either side. The island moves out of the way and the activity bubble flows back into it.
- Choose English, Russian or the system language in the new Settings window. Customize the size, hover behavior and activities on each display.
- The visualizer uses an animation by default. On macOS 14.2 or later, choose **Settings → Music → Follow player audio** to get live levels from supported sites in Safari and Chrome. An optional audio fallback covers Music, Spotify and browsers. It can hear all tabs of the selected browser. [Setup and privacy](https://github.com/gdfaler/DynamicIsland/blob/v1.6.0/docs/guide.md#sound-visualizer)
- Codex shows work and completion by default. Turn on **Codex approval alerts** for manual reviews.

## 1.5.0

- Drag the timeline to seek in Music, Spotify and supported browsers. Pause and seek take priority over background checks.
- The playhead holds its position while a web player buffers and resumes from the actual playback time.
- Choose an audio output next to the battery in the expanded island. The current device has a checkmark.
- Drop files and folders onto the shared shelf, then drag them to another app from either display.
- See when Codex is working, needs approval or has finished with the optional [Codex integration](https://github.com/gdfaler/DynamicIsland/tree/v1.5.0#codex-activity).
- The visualizer uses blurred cover colors and selectively brightens dark artwork.
- Smoother hover transitions, better bubble placement on external displays and fewer redundant updates across screens.

## 1.4.0

- Split island: with two activities at once the second one detaches into a bubble; click it to swap them.
- Trackpad gestures: swipe sideways to skip tracks or swap activities, down to expand, up to collapse or dismiss.
- Download progress in the island, for apps that report it to macOS (Downloads folder). Can be turned off.

## 1.3.3

- **Safer updates.** The old version is kept until the new one has started and stayed up, and is put back otherwise.
  This applies to updates made *from* this version on.
- **Update check** no longer says "up to date" when GitHub refused or garbled the request.
- **Pages with several players:** the one you can hear is shown, not the longest one.
- **Permission hints** appear as soon as the problem is found and go away when the feature is switched off.
- **Now Playing from any app** (experimental): no busy loop if its helper process closes the pipe.

## 1.3.2

- **Spotify artwork** no longer disappears when the track changes.
- **Browser controls** go to the tab and player the island is showing, not to the first one with media.
- **Play/pause** returns to the real state if the command didn't work.
- **Visualizer** stays off after "Stop Sharing" or a declined permission (switch it off and on to try again); other
  capture failures are retried with a growing pause.
- **Web players:** seeking in the browser is picked up, and the position follows the playback speed.

## 1.3.1

- **Artwork.** A cover that isn't square (a video thumbnail) is shown whole in the middle of the square slot — not
  cropped, not stretched — with its own corners rounded.

## 1.3

- **Stable signing.** Releases are signed with one dedicated certificate (CI, protected environment), so macOS no
  longer asks for the Automation / Screen Recording permissions again after an update (the first update from an
  older, ad-hoc signed release asks once). The in-place updater only accepts an update signed by the same certificate.
- **Update in place.** Confirm an update and the app downloads the release, verifies its checksum and signature,
  replaces itself and restarts, with progress shown on the island. A copy that can't modify its own folder, or a
  development build, is pointed to the release page instead.

## 1.2

- **Update notifications.** The island announces a new release (green arrow and version; click opens the release
  page). Until you open it, a green chip with the version stays in the expanded island, the menu bar icon carries a
  green dot, and the alert repeats once a day. *Check for updates…* in the menu, and an option to turn the automatic
  check off.
- **Experimental: Now Playing from any app** (off by default; *Settings → Content*). Uses the private MediaRemote
  framework through a helper process, so it can break with a macOS update. Dedicated sources win when both report
  the same track.
- **Settings window** (menu → *Settings…*): General, Displays, Content, About.
- **Visualizer colors.** The artwork colors are harmonized (hues pulled toward the dominant one, contrast stretched, a soft
  foot-to-tip gradient on every bar) so a multicolored cover never gives clashing or flat bars.
- Contributor docs (CONTRIBUTING, SECURITY, code of conduct), issue and PR templates.
- CI (compile + localization check) and a release workflow that builds the `.dmg`/`.zip` on a version tag.
- Homebrew cask template (`packaging/homebrew`).

## 1.1

- **Several displays.** Choose where the island lives: the notch display (automatic), the display under the cursor,
  every display, or one pinned display. The island grows out of the notch when it moves.
- **Displays without a notch.** A virtual island, scaled to the display, in three styles: hidden until needed,
  always visible, always visible with expand-on-click. The size can also be set by hand.
- **Fits the notch automatically.** The notch is measured per display and follows changes of display scaling.
- **Chromium browsers.** Chrome, Brave, Edge and Arc are read like Safari.
- **Visualizer.** Sharp bars are cut out of the track's artwork blurred beyond recognition.
- **Localization.** English and Russian.
- **Releases.** `package.sh` builds a `.dmg` and `.zip`.

## 1.0

First release.
