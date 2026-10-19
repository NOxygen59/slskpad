> [!WARNING]
> **Projet personnel « vibecodé ».** Tout le code de ce dépôt (ou, pour un fork, toutes les modifications) a été écrit par **Claude** (Anthropic, via Claude Code), à la demande spécifique de [@NOxygen59](https://github.com/NOxygen59), pour **son appareil précis** :
>
> **iPad Pro 12,9" 5ᵉ génération (puce M1) — 512 Go de stockage, 8 Go de RAM — iOS 16.6.1, jailbreak Dopamine (rootless) + TrollStore.**
>
> Rien n'est testé ni prévu pour un autre appareil. Pas de support, pas de feuille de route : c'est un dépôt d'archive personnel, publié pour pouvoir reprendre le travail plus tard (modifications, mises à jour).

**Licence :** MIT (voir [LICENSE](LICENSE)). Projet original : aucun code d'un autre client Soulseek n'est repris.

**Builds :** voir les [Releases](https://github.com/NOxygen59/slskpad/releases) (`.tipa` pour TrollStore).

---

# Slskpad

A Soulseek client for iPad (iOS 16+), in SwiftUI, with its own implementation of the protocol.
Written from the protocol documentation kept by the Nicotine+ project
(https://nicotine-plus.org/doc/SLSKPROTOCOL.html); no code of other clients is reused. It logs in
as major version 177, the one the documentation sets aside for experimental clients.

## What it does

- Search (whole network, or one user's shares), results grouped by folder with quality, free
  slot and queue; filters (lossless, free slot, minimum bitrate) and sorting.
- Downloads with resume of partial files, a queue on the uploader's side, retry; files land in
  Files › On My iPad › Slskpad › Téléchargements/<folder>. Quick Look plays them.
- Shares: the Partages folder, offered to others (browse, search, uploads with a slot limit).
- Private messages, browsing a user's shares, user status.
- Direct and indirect (through the server) peer connections, so no port forwarding is needed.
- The distributed search network (as a leaf: we take searches, relay none).
- Privacy: a SOCKS5 proxy for every connection (names resolved by the proxy), no incoming
  connections, friends and blocked users, shares and profile for friends only or no one (the
  server is then told we share nothing), messages from friends only; on the iPad, Face ID lock,
  a cover in the app switcher, history encrypted while locked, passwords in this device's
  Keychain only, exclusion from backups, erase everything.
- Player (AVAudioEngine): queue with play next / reorder, shuffle, repeat one/all, gapless
  between tracks of the same format, 10-band EQ with presets and preamp, speed 0.5–2× (pitch
  kept), sleep timer, lock screen / Control Center / AirPlay, playback in the background, resumes
  where it stopped.
- Library: every playable file of the app's folders (downloads, shares, imports), tags read by
  our own FLAC parser or AVFoundation, else guessed from folder and file names; covers embedded
  or next to the files. Titles, albums, artists, artist groups, playlists (reorder, rename,
  duplicate), smart lists (favourites, recently added, most/recently/never played, lossless),
  favourites and ratings.
- Magic Keyboard: ⌘1…⌘7 sections, ⌘F search field, ⌘N new search, ⌘⇧T retry failed downloads,
  ⌘↩ send a message; ⌘P play/pause, ⌘←/⌘→ previous/next, ⌥⌘←/→ ±10 s, ⌘⇧S shuffle,
  ⌥⌘R repeat, ⌘L favourite.

## Layout

- `Sources/SoulseekKit`: the protocol (wire format, messages, connections, SOCKS5, the client actor).
- `Sources/LibraryKit`: the music library (tags, scanning, covers, playlists, groups, the queue).
- `App/`: the SwiftUI app.
- `Sources/MockSoulseekServer`, `Sources/slskpad-testserver`: a stand-in server on localhost.
- `Tests/`: wire format against the documentation's examples; two real clients searching,
  browsing and downloading (directly, only through the server, through a SOCKS5 proxy,
  resuming) over localhost TCP; blocking and friends-only shares; FLAC tags, names, scanning and
  covers; the play queue.

## Build

```sh
swift test                         # protocol tests on the Mac
packaging/package.sh               # dist/Slskpad-1.0.0-ios16.tipa (TrollStore)
packaging/package.sh --simulator   # dist/simulator/Slskpad.app
```

Trying the app in the Simulator without the real network:

```sh
swift run slskpad-testserver 22420   # server + "alice" sharing albums of real audio (tones)
SIMCTL_CHILD_SLSKPAD_TEST_SERVER=127.0.0.1:22420 SIMCTL_CHILD_SLSKPAD_TEST_SEARCH="daft punk" \
  xcrun simctl launch booted com.slskpad.app
```

## Limits

- iPadOS suspends apps shortly after they leave the screen: transfers continue for the extra
  time iOS grants (or as long as music plays), then resume when the app comes back.
- Soulseek itself is unencrypted: the proxy hides the address, not what is exchanged.
- No crossfade; no Ogg Vorbis or Opus (iPadOS doesn't decode them).
- No chat rooms or wishlist yet. Our shared files carry no audio attributes
  (bitrate, duration) yet.
