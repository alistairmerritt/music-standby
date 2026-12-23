# Relay API — version 1

The contract between the relay, the Mac companion and the iPhone app (app and Now Playing
extension). It builds on the shared protocol in `Shared/StandByProtocol`
([PROTOCOL.md](../../Shared/StandByProtocol/PROTOCOL.md)): every body and frame below is a
Swift type there, with a JSON example in `Shared/StandByProtocol/Examples/` that the tests
decode and re-encode. It turns `docs/archive/RELAY-DESIGN-8-NOV-2026.md` into
something to build against; section 12 lists where it differs.

**Status:** proposed in its own pull request. The relay that implements it is on
`feature/relay`. Changes after review must be additive, or bump the version.

---

## 1. Basics

| | |
| --- | --- |
| Base URL | `https://<relay host>` in production; `http://127.0.0.1:8787` for local development |
| Paths | All start `/v1/`. A breaking change gets `/v2/` |
| Bodies | JSON, encoded with `StandByWire` rules: ISO-8601 dates with milliseconds, optional fields omitted |
| Every response | `X-Protocol-Version: 1` |
| Errors | Non-2xx bodies are `ErrorResponse`: `{"error":{"code":"…","message":"…"}}` (§10) |
| Credentials | `Authorization: Bearer <token>` (§2) |

---

## 2. Credentials

Three kinds, all opaque bearer strings. Clients never parse them.

| Credential | Who holds it | Lets it | Lifetime |
| --- | --- | --- | --- |
| `macToken` | The Mac | Open the Mac socket, upload artwork, make pairing codes, unpair | Until unpaired |
| `phoneToken` | The phone app and its extension | Send commands, read the session, fetch artwork, register push tokens, unpair | Until unpaired or replaced by a new phone |
| `claimSecret` | A phone mid-pairing | Poll its own claim, once | 5 minutes |

- Shape: `msb1.<kind>.<id>.<secret>`, `secret` being 32 random bytes in base64url. The relay
  routes on `<id>` and stores only SHA-256 of the whole token; it compares hashes in constant
  time. Tokens never appear in logs.
- **Mac:** store `macToken` in the login Keychain.
- **Phone:** store `phoneToken` in a shared Keychain access group with
  `kSecAttrAccessibleAfterFirstUnlock`, so the extension can read it while the phone is locked
  on its stand (relay design §5).
- **Revocation:** `DELETE /v1/pairing` from either side destroys both tokens at once. Pairing a
  new phone revokes the previous phone's token.
- A revoked or unknown token gets `401 unauthorized`. Treat it as "pair again"; don't retry.

---

## 3. Endpoints

| Method and path | Credential | Body → success | Notes |
| --- | --- | --- | --- |
| `POST /v1/pairings` | none | `PairingCreateRequest` → `201 PairingCreateResponse` | Mac, once. Rate limited |
| `POST /v1/pairing/code` | mac | — → `201 PairingCodeResponse` | New code each time; earlier code dies |
| `POST /v1/pairing/claim` | none | `PairingClaimRequest` → `202 PairingClaimResponse` | Phone. Rate limited |
| `GET /v1/pairing/claim/{claimID}` | claim | — → `200 PairingClaimStatus` | Poll every 2 s |
| `DELETE /v1/pairing` | mac or phone | — → `204` | Unpairs both sides, ends the session |
| `GET /v1/mac/socket` | mac | WebSocket upgrade → `101` | §5 |
| `PUT /v1/artwork/{artworkID}` | mac | image bytes → `201 ArtworkDescriptor` | §8 |
| `GET /v1/artwork/{pairingID}/{artworkID}?sig=…` | signature or phone | — → `200` image | §8 |
| `GET /v1/session` | phone | — → `200 SessionState` | §6 |
| `GET /v1/session/socket` | phone | WebSocket upgrade → `101` | The same, kept up to date (§6) |
| `POST /v1/commands` | phone | `CommandRequest` → `200 CommandResponse` | §7. Header `Idempotency-Key` |
| `PUT /v1/tokens/start` | phone | `PushToStartTokenRegistration` → `204` | §9 |
| `PUT /v1/tokens/session` | phone | `SessionPushTokenRegistration` → `204` | §9 |
| `DELETE /v1/tokens/session/{sessionID}` | phone | — → `204` | §9 |
| `PUT /v1/tokens/alert` | phone | `{ "token": "<hex>" }` → `204` | §9, reminders on |
| `DELETE /v1/tokens/alert` | phone | — → `204` | §9, reminders off |
| `POST /v1/session/end` | phone | `SessionEndRequest` → `204` | Ends the session now |
| `PUT /v1/tokens/device` | phone | `DeviceTokenRegistration` → `204` | §14. The app's APNs device token |
| `POST /v1/hand-back/status` | phone | `HandBackStatusReport` → `204` | §14 |
| `PUT /v1/tokens/activity-start` | phone | `{ "token": "<hex>" }` → `204` | §15 (experiment), the card on |
| `DELETE /v1/tokens/activity-start` | phone | — → `204` | §15, the card off |
| `PUT /v1/tokens/activity` | phone | `{ "activityID": "…", "token": "<hex>" }` → `204`, or `409 activity_mismatch` | §15 |
| `DELETE /v1/tokens/activity/{activityID}` | phone | — → `204` | §15 |
| `POST /v1/activity/start` | phone | `{ "fresh": bool?, "local": bool? }` → `204`; with `local`, `200 { attributes, content }`; or `409 nothing_playing`, `409 no_activity_token`, `502 activity_refused` | §15, the card now |

---

## 4. Pairing

```
Mac                         Relay                            Phone
 │ POST /v1/pairings ───────▶ (first run only)
 │ ◀── 201 pairingID, macToken
 │ GET /v1/mac/socket (WebSocket, stays open)
 │ POST /v1/pairing/code ───▶
 │ ◀── 201 "472915", expires in 5 min       shows code ──────▶ user types it
 │                          ◀── POST /v1/pairing/claim {code, phone}
 │                          ── 202 claimID, claimSecret, mac ──▶ "Waiting for Studio Mac…"
 │ ◀── pair-request {claimID, phone}         ◀── GET /v1/pairing/claim/{id}  (pending)
 │  user clicks Allow
 │ pair-decision {claimID, approved:true} ─▶
 │ ◀── paired {phone}                        ◀── GET /v1/pairing/claim/{id}
 │                          ── 200 approved, phoneToken ─────▶ stores it; claim is gone
```

- **Codes:** six digits from a CSPRNG, one live code per Mac, five-minute expiry, consumed by
  the first claim. The relay keeps only a hash.
- **Nothing is granted by the code alone.** The claim waits for the person at the Mac. A denial
  answers `{"status":"denied"}` once; an unanswered claim expires with the code.
- **The phone token is handed over once.** After the approved poll, the claim answers `410`.
- **Rate limits:** Per client address: 5 wrong codes in five minutes, 10 claims a minute, 30 pairing
  creations an hour. An IPv6 /64 counts as one address. One address's wrong codes never affect
  another's, or cancel a code (23 December 2026; before, five from anyone cleared every code). Over the limit: `429 rate_limited` with `retryAfter`.
- A Mac that isn't connected when the claim arrives gets the `pair-request` when it next
  connects, if the claim hasn't expired.

---

## 5. Mac WebSocket

```
GET /v1/mac/socket
Authorization: Bearer <macToken>
Upgrade: websocket
```

Frames are `MacFrame` / `RelayFrame` (PROTOCOL.md §6), one JSON object per text message.

| Step | Frames |
| --- | --- |
| Open | Mac → `hello`; relay → `welcome`, then `paired {phone}` if paired, then any pending `pair-request`s |
| Run | Mac → `state` on every visible change; relay → `command`; Mac → `ack`; relay → `artwork-request`; Mac uploads (§8), then → `artwork` |
| Pairing | relay → `pair-request`; Mac → `pair-decision`; relay → `paired` |
| Close | Mac → `goodbye` on a deliberate quit; relay → `revoked` before closing on unpair |

- **The Mac sends `state` right after `welcome`, and again after every reconnect.** A re-send
  keeps its revision. The relay applies a state only if its revision is not lower than the last
  one (PROTOCOL.md §4).
- **No position ticks.** The Mac sends on visible change only: a track, play/pause, seek, or
  session change.
- **One Mac socket per pairing.** A new one replaces the old, which is closed with code `4409`.
- **Close codes:** `1000` normal; `4401` bad credentials; `4409` replaced; `4410` revoked.
  Don't reconnect after `4401` or `4410`.
- **Heartbeat:** the Mac sends a WebSocket ping every 30 s, and treats a missing pong within
  10 s as a drop.
- **Reconnect:** exponential backoff from 1 s to 30 s with ±20 % jitter, reset after a
  connection that lasted a minute. Say `hello` again, then send the current state.

---

## 6. Sessions

The relay owns the Now Playing **session**, and its id is what the phone sees as
`MacPlaybackAttributes.id`. It is a fresh lowercase UUID each time, never reused. It is not
the Mac's `listeningSessionID`.

**One session lasts as long as the pairing.** iOS 27.2 shows a session only once the app has
asked for it while open; a session started by a `start` push exists, takes updates, and stays
hidden (seen on an iPhone, 11 November 2026). So the Mac stopping, quitting or going away
updates the session, showing the last track paused, instead of ending it.

| Event | Relay action |
| --- | --- |
| State `playing`, no session | Start a session: new `sessionID`, `start` push to the push-to-start token |
| Visible change during a session | `update` push to the session token |
| `listeningSessionID` changes | Keep the session |
| State `stopped`, `not_running` or `automation_denied` | Keep the session: `update` push, not playing, with the last track |
| `paused` for any time | Keep the session. `PAUSED_TIMEOUT_MS` above 0 ends it after that long |
| Mac sends `goodbye` | Keep the session: if playing, `update` push as paused at its extrapolated position. `reason: "sleep"` makes `macAway` `asleep`; any other reason, `quit` |
| Mac socket drops without `goodbye` | Wait 60 s for a reconnect, then as `goodbye`. The Mac's next state is pushed even at the same revision |
| `POST /v1/session/end` from the phone | End the session, and start no new one for the same `listeningSessionID`. The next listening session, after a stop or quit, starts as usual |
| `DELETE /v1/pairing` | End the session, revoke both tokens |
| APNs answers `410` or `BadDeviceToken` | Forget that token; if it was the session's, end the session |

`GET /v1/session` returns `SessionState`:
- `sessionID`: the current session, or absent.
- `macConnected`.
- `macAway`: only while the Mac isn't connected, why: `asleep` (it said goodbye with the reason
  `sleep` as it went to sleep, from Mac 0.3.11), `quit` (any other goodbye, such as the app
  quitting) or `lost` (the socket dropped without a goodbye). Cleared when the Mac connects.
  Absent from older relays.
- `playback`: the Mac's last state, as sent.
- `attributes`: exactly what a push for this session carries.
- `macAppVersion` (16 December 2026): the Mac app's version from its last `hello`
  (`device.appVersion`), kept while the Mac is away; dotted numbers and letters only, at
  most 32 characters, else ignored. The phone compares it with the version its build wants
  and asks for a Mac update in Settings › Mac. Absent from older relays.
- `macUpdateAvailable` (16 December 2026): a newer Mac app the Mac's own updater found
  (`update-status` frame), same rules, removed when the Mac says there's none. The phone shows it
  as an available update, quieter than a required one. Absent when there's none.

The app calls it whenever it comes to the foreground and ends any local session the relay no
longer has (relay design §7).

**Watching (23 December 2026).** While the app is open it keeps one WebSocket,
`GET /v1/session/socket`, with the phone's credential. Each text message is a whole
`SessionState`: the first on connecting, then one whenever what `GET /v1/session` would answer
changes. The relay reads nothing from the phone, and hibernates between changes. Close codes are
§5's: `4410` when the phone is unpaired or replaced, `4409` for the oldest of more than four.
The app reads `GET /v1/session` first, renews the socket every 5 minutes, and pings every 15 s. If
the socket can't be opened, or keeps breaking, it reads every 5 s, as every version before this
did. Those versions are unaffected.

---

## 7. Commands

```
POST /v1/commands
Authorization: Bearer <phoneToken>
Idempotency-Key: 5C1F7A9E-2B4D-4C61-8E3F-0A9B8C7D6E5F

{"command":{"id":"5C1F…","kind":"next","issuedAt":"…"},"sessionID":"9d0f3c2a-…"}
```

| Answer | When |
| --- | --- |
| `200 {"ack":…}` | The Mac answered. `ack.accepted` may still be false, with `ack.error` saying why (PROTOCOL.md §5) |
| `400 invalid_request` | Malformed, or `Idempotency-Key` ≠ `command.id` |
| `409 session_mismatch` | `sessionID` isn't the current session. The Lock Screen is showing an old session; end it |
| `409 no_session` | There is no session |
| `504 mac_unreachable` | No Mac socket, or no ack within 1.2 s |
| `401 unauthorized` | Bad or revoked `phoneToken` |

- **Value commands (11 November 2026).** `seek` carries `position` (seconds), `setVolume` carries
  `level` (0 to 1) and `selectOutput` carries `outputID` (an `AudioOutput.id` from
  `playback.outputs`). The relay passes them through untouched; the Mac checks them and
  answers `invalid_request` when one is missing. `playback.volume` and `playback.outputs` in
  `GET /v1/session`, and `attributes.volume` in pushes, carry the results. All optional, so an
  older Mac or relay leaves them out.
- **Playlists (17 November 2026).** `playStation` may carry `playlist`, a `PlaylistPlace`
  (`name`, `count`, `index` from 0, and optionally `cloudID` and `shuffled`): the library
  playlist the phone plays the song from. A Mac connected to Music plays that playlist from
  the song instead of the station, and shuffles the rest when `shuffled`; without the
  playlist it plays the station, as an older Mac does. The Mac's `playback.playlist` in
  `GET /v1/session` names the playlist its song plays from when Up Next is the rest of it in
  order, so Continue on iPhone plays the playlist rather than 25 of its songs. Both pass
  through the relay untouched, and `playlist` is never pushed.
- **Albums (17 November 2026).** Without a `playlist`, `playStation` may carry `album`, an
  `AlbumPlace` (`title`, `count`, `index` from 0 by disc then track, and optionally `artist` and
  `shuffled`): the library album the phone plays the song from. A Mac connected to Music that
  has the song plays the album on from it in album order (Music's remote protocol `cue`), with
  Music's shuffle off, since shuffling there draws from the whole library; otherwise the
  station. Passed through untouched.
- **Every source (17 November 2026, Mac 0.3.3).** All optional and passed through untouched;
  none is ever pushed.
  - `playStation` may also carry:
    - `station` (`id` `ra.…`, `name`): the phone's Apple Music station, which the Mac plays
      instead of the song's. It starts on a song Apple chooses.
    - `shuffledLibrary`: the phone shuffles its whole library (a guess). The Mac plays the
      song, then shuffles its library.
    - `repeatMode` (`off`, `one`, `all`): Music's repeat once the song plays.
    - `positionIsPaused` (19 November 2026): the phone was paused at `position`, so the Mac
      seeks to exactly `position` instead of adding the time since `issuedAt`. An older Mac
      ignores it.
    - `addedToLibrary` on `playlist` or `album`: the phone has just added that Apple Music
      playlist or album to the library (the iPhone setting Automatically Add to Library,
      off by default). The Mac acks at once, then looks for it every 2 s for up to 25 s after
      `issuedAt`, then plays the station.
  - `playback` may also carry:
    - `album` (an `AlbumPlace`, maybe `shuffled`);
    - `playlist.shuffled`;
    - `shuffledLibrary`;
    - `fromAppleMusic`: Up Next comes from outside the library, so the phone looks in Apple
      Music's recently played, with `shuffled` for Music's shuffle and `appleMusicSince` for
      when that began. Recently played took 25–40 s to list a station the Mac had started, so
      the phone takes no station from it for the first minute.
    - `repeatMode`.
  - The Mac reads these again every 15 s while a song plays, and sends a state when shuffle,
    repeat or the source changed.
- **The queue's commands (7 December 2026, Mac 0.5.0).** `playQueueItem` (`queueIndex`, `title`,
  optionally `catalogID`), `setShuffle` (`shuffle`), `setRepeat` (`repeatMode`) and
  `clearUpNext`, for the app's Queue sheet. The relay passes them through untouched, as any
  kind: no relay change. A Mac that takes them sends `playback.queueControls: true`, and then
  `playback.shuffled` for every source, `playback.autoplayFrom` (where Autoplay's songs begin in
  `upNext`) and `playback.canShuffle` and `playback.canRepeat` (false when Music won't change
  them for what's playing, as in Autoplay). `playQueueItem` may answer `queue_changed` when the
  song has left Up Next, `setShuffle` and `setRepeat` `unavailable` when Music won't change
  them, and `clearUpNext` `unavailable` during a station, which clearing would end. Shuffle and repeat changes reach the phone as a new revision with a
  push; Up Next alone at the same revision, read on the app's next poll. The Queue sheet shows
  each result at once, as Apple Music does, and the Mac's state then stands.
- **`sessionID` names the session the command came from.** One that names a session must name
  the current one (`409 no_session` or `session_mismatch` otherwise), so a stale Lock Screen
  can't act on a newer session; the extension always sends it. Since 16 November 2026 it may be
  left out: the app and its Shortcuts actions, which read `GET /v1/session` just before, send
  none when there is no session, and the command goes to the Mac anyway. Before, Continue from
  iPhone and Continue on Mac failed once the session had ended, as it does overnight while the
  phone has the music.
- **Idempotent.** The relay remembers the last 50 command ids per pairing. A repeat gets the
  first answer and is never forwarded twice, and the Mac also ignores repeats. A retried "next"
  skips one track, not two.
- **Use a 1.5 s client timeout** in the extension, so it never outlasts the relay's 1.2 s.
  Throw on anything but `200` with `accepted: true`.
- The Mac acknowledges as soon as Music takes the command, typically within 50 ms. The new
  state follows separately and reaches the Lock Screen as a push. Don't change the UI
  optimistically.

---

## 8. Artwork

- **Ids** are `ArtworkID`s: SHA-256 of Music's original bytes (PROTOCOL.md §2).
- **Upload, Mac:** `PUT /v1/artwork/{artworkID}` with `Content-Type: image/jpeg` or
  `image/png` and at most 1 MB, which is the relay's cap and below the protocol's 5 MB
  maximum. Answers `201` with the stored `ArtworkDescriptor`, `413 payload_too_large`, or
  `400` if the bytes aren't that image type. The relay asks for unknown ids with
  `artwork-request`; uploading an id it already has is harmless.
- **Retrieval:** `track.artworkURL` in `attributes` is a capability URL,
  `/v1/artwork/{pairingID}/{artworkID}?sig=<base64url HMAC>`, which the extension can fetch
  without a header. The same path also accepts `Authorization: Bearer <phoneToken>` with no
  `sig`. Responses are `Cache-Control: private, max-age=31536000, immutable`. The `sig`
  changes when the pairing does, so old URLs die with it.
- **Artwork not uploaded yet:** the phone learns an id from the same state that makes the
  relay ask the Mac for it, so it can ask first. If the relay sent `artwork-request` for the
  id in the last 10 s and the Mac is connected, the GET waits up to 3 s for the upload,
  answering as soon as it lands, or `404` as soon as the Mac answers `artwork_unavailable`.
  Otherwise an unknown id is `404 not_found` at once. The Mac uploads a new song's artwork
  before sending the state that names it, so this wait is the fallback.
- **Follow-up update:** iOS suspends the extension about a second after each update. After an
  `update` push naming artwork it hasn't pushed for this session before, the relay sends the
  same attributes again after `ARTWORK_FOLLOW_UP_MS` (700 ms), unless a newer revision, another
  session or a new token arrived meanwhile. The extension should start fetching on `update`,
  not wait for the system to ask, and include the artwork id in the content's id.
- **Tracks without artwork:** `attributes.track.artworkID` is `""` and there is no
  `artworkURL`. The iOS type declares `artworkID` non-optional, and a push the system can't
  decode is silently lost.
- **Extension hardening** (audit D4): only fetch `artworkURL`s on the relay's host, with a
  5 s timeout, a 1 MB cap, and an `image/` content type.

---

## 9. Push tokens and APNs

- **Tokens:** `PUT /v1/tokens/start` for the push-to-start token, and `PUT /v1/tokens/session`
  for each session's update token (from inside the extension, keyed by `attributes.id`).
  Tokens are hex, as Apple's examples encode them. Last write wins. A token for a session that
  isn't current is refused with `409 session_mismatch`.
- **Reminders (opt-in).** `PUT /v1/tokens/alert` stores the app's ordinary APNs device token,
  and `DELETE` removes it. While it's stored, the relay sends an alert push when the Mac starts
  playing after at least `REMIND_AFTER_MS` (default 8 minutes; 30 before 17 November 2026) not
  playing, or when it starts a new session. iOS shows a session only once the app has asked while
  open, so a dismissed player stays hidden until the app is opened. And once the Mac has been
  paused about 7–8 minutes, iOS gives StandBy and the Lock Screen to the phone's own Apple Music,
  which only opening the app undoes, so the default matches that. Nothing tells the relay
  whether the player is showing, so the reminder goes out blind. Headers: `apns-push-type: alert`, `apns-topic:
  com.alistairmerritt.MusicStandBy`, `apns-collapse-id: mac-playing` (each replaces the last),
  `apns-expiration: <now + 10 min>`. Body, with no sound:
  `{"aps": {"alert": {"title": "Music playing on <Mac name>", "body": "Tap to show on your Lock Screen."}, "thread-id": "mac-playing", "interruption-level": "time-sensitive", "relevance-score": 1}}`.
  Time Sensitive (since 12 November 2026) so a Focus or a scheduled Summary doesn't hold it
  back, which in StandBy it otherwise did; the app carries the matching entitlement, and the
  person can still turn it off per app or per Focus. A dead token is forgotten.
- **Pushes**, as specified in Apple's *Publishing remote media sessions*:

  | | |
  | --- | --- |
  | Host | `api.sandbox.push.apple.com` (development) or `api.push.apple.com` (production): `APNS_ENVIRONMENT` first; a `400 BadDeviceToken` is tried once in the other, and the one that delivers is kept for the pairing |
  | Headers | `apns-push-type: nowplaying`, `apns-topic: com.alistairmerritt.MusicStandBy.push-type.nowplaying`, `apns-priority: 10`, `apns-expiration: <now + 30 s>` |
  | Auth | ES256 JWT, `kid` = key id, `iss` = team id, refreshed every 20–60 minutes |
  | `start` | To the push-to-start token. `{"aps":{"event":"start","timestamp":<epoch s>,"attributes":<NowPlayingAttributes>}}` |
  | `update` | To the session token, same shape, same `id` |
  | `end` | To the session token. `attributes` is `{"id":"…"}` only |

  Example: `Examples/apns-update-payload.json`. `aps.timestamp` is integer seconds;
  dates inside `attributes` are ISO-8601 strings, as in Apple's examples.
- **The APNs key lives only in the relay's secrets.** Neither app ever sees it.
- **Live APNs since 11 November 2026.** Cloudflare `fetch()` speaks HTTP/2 to APNs (relay
  design §8), so the relay sends pushes itself. Without the APNs secrets (`npm run dev`, the
  tests) it records what it would send instead.
- **The phone decodes `attributes` itself.** iOS 27.2's decoder couldn't read the ISO-8601
  `timestamp` with milliseconds, so the iOS client reads it, and `artworkURL`, as strings. Keep
  them strings.

---

## 10. Errors

`ErrorResponse` bodies use `ErrorCode` (an open set; unknown codes must be tolerated):

| Status | Codes |
| --- | --- |
| 400 | `invalid_request`, `unsupported_protocol_version` |
| 401 | `unauthorized` |
| 404 | `not_found`, `pairing_code_invalid` (unknown, expired or used: indistinguishable on purpose) |
| 409 | `session_mismatch`, `no_session` |
| 410 | `claim_expired` (a claim that expired or was already collected) |
| 413 | `payload_too_large` |
| 429 | `rate_limited`, with `retryAfter` seconds |
| 504 | `mac_unreachable` |

---

## 11. Timing

Every value is a judgement call, and the relay can change them without a version bump.

| | |
| --- | --- |
| Pairing code and claim expiry | 5 minutes |
| Command ack deadline (relay) / client timeout (extension) | 1.2 s / 1.5 s |
| Mac disconnect grace before the phone is told it paused | 60 s |
| Paused before ending the session | Never (`PAUSED_TIMEOUT_MS`, default 0) |
| Update sent again after new artwork | 700 ms (`ARTWORK_FOLLOW_UP_MS`) |
| Mac ping / pong deadline | 30 s / 10 s |
| Mac reconnect backoff | 1 s → 30 s, ±20 % jitter |

---

## 12. Changes from the relay design proposal

| Proposal | Here | Why |
| --- | --- | --- |
| `pair/begin` gives a code and a provisional token | `POST /v1/pairings` once, then `POST /v1/pairing/code` per pairing | The Mac keeps one identity across phones and re-pairs |
| A correct code grants a phone token | The Mac must approve with `pair-decision` | A guessed or overheard code alone grants nothing |
| `POST /v1/commands` body `{command}` | Adds `sessionID` (optional since 16 November 2026) | Stops a stale Lock Screen acting on a newer session |
| Artwork `GET /v1/artwork/{sha256}` with a bearer token | Capability URL, or the bearer | The system-facing extension fetches `artworkURL` without headers |
| Mac acks after re-reading Music (about 0.6 s) | Mac acks when Music takes the command | Leaves the extension's budget for the network |
| `{"error":"mac_unreachable"}` | `{"error":{"code":"mac_unreachable"}}` | Room for a message and `retryAfter` |

---

## 13. What the iOS app needs to do

1. Adopt `StandByProtocol` from `main` (PROTOCOL.md §8).
2. A `CommandSender` that does `POST /v1/commands` with the session's `id` and a 1.5 s
   timeout, called from `MacRemoteSession.handle(_:)`. Throw unless the answer is `200` with
   `accepted: true`, and drop the optimistic `MockLibrary` update (audit B1, B2).
3. A real `PushTokenRegistrar` (`PUT /v1/tokens/start`, `PUT /v1/tokens/session`) plus
   `invalidate(sessionID:)` (`DELETE /v1/tokens/session/{id}`).
4. Pairing: `POST /v1/pairing/claim`, then poll `GET /v1/pairing/claim/{id}` while showing
   "Waiting for <Mac name> to allow this iPhone". Store `phoneToken` in the shared Keychain
   group, which needs the `keychain-access-groups` entitlement on both targets.
5. `GET /v1/session` when foregrounded, ending any local session the relay doesn't have.
6. Accept `artworkID: ""` as "no artwork", and only fetch `artworkURL` from the relay's host.

---

## 14. Continue from iPhone (hand-back)

Added 12 November 2026. The Mac can't see what Apple Music on the phone is playing, and can't
pause it, so the phone does the work: the relay wakes the phone's app, which runs its own
Continue on Mac (skip the Mac to the phone's song in the Mac's queue, seek to the phone's
position, play, then pause the phone). Types in `StandByProtocol/HandBack.swift`.

```
Mac   → relay  hand-back-request {requestID, library?, remember?}
relay → phone  background push                     relay → Mac  hand-back-status asked
        …no phone status within 5 s…
relay → phone  Time Sensitive notification          relay → Mac  hand-back-status notified
phone → relay  POST /v1/hand-back/status working    relay → Mac  hand-back-status working
phone → relay  POST /v1/hand-back/status done       relay → Mac  hand-back-status done
```

- **The device token.** `PUT /v1/tokens/device` with the app's own APNs token, sent whenever the
  app has one, whatever its reminder setting: a background push needs no notification
  permission. Without one, the relay answers a request with `unreachable` at once.
- **The background push.** `apns-push-type: background`, `apns-priority: 5` (Apple allows no
  higher for it), `apns-topic` the app's bundle id, `apns-expiration` now + 2 minutes. Payload
  `{"aps":{"content-available":1},"handBack":HandBackRequest}`
  ([example](../../Shared/StandByProtocol/Examples/apns-hand-back-background.json)). iOS
  delivers it when it sees fit: usually within seconds, later or never in Low Power Mode, after
  the person swipes the app away, or after several in an hour. The app ignores one that wakes
  it after `expiresAt`.
- **The notification.** If no phone status has arrived 5 s after the background push, the relay
  sends an alert to the same token: "Continue on <Mac>?", Time Sensitive, `thread-id`,
  `category` and `apns-collapse-id` `hand-back`, with the same `handBack` key
  ([example](../../Shared/StandByProtocol/Examples/apns-hand-back-alert.json)). A tap hands
  back however late it comes: the tap is the request. So does the category's Continue on Mac
  button, without opening the app. Apple Watch shows that button, which matters in StandBy: a
  phone there is locked, so with a watch worn and unlocked, iOS sends the notification to the
  watch, not the phone. It needs the app's notification permission.
- **Statuses.** `POST /v1/hand-back/status` with `HandBackStatusReport`; the relay forwards each
  to the Mac as `hand-back-status`, and any phone status stops the notification. The phone sends
  `working` as it starts, then one of `done`, `nothing_playing`, `not_in_queue`, `failed`,
  `needs_library_choice`, `library_add_failed` (see below). The
  relay's own are `asked`, `notified` and `unreachable`. A request is forgotten 2 minutes
  after it was made; a status for any other request id is accepted and dropped.
- **Only one at a time.** A new request replaces the one before.
- **A playlist or album that isn't in the library (28 November 2026).** The Mac can only play a
  playlist or album from the library, and it can't see what the phone plays, so the phone
  decides. `hand-back-request` may carry `library`, which the relay checks (a short snake_case
  word, else dropped) and copies with `remember` (a boolean, kept only beside `library`) into
  both pushes' `HandBackRequest`:
  - `ask` (the menu: the Mac can show a dialog). If the phone plays an Apple Music playlist or
    album that isn't in the library and its setting is Ask Every Time, it changes nothing,
    plays on, and answers `needs_library_choice`. The Mac asks the person and sends a **new**
    request with `add` or `station`, so the phone starts from where it is by then.
  - `add` / `station`: the person's answer, for this hand-over. With `remember: true` the
    phone saves it as its setting (Settings › When a playlist or album isn't in your library).
    If adding fails, the phone answers `library_add_failed` (nothing moved) and the Mac offers
    Try Again, Play Song Station Instead or Cancel.
  - absent (the Mac's Shortcuts action, or a Mac or relay from before this): nobody can be
    asked, so Ask Every Time plays the song's station and adds nothing.

  With `needs_library_choice` and `library_add_failed` the phone's status may carry `item`
  (`{"kind":"playlist"|"album","name":…}`, name up to 256 characters), which the relay checks
  (else drops) and forwards in `hand-back-status`, so the Mac's dialog names what the phone
  plays without another round trip.

  `cancelled` is the Mac's own status after Cancel in its dialog; nothing is sent for it.

  **Nobody to ask (by design).** Shortcuts actions on either device, widgets and Control
  Centre controls, and a Mac or relay older than this, can't show a dialog. With Ask Every
  Time they play the song's station and add nothing; a saved Add to Library still adds, and if
  adding fails there they play the station, as before. No notification is sent to explain it:
  the iPhone action's answer says why, both actions' descriptions and the Settings footer say
  so, and the Diagnostics Log has a line ("nobody to ask about adding…").
  `needs_library_choice`, `library_add_failed` and `cancelled` are final for their request.

## 15. The Live Activity card (experiment, 23 November 2026)

Branch `experiment/live-activity`. The reasoning is in the project's `Records/LIVE-ACTIVITIES-FEASIBILITY.md`.

**Why.** iOS shows a push-started Live Activity at once, without the app. A push-started or push-updated Now Playing session stays hidden until the open app asks for it (§9), and iOS gives the Lock Screen to Apple Music about 8 minutes into a pause. So when music starts after a break, the relay starts a small card with the Mac's song, play/pause and next.

**When.** Where the reminder was sent (§9): the first state of a new session, and a playing state after `REMIND_AFTER_MS` (8 minutes) paused. If the phone has registered a push-to-start token, the relay ends any card it started before, then starts a new one, because a card the person swiped away can't be told apart from one that's showing. Without that token, or if the start isn't accepted, the reminder goes out as before.

**Pushes.** These use `apns-push-type: liveactivity` and `apns-topic: <bundle id>.push-type.liveactivity`, with `apns-expiration` set 2 minutes ahead.

| Event | To | Priority | Body (`aps`) |
|---|---|---|---|
| `start` | push-to-start token | 10 | `content-state`, `attributes-type: "MacPlaybackActivityAttributes"`, `attributes: { activityID, macName }`, `alert` (required by Apple; no sound), `input-push-channel: <channel ID>` (or `input-push-token: 1` without a channel), `stale-date` (now + 30 min) |
| `update` | the card's channel, or its token | 10 for a new song or play/pause, 5 for artwork alone | `content-state`, `stale-date` |
| `end` | the card's channel, or its token | 10 | `content-state`, `dismissal-date: now` |

`content-state` is `{ title, artist, album, artworkID, isPlaying, elapsed, capturedAt, duration, canGoNext }`. `capturedAt` is in Unix seconds. Times are plain numbers because ActivityKit decodes a `Date` as seconds since 2001.

**The card's channel (10 December 2026).** A card the relay starts by push gets a broadcast channel of its own (iOS 18), so no token from the app is needed. The relay makes the channel first, with the channel management API (`POST /1/apps/<bundle id>/channels` on `api-manage-broadcast.push.apple.com:2196`, or `api-manage-broadcast.sandbox.push.apple.com:2195`), with `message-storage-policy: 1` (the channel keeps its latest message, so a card that subscribes a moment after an update still gets it). The start names it with `input-push-channel`, and goes only to that channel's environment. If APNs calls the push-to-start token bad there, the relay deletes the channel, makes one in the other environment, sends the start again, and keeps that environment for the pairing. Updates and the end go to `POST /4/broadcasts/apps/<bundle id>` on `api-broadcast.push.apple.com` (the sandbox host for development; `api.push.apple.com` if the broadcast host answers `404`), with `apns-channel-id`, `apns-push-type: liveactivity`, the priority and `apns-expiration` 2 minutes ahead, and no topic. A change that arrives while the channel is being made or the start push is out is sent once the card has started, and whatever the card is sent in its first 2.5 s goes again then (`ACTIVITY_SETTLE_MS`): it listens on the channel only once iOS has started it. The cards' APNs environment is learned and kept apart from the one for Now Playing and the app's other pushes: on a TestFlight build on 10 December 2026 the phone's Live Activity tokens worked only in the sandbox and its Now Playing tokens only in production. A card waits up to 5 s for a state that names the song (`ACTIVITY_SONG_WAIT_MS`), because the Mac can say it's playing a moment before it says what, and a card started then said "Nothing playing". The relay deletes the channel when it forgets the card: when it ends or replaces it, or when the phone says the card has ended. Without a channel (APNs refuses one, as it does until the app's identifier has the Broadcast Capability, or can't be reached), the card starts with `input-push-token: 1` and waits for the phone's token, as below.

Why: a pushed card's token comes only when iOS wakes the app for it. On 10 December 2026 it didn't, twice, with the app suspended in memory, and those cards never changed again.

**The card's token (a card without a channel, or one the app starts).** iOS starts the card, then wakes the app, which sends the card's update token with the relay's `activityID`. If anything changed between the start push and the token arriving, the relay sends an update straight away. Seeks and volume changes aren't sent. After the phone downloads a new song's artwork (§8), the relay sends a priority-5 update so the card can draw it. A cover the phone already has isn't downloaded, so an update that brings only the cover is sent again at priority 5 after 1.5 s unless a download came first (10 December 2026: one such cover, sent once, never showed). The phone deletes the token when the card ends: when opening the app brings the player back, when the person swipes the card away, or when iOS ends it. A dead token is dropped.

**The card on request (24 November 2026).** With Player Display set to Live Activity, the app asks for the card when it opens, or when that mode is chosen, and none is showing: `POST /v1/activity/start`. The relay starts it as above, without the reminder. With `fresh: true` (switching to Live Activity), the relay first ends the session, which ends the Now Playing player, then push-starts a new one **with a new ID**. (The same ID, push-started again, came back on screen beside the card: iOS remembered it as the player it showed.) Switching back, the app waits until it has the new ID before it asks for Now Playing; otherwise it would start a player under the old ID that nothing updates. A pushed session stays hidden (§9), so only the card shows, but the new session's pushes still wake the Now Playing extension, which caches the artwork the card draws. **`local: true` (the app is open).** The relay pushes no card. It ends any card it had, records a new one, and answers `200 { "attributes": { activityID, macName }, "content": <content-state> }`; the app starts the card itself with those, then sends its token (`PUT /v1/tokens/activity`), and the relay updates it as usual. An app-started card costs none of iOS's hourly ActivityKit push budget: on 24 November 2026, after about 17 pushed starts in an hour, iOS stopped showing new ones although APNs accepted every push. No push-to-start token is needed. A relay without `local` ignores it and pushes the card, answering `204`.

It refuses with `409 nothing_playing` when there's no session (nothing played lately), and `409 no_activity_token` before the phone has sent its push-to-start token.
