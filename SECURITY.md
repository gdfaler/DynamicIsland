# Security policy

DynamicIsland runs locally. Music, Spotify and browser controls use Automation. The visualizer defaults to an animation. With [Follow player audio](docs/guide.md#sound-visualizer) enabled, the app runs an analyzer in supported browser tabs. It reads numeric frequency levels. The optional [Chrome extension](Extensions/YandexMusic) runs only on `music.yandex.ru`.

**Capture player audio if needed** is a separate opt-in. It uses Core Audio to analyze the selected app when direct levels are unavailable. A browser can include all tabs, even background calls. Some apps hide sensitive content while audio capture is active. DynamicIsland keeps samples in memory for analysis and saves no audio or screen images.

The default playback sources use documented interfaces. The optional [Now Playing integration](docs/guide.md#experimental-now-playing-from-any-app) uses the private MediaRemote framework. It is off by default.

## Network access

- **Artwork.** If a player or browser provides a remote cover image URL, DynamicIsland requests that image from the host in the URL. The host receives the request, including the image URL path and the connecting IP address.
- **Yandex Music.** In Safari, direct analysis can request up to 8 MB of the current track from the audio host over HTTPS. These requests omit credentials and the referrer. The host receives the track URL and connecting IP address.
- **Updates.** The app checks GitHub Releases for new versions every 12 hours when automatic checks are enabled. You can turn off **Check for updates automatically** in **Settings → About** or check manually. Installing an update downloads its archive from GitHub.
- **Codex.** The optional relay sends the event type and a hashed session or turn identifier via local macOS notifications. It does not forward prompts, commands or responses. Notifications are unauthenticated and informational. Approvals happen in Codex.

## Updating in place

Releases use a self-signed certificate and have no Apple notarization. When you confirm an update, the app checks the downloaded archive against the SHA-256 digest published by GitHub. It verifies the bundle identifier, executable, version and code signature. Security.framework reads the signing identity of both copies. An unreadable identity stops the update. A certificate-signed installation requires the same leaf certificate on the replacement. Only an explicitly identified legacy ad-hoc installation can migrate without a previous certificate.

The installer reserves the destination, compares the staged executable and Info.plist with the verified download, and checks the staged signature. It checks the process using the installed executable before and after the startup interval. Another preview can stay open. The installer retains the previous copy if launch is uncertain. See [update recovery](docs/guide.md#updates).

## Reporting a vulnerability

Use **Security → Report a vulnerability** on this repository to report a problem privately. Keep details out of public issues. Expect a reply within a few days.

## Supported versions

Only the latest release receives fixes.
