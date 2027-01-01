# IPTV for iPhone

The iPhone, iPhone Duo and iPad version of the IPTV app (the PC app lives in `iptv-server` on the PC). Native SwiftUI screens, and the same VLC player as Atrium: every format (MPEG-TS, MKV, HLS), every sound track, Fit/Fill, tabletop mode on the iPhone Duo.

- Log in with an Xtream account (URL, account, password) or an M3U address.
- Live TV (banner + the playlist's groups as rows), Films, Séries (Xtream), Favorites, Recent, search.
- Playing a channel: swipe up or down on the right half, or the previous / next buttons, to zap through the row. A channel that fails shows `No signal` and stays open.
- Films and episodes start again where they were left.

## Privacy

The login is kept in the iOS Keychain (this device only, never iCloud) and nowhere else: not in a log, on screen, in a cache file or in this repository. Caches hold names, ids and picture addresses only, are encrypted by iOS and excluded from backups.

With iCloud (the `Sync with iCloud` setting, on by default) favorites, recent channels and watch positions follow you between your devices. Only ids or irreversible hashes, dates, positions and programme titles are sent: never the login or an address. Tests use generated data only.

## Build and install

Every push to `main` builds on a Mac runner with Xcode 27.1 (the build stops if the SDK is older than iOS 27.1, needed for the iPhone Duo), runs the unit tests, and publishes an unsigned `IPTV.ipa` in the release **ios-latest**. Open it with AltStore on the iPhone: it signs it with your Apple ID (free ID: reinstall or refresh every 7 days).
