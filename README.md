# Second Chair

A companion for Apple Music on a Mac and an iPhone. Music playing on the Mac appears in the
iPhone's own Now Playing: on the Lock Screen, in StandBy, in Control Centre and on Apple
Watch. Its controls work the Mac while the sound stays on the Mac. The music can also move
between the two, from the same point in the song.

Formerly **Music StandBy**: bundle identifiers, the relay's hostname and this repository keep
the old name.

## What it does

- **Now Playing on the iPhone** for Music on the Mac: song, artwork, progress, play, pause,
  skip, seek, and Music's own volume (never the Mac's system volume).
- **Continue on iPhone:** the Mac's song carries on in Apple Music on the phone from the same
  point, and the Mac pauses. What it plays from comes too, shuffled or not:
  - a library playlist or album;
  - the whole library shuffled;
  - an Apple Music playlist, album or station (from recently played).
  Otherwise the Mac's Up Next comes, then a station made from the song. Run again with nothing
  new on the Mac (say from a CarPlay automation), it carries on with the phone's own music
  instead.
- **Continue on Mac:** the phone's song carries on in Music on the Mac, with its library
  playlist, album or shuffled library. An Apple Music playlist or album comes only if the
  phone may add it to the library (a setting, off by default). The phone's station goes as
  that station, starting on another song. Anything else goes as the song's station.
- **Both ways:** repeat comes along. The exact shuffle order and songs added with Play Next
  don't: Apple gives apps no way to read the phone's queue or to set the Mac's. See
  `docs/ios/STATUS.md`.
- **Continue from iPhone:** the same from the Mac's side, as a menu button or a Shortcuts
  action. The phone is woken in the background, or shown a notification with a Continue on
  Mac button, which Apple Watch shows too.
- **Shortcuts actions** on the iPhone for the Mac's main controls (play, pause, next,
  previous, jump to a time, volume), both directions of Continue Listening, the Lock Screen
  player, adding the Mac's song to the library, and Get Now Playing on Mac, which gives later
  steps the song, its state and whether that's current or last known. Not every control in the
  app has one: shuffle, repeat and the queue don't.
- A reminder notification when the Mac starts playing again after a break, to bring the
  player back; Launch at Login on the Mac.

## How it works

```
Music.app ──Apple Events, remote protocol──▶ Mac companion ──WebSocket──▶ Relay ──APNs──▶ iPhone
          ◀──────────── commands ──────────── (menu bar)   ◀── commands ── (Cloudflare) ◀── HTTPS ──
```

- The **Mac companion** reads Music with raw Apple Events, plus Music's own remote-control
  protocol for Up Next and Apple Music IDs, and runs the phone's commands.
- The **relay** is a Cloudflare Worker with one Durable Object per pairing. It holds the
  latest state and artwork, passes commands to the Mac, and updates the phone's Now Playing
  through Apple's push service.
- The **iPhone app** publishes a remote media session, which iOS shows as Now Playing, and
  its extension sends the controls to the relay. Continue on iPhone uses Apple Music on the
  phone.

## In this repository

| Path | What | Read first |
| --- | --- | --- |
| [`MacCompanion/`](MacCompanion/) | The menu-bar app, its engine and `msbctl`, a command-line driver | [README](MacCompanion/README.md), [STATUS](MacCompanion/STATUS.md) |
| [`iPhoneCompanion/`](iPhoneCompanion/) | The iPhone app, its Now Playing extension and `StandByKit` | [README](iPhoneCompanion/README.md), [STATUS](docs/ios/STATUS.md) |
| [`Relay/`](Relay/) | The Cloudflare Worker | [README](Relay/README.md) |
| [`Shared/StandByProtocol/`](Shared/StandByProtocol/) | The wire protocol all three share, with an example of every message | [README](Shared/StandByProtocol/README.md), [PROTOCOL](Shared/StandByProtocol/PROTOCOL.md) |
| [`docs/`](docs/) | The relay API, iOS device notes, the App Store listing, and an [archive](docs/archive/) of early plans | [API-v1](docs/relay/API-v1.md), [App Store listing](docs/app-store/LISTING.md) |

## Status

A test release, used daily by its developer and not yet on the App Store.

- **iPhone:** iOS 27. Distributed through TestFlight.
- **Mac:** macOS 14 or later on Apple silicon. Tested on macOS 27 on real hardware, and on
  macOS 14, 15 and 26 in virtual machines (December 2026), where sleep, Bluetooth and Apple
  Account features can't be checked. Notarised builds are published as GitHub releases (betas
  as pre-releases), and from 0.6.0 the app updates itself. The newest features are in the
  source first.
- **Relay:** deployed on Cloudflare's `workers.dev`.

The status files record what has been verified on real devices and how, and what hasn't.

## Building

Each part builds on its own: see its README. Two values stay outside the repository, in
`~/.config/second-chair/`, and are passed in at build time:

- `relay-host`: the relay's hostname, built into both apps.
- `team-id`: the Apple Developer team that signs them.

Running your own copy needs an Apple Developer Program membership (push notifications,
the MusicKit app service and an APNs key) and a Cloudflare account for the relay.

## Privacy

There are no accounts. The relay keeps, per pairing: the Mac's latest playback state (song,
artist, album, Apple Music IDs, Up Next), recent artwork, push tokens and hashed credentials.
It never receives audio. Song details never go in push payloads, and logs never contain
tokens or pairing codes. The Mac looks up missing Apple Music IDs and artwork with Apple's
public iTunes Search API, sending only the album and lead artist. See
[Relay/README.md](Relay/README.md#security).

## Licence

Not yet chosen.
