# Security policy

DynamicIsland runs locally. Music, Spotify and browser controls use Automation. In version 1.5.0, macOS lists the reactive visualizer under Screen Recording. The app requests an audio stream for the visualizer and discards the samples after analysis.

The default playback sources use documented interfaces. The optional [Now Playing integration](docs/guide.md#experimental-now-playing-from-any-app) uses the private MediaRemote framework. It is off by default.

## Network access

- **Artwork.** If a player or browser provides a remote cover image URL, DynamicIsland requests that image from the host in the URL. The host receives the request, including the image URL path and the connecting IP address.
- **Updates.** The app checks GitHub Releases for new versions every 12 hours when automatic checks are enabled. You can turn off **Check for updates automatically** in the menu or check manually. Installing an update downloads its archive from GitHub.
- **Codex.** The optional relay sends the event type and a hashed session or turn identifier via local macOS notifications. It does not forward prompts, commands or responses. Notifications are unauthenticated and informational. Approvals happen in Codex.

## Updating in place

Releases use a self-signed certificate and have no Apple notarization. When you confirm an update, the app checks the downloaded archive against the SHA-256 digest published by GitHub. It verifies the bundle identifier, version and code signature, and checks that the signing certificate matches the installed copy when that copy has a certificate. The updater keeps the previous copy until the new one starts successfully.

## Reporting a vulnerability

Use **Security → Report a vulnerability** on this repository to report a problem privately. Keep details out of public issues. Expect a reply within a few days.

## Supported versions

Only the latest release receives fixes.
