# iOS status

Last updated 23 November 2026, on `main`. The newest work is at the top; older sections keep the branch names of the time, all merged into `main` since 15 November.

**Renamed to Second Chair on 11 November 2026.** Only the names people see changed (Home Screen, screens, notifications); bundle identifiers, App IDs, the push topic and the Keychain group keep `MusicStandBy`. Entries below that predate the rename use the old name.

**A real iPhone shows the Mac's Music and controls it through the deployed relay.** Since 10 November the app and extension have run against the real Mac companion and the relay on `workers.dev`, with real APNs pushes since 11 November (sections below). The first device runs, on 8 and 9 November, used the built-in mock transport: a remote media session appeared in landscape StandBy, and the extension sent HTTPS requests and read a shared Keychain item when its controls were tapped ("Observed on a physical iPhone").

## Merged on 23 November 2026: first run V2, the redesign, widgets, hand-over motion

Merged into `main` together, in this order: PR #27 (first run V2), #50 (Home redesign and Settings), #53 (Mac menu redesign, now Mac 0.3.10), #56 (widgets and controls), then `experiment/home-motion`. They had shipped from their branches: the last TestFlight before the merge was 202611232036, and Mac 0.3.10 (pre-release `mac-v0.3.10`).

**iPhone, Home:**
- Redesigned around the song: the Mac's card, a compact remote, the blurred artwork behind it (#50).
- After Continue on iPhone: **Playing on iPhone**, with **Open Apple Music** as the main button and Continue on Mac below it.
- The Continue buttons are drawn by the app and morph through a hand-over (words, symbol, colour and place) on one spring with the panel. Continue on Mac stays in place and greys out (grey words) while the Mac plays.
- "Your Mac will pause." and "Your iPhone will pause." show only while that side is playing.
- Show on Lock Screen is on Home only while the player is off. Opening the app already brings the player back; Restore Now Playing and Stop Showing are in Settings.

**iPhone, the hand-over moment** (started in the app only):
- Light gathers at the top edge, around the Dynamic Island, while the music moves, with taps that build (Core Haptics, haptics only).
- When it lands, a band of light runs down through the screen and the background ripples (`HandoffRipple.metal`; it needs Xcode's Metal Toolchain), with one firm tap. It's the same both ways.
- It lands when the music moves: `Handover`'s `arrived`, not when the hand-over has finished.
- After landing, Home assumes where the music went for up to 5 s, so the buttons change once.
- Reduce Motion turns the light and ripple off.

**iPhone, other:**
- The Continue Listening widget and two controls (#56).
- Show in Now Playing gives back **Showing**.
- **Lock Screen Record** in Settings › Diagnostics. It keeps the reminder, each Show in Now Playing run, each hand-over and where it came from, and what each foreground did, across launches.
- A reminder that wakes the app no longer undoes Stop Showing.

**Investigated, 23 November:** Apple Music pausing on the iPhone every 30 s or so. The cause was a Chrome tab on the Mac starting audio, which pulled the AirPods Max to the Mac; Second Chair was ruled out by test (`Records/INVESTIGATION-playback-pauses-23-nov.md`, outside the repo).

**Not merged:** PR #58, the relay keep-alive experiment. It's deployed but untested.

## Every source carries over (17 November 2026, Mac 0.3.3)

Continue Listening carries what the music plays from, not just the song.

**Continue on iPhone**, besides a library playlist in order:
- a shuffled library playlist (shuffled here once the song plays);
- a library album, in order or shuffled;
- the whole library shuffled;
- an Apple Music playlist, album or station outside the library:
  - found in Apple Music's recently played, which is account-wide;
  - a playlist or album only when it has the song;
  - a station only when the Mac lists one song ahead and has played from Apple Music for a minute;
  - for a station, the song plays here, then the Mac's station;
- repeat.

**Continue on Mac**, besides a library playlist:
- a library album, in order (Music can't shuffle within one);
- an Apple Music playlist or album, added to the library first, only with the setting **Automatically Add to Library**, under Continue Listening (off by default, so adding never changes the library unasked). The Mac waits up to 25 s for it to arrive.
- the phone's station, which starts on another song on the Mac;
- the whole library shuffled (a guess: the phone shuffles a library song from no playlist or album it can find);
- repeat.

A song that Continue on iPhone queued from the Mac's Up Next is never taken for a playlist, album or station: recently played once named an old station for one.

**Seen on this iPhone and Mac on 17 November 2026,** muted throughout:
- album, Mac to iPhone, from song 3 of 10;
- library shuffle, Mac to iPhone;
- repeat;
- shuffled playlist, Mac to iPhone, then the round trip back;
- station, Mac to iPhone: the song, then the Mac's own station, once recently played listed it after 25–40 s;
- library shuffle, iPhone to Mac;
- station, iPhone to Mac.

**Apple facts learned:**
- **Music, read over DACP:**
  - a cue'd album plays from Music's "Music" list (`aePS` 6), not the library's container 62;
  - `cue` resets repeat to off;
  - shuffle and repeat read back late after a set.
- **iPhone, MediaPlayer and MusicKit:**
  - MediaPlayer's `repeatMode` is right where MusicKit's `state.repeatMode` isn't;
  - a station and a library song look alike to both MediaPlayer and MusicKit, apart from shuffle;
  - `prepareToPlay` takes 0.2–2.2 s, while the library lookups take about 30 ms.

**Not tried on a device:** Continue on Mac adding a new Apple Music playlist to the library. It would change the library. The add itself took 5.4 s on 17 November, and the Mac saw the playlist 4.3 s later.

## Continue on iPhone for songs the Mac can't find (16 November 2026)

Continue Listening said Ready but there was no Continue on iPhone for Daniel Caesar's
"Japanese Denim" from a station. The Mac gets catalogue IDs for songs outside the library
from Apple's public search, which doesn't have that song: by title it returns only covers, and
it can't find Music's album for it ("Get You - Single") either. Now when the Mac sends no
catalogue ID, Continue on iPhone (the app's button, the Shortcuts action, a CarPlay
automation) looks the song up in the phone's Apple Music catalogue (MusicKit
`MusicCatalogSearchRequest`) and takes the artist's own song of about the same length
(`CatalogCandidate.best`: same title and lead artist, within 5 s). The button is offered for
any song, saying the phone will look it up; a song not in the catalogue at all (an upload)
still ends with "This song couldn't be found in Apple Music." Unit tests pass. **Not yet tried
on the phone.**

## Artwork that never loaded on the Lock Screen (16 November 2026)

About one song in ten, the Lock Screen and StandBy player's artwork spun forever. iOS was
killing the Now Playing extension at its memory limit (`per-process-limit`, about 6 MB) just
as it handed over the artwork, so the request died with it. Measured on the iPhone with the
extension's footprint in its log (now with the peak):

- The prefetch and the system's own requests (1200, 903, 171, 88 pixels) fetched the same
  artwork at once. They now share one fetch (`InFlightArtwork`), and the cache is checked
  without reading the file.
- Decoding the artwork in the extension (a 480-pixel `CGImage`) cost about 2.7 MB at once and
  got it killed on every request: reverted. Handing the system the JPEG's bytes doesn't spike.
- The artwork's size made no difference: 600, 400 and 300 pixels from the Mac (its new
  `artworkPixelSize` default) peaked at 4.99–5.11 MB in StandBy. The big requests (1200, 903)
  only come while the Lock Screen or StandBy shows the player, so test with the phone there.
- Skips from StandBy were the cause: each sends the command, reads the state back and fetches
  the artwork, each on a fresh connection, and what they freed stayed counted (5.72 MB after
  two skips, peak 5.91). Now malloc's free pages go back after each command and artwork step,
  and requests in a burst share one session (`BurstSessions`, 1 s window, since iOS kills a
  suspended extension's sockets). Ten skips in StandBy, seven covers downloaded: no kills,
  peak 5.77 MB, settling at 4.6–4.9 MB.

Development builds take `-stopShowing` and `-showNowPlaying` (`StationProbe`), so a test build
goes on from the Mac with the phone unlocked: `xcrun devicectl device process launch --device
<udid> --terminate-existing com.alistairmerritt.MusicStandBy -- -stopShowing`, install, wait a
minute, then `-showNowPlaying`.

## Continue Listening status (16 November 2026)

Continue Listening had no presence on the phone when it couldn't work: its box only appeared
when there was something to continue. The Continue Listening section now always shows once
there's a status, with a **Status** row first, then the Continue buttons when they apply. (It
was first a row in the Mac section, but there "Reconnect" and "Unpair" read as if they belonged
to it; the Mac section now has only the Mac, with **Reconnect to Mac** and **Unpair Mac**.)
The status says:
Ready, Set Up on Your Mac (not connected to Music), Reconnect on Your Mac (Music forgot the
pairing), Allow Apple Music (with a button to ask, or to open Settings) or Needs Apple Music
(no subscription: MusicKit `MusicSubscription.canPlayCatalogContent`), with a footer saying
what to do (`ContinueListeningStatus.assess`, the Mac first). The Mac reports its connection in
every state (`PlaybackMessage.musicConnection`), and the model keeps it even without a session
(`AppModel.macMusicConnection`), since the app ignores states without one. Unit tests pass.

## Hand-back after a night away, and a crash on the notification (16 November 2026)

- **No session, no hand-back.** The morning after a Continue on iPhone, Continue from iPhone
  failed in half a second ("Couldn't continue here"). The relay's session had ended
  overnight while the phone had the music, and every command named a session, so the phone
  refused to send (`noSession`) and nothing reached the Mac. Commands from the app and its
  actions now name no session when the relay has none (`MacRemote`, `RelayTransport`), and
  the relay forwards a command that names no session (API-v1 §7). The Lock Screen's commands
  still name theirs. Needs the relay deployed.
- **Crash on "Continue on <Mac>?".** Tapping it crashed the app: the async
  `didReceive` finished on a background thread, and UIKit aborted when its completion came
  from there (`_updateSnapshotAndStateRestorationWithAction`, the crash report of 08:31). Both
  notification callbacks are now the completion-handler forms; `didReceive` does its work on
  the main actor and calls the completion there.

## Continue on Mac for any song (15 November 2026)

After ten songs on the phone, Continue on Mac was greyed out: "the song on your iPhone isn't in
this Mac's queue". The station after a short queue plays songs the Mac never had, and Continue
on Mac could only skip ahead in the Mac's queue. Music on the Mac can't be told to play a
catalogue song outside the library (AppleScript plays library songs only; `open location` with
a song's link only shows it), but `open location` with a **station's** link plays it. So a song
the Mac's queue doesn't have now goes as its station: the new `playStation` command
(`catalogID`), `Handover.sendAsStation`. When the station starts with the song (2 of 4 tries on
the Mac), the Mac seeks to where the phone is (`.sentBack`); otherwise it plays on from the
station's first song (`.sentAsStation`, which the app and the action say). Either way Apple
Music here pauses once the Mac plays. The song is matched by catalogue ID, or by title before
the Mac's lookup fills the ID in. `SendBackOutcome.notInMacQueue` is gone; the Continue on Mac
row is enabled for any Apple Music song. An older Mac answers `unsupported_command`
(`.macRefused`). Unit tests pass (`ContinueOnMacWithAStationTests`). **Tried from the phone on
15 November** (a station song the Mac never had): the Mac picked it up from the same spot.

## A station after a short queue (15 November 2026)

From a Mac playing an Apple Music station, Continue on iPhone brought one song and then
stopped: a station lists only its next song in Music's queue (the Mac's new `queue` log showed
"Up Next 1" while a station played). Neither AppleScript (no current playlist) nor Music's
remote protocol (`playqueue-contents`, `playstatusupdate`: no station name or ID) says which
station it is. So when fewer than 3 songs with a catalogue ID are to come
(`Handover.stationBelow`), Apple Music's station for the song (MusicKit `Song.station`, its
Create Station) is queued after them with MusicKit's
`SystemMusicPlayer.shared.queue.insert(_:position: .tail)`. A failure only adds a log line.
**Seen working on the iPhone on 15 November** with `StationProbe` (development builds only:
`xcrun devicectl device process launch … com.alistairmerritt.MusicStandBy -- -stationProbePlaying`):
while playing, the station's songs kept coming after the Mac's (nine and counting). Playing Next
shows only its next two, and skipping while paused stops there, which misleads. MediaPlayer's
`append` by store ID looped the Mac's songs instead, so it isn't used. Once, the station's first
song was the Mac's song again. The catalogue
needs the **MusicKit app service on the App ID** (Certificates, Identifiers & Profiles), which
has to be switched on by hand. The Continue on iPhone action now logs its steps to the device
log (`Shortcuts` category). Unit tests pass (`ContinueWithAStationTests`).

## Continue on iPhone a second time (15 November 2026)

A CarPlay automation that runs Continue on iPhone worked on the first drive, then started the
Mac's old song again on the next: after a handover the Mac stays paused on that song while the
phone plays on through it and the queue. Continue on iPhone (the action and the app's button)
now remembers where the Mac stopped for the phone (`HandoverMark`, App Group defaults, key
`continueOnPhoneMark`). When the Mac is still paused on that song within 10 s of that point,
it has nothing new, so Apple Music here resumes where it is (`.resumedHere`), or is left
playing (`.alreadyPlayingHere`), and nothing goes to the Mac. A Mac that is playing, has
played on, or is on another song is continued as before, and so is a phone with nothing
loaded. Continue on Mac forgets the mark. Unit tests pass (`ContinueOnPhoneAgainTests`).
**Not yet seen in the car.**

## Continue from iPhone, asked for at the Mac (12 November 2026, night)

A button (and a Shortcuts action) on the Mac brings the phone's music back. The Mac can't see
or pause the phone, so the relay wakes this app, which runs Continue on Mac
(docs/relay/API-v1.md §14; contract `contract/hand-back`, relay `feature/relay-hand-back`, Mac
`feature/macos-hand-back`).

- **The device token** now goes to the relay at every launch and on pairing
  (`PUT /v1/tokens/device`), whatever the reminder setting: a background push needs no
  notification permission. `remote-notification` is a background mode (`Signing/App-Info.plist`).
- **The background push** (`content-available`, priority 5) reaches
  `application(_:didReceiveRemoteNotification:)`; `HandBackResponder` (StandByKit) runs
  `Handover.sendBackToMac` from the relay's state, as the Shortcuts action does, reporting
  `working`, then `done` / `nothing_playing` / `not_in_queue` / `failed`
  (`POST /v1/hand-back/status`). A wake after the request's `expiresAt` (2 minutes) is ignored.
- **The notification**, "Continue on <Mac>?", comes from the relay when the background push
  gets no answer in 5 s; its tap does the same, however late. Shown even with the app open.
  It needs notification permission, which the reminder setting asks for.
- **A Continue on Mac button on that notification (13 November).** In StandBy the
  notification didn't appear on the phone: StandBy is a locked phone, so with Apple Watch worn
  and unlocked, iOS sends notifications to the watch and leaves the phone dark (Apple's
  forwarding rule; no payload can change it, and Time Sensitive is already the highest level
  open to this app). The relay now sends `category: hand-back`, and the app registers that
  category with a background Continue on Mac button (`AppDelegate.handBackCategory`). It runs
  the hand-back without opening the app or unlocking the phone; the relay credentials are
  readable after first unlock. The watch shows the button. The body no longer says "Tap".
  Built and the unit tests pass. **Not yet seen on the watch**, and it needs the relay
  deployed.
- **Once per request**: the newest 20 request ids are kept in the App Group defaults, so a late
  wake and a tap don't hand back twice.
- **Continue on iPhone's pause** now carries `reason: continue_on_phone`, so the Mac knows to
  offer the button.

213 StandByKit tests pass (5 new in `HandBackResponderTests`).

**Round trip on the iPhone 15 Pro and the Mac (21:41 and 21:47)**, relay version `c979d7d7`,
development build, Alistair clicking the Mac's button. Both times the Mac resumed the song the
phone was on, at the phone's position: the phone had moved on to the next song in the queue
(Missing Photos is 2:02; the Mac resumed After Dawn at about 0:40, where the phone was).

- **The background push didn't arrive on its own.** Sent at 21:41:14 and 21:46:55, it reached
  the phone only at 21:41:18.6 and 21:47:01, together with the notification the relay sends
  after 5 s: iOS held the priority-5 push until the priority-10 one came. Run 1: iOS then
  launched the app for the push at once and it handed back with no tap (`working` 21:41:19),
  and removed the notification. Run 2: iOS didn't launch it for the push; the tap on the
  notification did, 7 s later. Click to music: about 6 s and 17 s.
- **A Mac paused before Continue on iPhone never offered the button** (Alistair's first try):
  no pause was sent. Fixed (9e21114): the marked pause goes either way, and Music ignores it.

So in practice the notification does the work; shortening the relay's wait
(`HAND_BACK_NOTIFY_MS`, 5 s) would make it faster without a new build.

## Shortcuts, 14 December 2026 (branch `feature/shortcuts-composable`, not merged)

What changed from the 12 November set below. The full report, the device checklist and the
workflow recipes are kept outside the repo, with the overnight records of 13–14 December.

- **Get Now Playing on Mac** (new). Returns one result, `MacNowPlayingEntity` (a
  `TransientAppEntity`): Song Title, Artist, Album, Playback State, Playback Position, Duration,
  Playback Progress, Volume, Apple Music URL, Artwork, Mac Status, Last Updated, Is Current. It
  reads `GET /v1/session` once, as the other actions do. With the Mac asleep, closed or offline
  it still answers, with the last-known song, Is Current false and Playback State Unavailable;
  it throws only when the phone can't reach the relay at all. The position isn't extrapolated
  past the moment the Mac was last heard from. Artwork comes only from the App Group's cache,
  never the network. The words Siri says come from the same report
  (`StandByKit/MacNowPlayingReport.swift`).
- **Results.** Play or Pause on Mac returns the new Playback State. Continue on iPhone and
  Continue on Mac return a Continue Result that says what actually happened (for example
  Resumed Last Known when the Mac was asleep). The Mac controls now say what they did ("Paused
  your Mac."), but only once the Mac has confirmed it.
- **Errors say which device and why:** the Mac asleep, Second Chair quit on the Mac, Music not
  open, no permission for Music, nothing playing. A command the Mac didn't confirm in time says
  it may still happen in the next few seconds; it isn't reported as failed.
- **Renamed:** Show in Now Playing is now **Show on Lock Screen**, and Stop Showing is **Stop
  Showing on Lock Screen**. The type names are unchanged, so saved shortcuts keep working.
- **Ready-made App Shortcuts: 9 of 10.** Show and Stop Showing on Lock Screen left the list
  (they remain actions); Get Now Playing on Mac joined ("What's playing in Second Chair"; from the build after 202612140917, "What's playing on my Mac in Second Chair" first). The
  tenth place is kept for Add Mac's Song to Library once it has run on a device. "Toggle Second
  Chair" became "Play or pause my Mac with Second Chair".
- **Add Mac's Song to Library** (new, action only). The + on Home's steps, for the song the Mac
  is playing when the action reads it; nothing is added when the Mac isn't connected. Not yet
  run on a device.
- **Play or Pause Mac** (new Control Centre control). A button, not a toggle, running
  `MacPlayPauseIntent` in the widget extension, so it doesn't open Second Chair.
- **Mac: Continue from iPhone** no longer waits up to about 50 s. It waits at most 12 s, then
  says what's happening: continued, check your iPhone, handing over, or no answer yet. The
  hand-back itself carries on after the action has returned. A Mac that isn't connected now
  says so, instead of saying the iPhone couldn't be reached.
- **Settings › Shortcuts:** the footer no longer suggests moving the music when headphones
  connect; it links to the Shortcuts app and the guide.

The table below is from 12 November. Two rows are out of date: Show in Now Playing (now Show on
Lock Screen) has run in the background since 19 November and opens the app only when iOS
refuses it the Lock Screen; Stop Showing is now Stop Showing on Lock Screen.

## Shortcuts actions, 12 November 2026 (evening)

Every control in the app is also a Shortcuts action, in `iPhoneCompanion/App/Shortcuts/`: eleven in all. Ten of them are ready-made App Shortcuts (`SecondChairShortcuts`); Jump to Time is an action only. With no setup, these appear in the Shortcuts app under Second Chair and in Spotlight, can be put on the Action button, and answer to Siri phrases such as "Pause Second Chair" or "Next song in Second Chair". All of them can be used in your own shortcuts and automations.

**Play To was removed on 12 November (evening)**, from the Shortcuts actions and from the app (the picker under the volume slider). Music on the Mac can't switch to some speakers at all: tried with AppleScript alone, with no Second Chair code involved, the switch to the Bedroom HomePod timed out after 20 s and the MacBook stayed selected, and Music refuses the Kitchen HomePod with -15014. Alistair found Play To to the Bedroom HomePod failed every time. The protocol (`selectOutput`, `playback.outputs`), the Mac and the relay keep their support, and so does `AppModel.selectOutput`; nothing on the phone sends it now. Its free App Shortcut slot went to Stop Showing.

**Since 17 November 2026 the app's button stays in Second Chair:** Home greys out the Mac's section and says "This song is now playing on your iPhone." The Shortcuts action still opens Music unless its Open Music option is off. Seen on TestFlight 202611172127 with the iPhone playing:
- **With Second Chair open:** the Mac's paused Now Playing took the system player, because the app asked to be primary on opening.
- **StandBy:** kept the phone's Apple Music.
- **The Lock Screen:** showed both.

So since then, opening Second Chair doesn't ask to be primary while the iPhone plays and the Mac doesn't (`AppModel.phonePlaysMusic`). It still asks with the iPhone paused, which is how it takes StandBy back from Apple Music after 8 minutes.

**Continue on iPhone opens the Music app (12 November, 20:40).** The app's button opens `music://` once the song plays here, and so does the action, through `OpenURLIntent`. The action has an **Open Music** option, on by default, to turn off for an automation that shouldn't bring an app to the screen (the car). On the iPhone (development build, silent as above), Music came to the front about 2.5 s after the tile and about 3 s after the app's button, with the Mac paused each time. Seen on the way: for "Chewing Gum" (Blood Orange) the Mac's state had no catalogue ID even minutes into the song, so Continue on iPhone said there was nothing to continue. A Mac-side lookup gap, not this change.

**On TestFlight as build 202611122150** (uploaded 12 November 21:53, with Continue from iPhone and the paused-Mac fix). Before it, **build 202611122052** (version 0.1, uploaded 12 November 20:55 by `scripts/archive.sh --upload` from `feature/shortcuts`), with Continue on iPhone opening Music. The build before, 202611122021, drew an App Store Connect email: **ITMS-90626, an App Intent description "cannot contain" "mac", "iphone" or "apple"**, for all eleven descriptions. Titles ("Play on Mac", "Continue on iPhone"), Siri phrases and summaries weren't flagged. The descriptions now say "computer" and "phone", and `scripts/archive.sh` refuses an archive whose intent descriptions contain mac, iphone, ipad, apple or siri, before it exports or uploads. The export checks passed (production pushes, Time Sensitive, the Now Playing extension with its App Group).

| Action | Runs | Does |
| --- | --- | --- |
| Play or Pause on Mac | in the background | Pauses a playing Mac, plays a paused one (from the relay's state) |
| Play on Mac, Pause on Mac | in the background | `play` / `pause` |
| Next Song on Mac, Previous Song on Mac | in the background | `next` / `previous` |
| Jump to Time on Mac *(action only)* | in the background | `seek`, in seconds (90 is 1:30); refused past the end of the song |
| Set Volume on Mac | in the background | `setVolume`, 0–100: **Music's own volume**, as the app's slider |
| Continue on iPhone | in the background, opening the app if it must | The app's steps (`Handover`). If Apple Music here doesn't start within 6 s, it asks to open the app and tries again (`supportedModes` `.background` + `.foreground(.dynamic)`). Also opens the app first if Apple Music access hasn't been asked for yet |
| Continue on Mac | in the background | The app's steps |
| Show in Now Playing | opens the app | `AppModel.activateNowPlaying()`: only an app on screen can claim the Lock Screen |
| Stop Showing | in the background | `AppModel.stopNowPlaying()`, which now first picks up a session the system kept from an earlier run (`RemoteSessionControlling.adoptExisting()`), since a fresh background launch holds none |

**How the background actions reach the Mac:** `MacRemote` (StandByKit), the same route as the Now Playing extension. It loads the pairing's credential from the shared Keychain, reads `GET /v1/session` once, and sends under the session the relay names. If that session changed in between, it reads again and retries once. It uses a fresh connection per request and doesn't touch the app's transport loop or its state. Before it sends, it checks the relay's state: with the Mac disconnected or no session, nothing is sent and the action says why. Commands still need a relay session, so as on the Lock Screen nothing can be controlled before Music has played since pairing, or after the phone dismissed the session for that listening session. Errors are reworded for Shortcuts and Siri (`ShortcutError`).

**Continue Listening moved into `Handover`** (StandByKit) so the app and the actions share one copy. `AppModel` passes in its live state and transport; an action passes in `MacRemote`'s read. No behaviour change: the existing Continue tests pass unchanged.

**All twelve (Play To included) tried on the iPhone 15 Pro on 12 November (evening)**, development build. Each was run from its tile in the Shortcuts app (Library → Second Chair), driven by the XCUITest driver, with Music's own volume on the Mac at 0 and the phone's media volume at 0 so nothing was heard. Jump to Time and Stop Showing aren't tiles, so a test build swapped them in for Play and Pause.

| Action | On the phone | On the Mac |
| --- | --- | --- |
| Next Song, Previous Song | App ran in the background (state 3), never in front | Take Your Time → Saint → Take Your Time, paused throughout |
| Set Volume (asks for the value) | Typed 0 | Music's volume 100 → 0 |
| Play, Play or Pause (both ways), Pause | Background | paused → playing → paused → playing → paused |
| Play To (picker lists every speaker, "Playing now" under the current one) | "Switching to Bathroom HomePod." | Bathroom HomePod selected, Music's volume 34 (the HomePod's); back to the MacBook the same way |
| Continue on iPhone | "Continuing on your iPhone." **Background throughout**: Apple Music here started without the app opening | Paused at 1:04 |
| Continue on Mac | "Continuing on your Mac." | Playing from the phone's point, 1:53 |
| Show in Now Playing | Opened the app; its Stop Showing button appeared | — |
| Stop Showing, with the app quit first | Background launch; Diagnostics then read "Now Playing session ended: userStopped" two seconds after the tap, and Show in Now Playing was back | — |
| Jump to Time | First run took 30 as **30 minutes**: the prompt has a unit choice and ignored `defaultUnit: .seconds`. 1800 s ran the song to its end and Music moved on to the next song. Now seconds only (`unit: .seconds`), and a time at or past the end is refused | 0:30 with 30; 999 refused with "The song on your Mac is only 5:43." |

So **a background App Intent can start Apple Music with `systemMusicPlayer`**, at least from the Shortcuts app with the phone unlocked. That was the open question for continuing in the car (an automation when CarPlay connects); a locked phone in a car is still untried. Jump to Time logs the time it was given to the device log (category `Shortcuts`).

Not tried: Siri phrases, the Action button, and any action with the phone locked.

## Seek, volume and output, 11 November 2026 (evening)

Three more controls, built end to end and **tried on the iPhone on 12 November** (below).

| Control | Where | Built | Verified |
| --- | --- | --- | --- |
| Drag the progress bar to a position | Lock Screen, StandBy, Control Centre, the app | `MediaCommand.seekToPosition` → `seek` with `position` | Logic tests; Mac end by hand and by harness |
| Volume slider | Lock Screen, StandBy, Control Centre, the app | `MediaDevice.Capability.absoluteVolume` → `setVolume` with `level`; sets **Music's own volume**, not the Mac's | Same |
| Choose where the Mac plays (HomePod, Apple TV, AirPods…) | **The app only**: a "Play To" picker. **Removed 12 November**, see Shortcuts actions above | `selectOutput` with an `outputID` from `playback.outputs` | Same |

Why output switching is in the app and not on the Lock Screen: the NowPlaying framework's
`devices` is a display list with volume capabilities and nothing else. There is no callback
for the person picking a device, so a remote session can't offer a route picker there. Music's
own scripting does the switch (`current AirPlay devices`), so the app's picker works wherever
the phone is unlocked.

The slider sends one level per drag in the app. On the Lock Screen iOS may call the volume
capability many times during a drag; the extension sends one command at a time and keeps only
the newest level while one is in flight. A `seek` is sent once, when the drag ends. The level
shown is the Mac's: it comes back in the next state (`attributes.volume`), by push or by the
post-tap read, and the slider snaps back to the old level until it does.

**On the iPhone 15 Pro, 12 November morning** (the relay deployed with `volume`; Music mostly
paused, with the Mac's system output at 0). Driven by an XCUITest on the phone and watched from
the Mac:

| Control | Result |
| --- | --- |
| Control Centre, expanded tile, "Track position" scrubber | Dragged to 50 %: `seek` reached the extension, Music jumped 14 s → 124 s within a second, and the scrubber then followed the Mac's own position |
| Control Centre volume slider | Showed the Mac's 35 %. A drag sent two coalesced `setVolume`s (Music 35 → 49 → 69) and the slider settled at the Mac's level. Greyed out before the relay carried `volume` |
| App volume slider | 100 → 27 on the Mac in about 2 s |
| App progress bar | Works after two fixes, below: 200 s → 59 s → 87 s |
| App Play To picker | Mac → Study HomePod → Mac, twice. Music's volume became the HomePod's (11) and stayed there after switching back |

The app's progress bar needed two changes. Inside a `TimelineView`, or re-rendered by a timer
mid-drag, the slider reported the drag's start and every value but never its end, so nothing was
sent and the bar froze at the finger. The volume slider, which never re-rendered mid-drag,
was fine. The bar now pauses its clock during a drag **and** treats 600 ms of quiet values as the
end of the drag, which is when the seek is sent. Whether a finger, rather than XCUITest's drag,
delivers the end event is still unknown; either path now sends.

Not seen on the phone: the StandBy screen itself (the driver can't see a sleeping Lock Screen),
and the Lock Screen while playing. A switch is asynchronous on the Mac: Music answers at once
and the device shows as selected a few seconds later (Living Room HomePod about 3 s, Study
HomePod under 2 s), so the picker catches up on the next state. One device, the Kitchen
HomePod, is refused by Music itself with -15014, from AppleScript too; the picker then stays
where it was. 186 StandByKit tests pass; the relay's harness 38/38.

## Pushes, 11 November 2026

**Changes made at the Mac now reach a suspended phone by push.** The paid team (it kept the Personal Team's team ID), push on, built without the App Group, which isn't registered yet. iPhone 15 Pro, iOS 27.2, the deployed relay with `PUSH_MODE=apns`. "UI test" is an XCUITest that only reads Control Centre.

| Check | Result | Evidence |
| --- | --- | --- |
| Real tokens reach the relay | Push-to-start and session tokens registered on launch | Relay log |
| APNs accepts the relay's `update` pushes | `200` every time | Relay log |
| Before the fix: app suspended, Mac skips and pauses | Each push woke the extension, which aborted. Control Centre never changed | Log, crash reports |
| After the fix: app suspended 30 s, Mac skips, pauses, skips | Control Centre followed each change. The push reached the phone 1.4–3 s after the Mac command, and the extension handled it in under 0.1 s | Log, UI test |
| The extension's own `aps-environment` | Not needed: only the app has it | Log |

**Why pushes were lost.** `mediaremoted` decodes the push's `attributes` into `MacPlaybackAttributes` in the extension. That failed on the relay's timestamp (`2026-11-11T09:53:26.250Z`): a `JSONDecoder` with its default date strategy, or a property-list decoder, can't read an ISO-8601 string. NowPlaying then sends the `DecodingError` back over XPC, and NSXPC refuses it (its `userInfo` holds `CodingKey` values), so the extension aborts in `-[NSXPCEncoder _checkObject:]`. `MacPlaybackAttributes` and `SessionTrack` now read and write `timestamp` and `artworkURL` as strings themselves, whatever the decoder's settings. A failure is logged as `Couldn't decode attributes: <field>: <reason>` and thrown as `AttributesDecodingFailure`, which carries only a string. Not verified on a device: whether that error crosses XPC without the abort.

The app registered its push-to-start token 6–13 times within a second of each launch. Harmless; not looked into.

**A session started by push stays hidden.** When Music stopped and played again, the relay ended its session and sent a `start` push for a new one. The phone created it (`Session created`, `Registered session … with 1 device(s)`) and took its updates, but neither Control Centre nor the Lock Screen showed it: iOS shows only a session the app asked for while open (`requestToBecomeSystemPrimary`, which isn't available in the extension). So one session now lasts as long as the pairing. The relay keeps it when Music stops, quits or the Mac goes away, and the app keeps it on `stopped`, `not_running` and `automation_denied`, both showing the last track paused. Tested on the iPhone after opening the app once, then with it in the background: stop, play, quit Music, relaunch, play a new song, pause. Control Centre followed each within about 6 s. Not tried: whether a long-paused session stays on the Lock Screen, and the Mac asleep overnight.

**A dismissed player stays hidden until the app opens (11 November).** Swiping the player away doesn't end the session: the next `update` push still got `200`, and the extension still fetched the new track's artwork. It just stops being shown, and only the open app can ask for it back (`requestToBecomeSystemPrimary`, which the app already calls on foreground). So neither the relay nor the extension can tell a dismissed session from a visible one, and a "tap to show" notification would fire blind. The app's Now Playing section now says so. Apple has a report of push-started sessions not appearing, FB24876585 ([forum thread 847394](https://developer.apple.com/forums/thread/847394)).

**Reminders (opt-in, 11 November).** Home has a "Remind When Music Starts" toggle, off by default. Turning it on asks for notification permission (alerts only, no sound) and sends the app's push token to the relay (`PUT /v1/tokens/alert`). The relay then sends "Music playing on <Mac>", "Tap to show on your Lock Screen." when the Mac starts playing after 30 minutes without, or when it starts a new session. Each reminder replaces the last. Tapping it opens the app, which brings the player back. It is sent blind, since nothing shows whether the player is on screen, and it isn't shown while the app is open. Tapping it turns showing back on, even after Stop Showing (`activateNowPlaying()` now works before the Mac's state has arrived). `ReminderModel`, the relay calls and the tap have 8 tests. On the iPhone, with the relay's break set to 20 s: turning it on asked for permission and registered the token. After the player was dismissed (Control Centre: "Not Playing"), playing on the Mac delivered the notification, and tapping it brought the player back. A first try had used the in-app Stop Showing button instead of dismissing, which then stopped the tap from bringing it back; that was fixed and retested.

**Reminders are Time Sensitive (12 November).** In StandBy the reminder never appeared. It was an ordinary ("active") alert, and a Focus holds those back; StandBy usually runs under a Work or Sleep Focus (Home Assistant showed Work Focus on). The relay now sends it with `interruption-level: time-sensitive`, and the app has the Time Sensitive Notifications entitlement (added to the App ID by automatic provisioning). On the iPhone, Settings → Notifications → Second Chair now shows "Time Sensitive Notifications: on". The relay with it was deployed the same morning (version `eeae1bd9`). Not yet seen arriving in StandBy: that needs a 30-minute break in playback. Settings that still affect it: a Focus can turn off "Time Sensitive" for its apps; Show Previews "When Unlocked" hides the text in StandBy; StandBy's own "Show Notifications".

**StandBy goes to Apple Music after about 8 minutes paused (17 November).** In StandBy on the charger, with the Mac paused, iOS switched from Second Chair's player to the phone's own Apple Music (its last song, with the AirPlay icon) after about 7–8 minutes. That happened even with the Mac's companion quit, so it's an iOS timer, not our pushes. Pushes from the Mac playing again, answered 200, didn't win it back; opening the app does (`requestToBecomeSystemPrimary()` only works in the foreground). Apple Music can't be cleared from here: `stop()`, `nowPlayingItem = nil` and an empty queue all left its song loaded. So the reminder now comes after 8 minutes without playing, not 30, and its setting's footer says it covers Apple Music taking the player's place.

**Getting ready for TestFlight (12 November).** `iPhoneCompanion/scripts/archive.sh` archives and exports with the relay host built in, and checks the export is signed for production pushes with Time Sensitive (DEVICE-TESTING, "TestFlight and the App Store"). The Release configuration compiles with the host in its `Info.plist` (unsigned build). **First TestFlight build uploaded the same day**: build 202611121125 (version 0.1), archived and exported by the script, which checked the package carries `aps-environment` `production`, Time Sensitive, the relay host, and the Now Playing extension (in `Extensions/`, as an ExtensionKit extension) with the App Group. The distribution certificate is cloud-managed, so none was added to the keychain. `ITSAppUsesNonExemptEncryption` is `NO` (HTTPS only), so App Store Connect doesn't ask about export compliance. Installed from TestFlight on the iPhone 15 Pro over the Xcode build: the pairing carried over (same Keychain group), and with the phone locked and the app asleep, a skip on the Mac reached the Lock Screen by push, so the relay found the production environment by itself. On that first skip the artwork didn't come with the title; it did from the next song on (relay README, the TestFlight paragraph). The App Group was then registered for both App IDs, so builds no longer need temporary entitlements: a Debug build with the committed ones signed for the device. Production push tokens are handled by the relay, which retries a sandbox `BadDeviceToken` in production and remembers the answer per pairing; no app change was needed.

**Continue on iPhone (12 November).** When the Mac's state names the song's Apple Music catalogue ID (`track.catalogID`, from the Mac paired with Music as a remote), Home shows **Continue on iPhone** in its own Continue Listening box under Now Playing. It asks once for Apple Music access (`NSAppleMusicUsageDescription`), then `MPMusicPlayerController.systemMusicPlayer` gets the song and the Mac's Up Next (`setQueue(with:)` catalogue IDs), `prepareToPlay`, the Mac's extrapolated position, `play`. Once Music here plays that song (`nowPlayingItem.playbackStoreID`), the app sends the Mac an ordinary `pause`; until then the Mac keeps playing, so a failure costs nothing. Logic in `AppModel.continueOnPhone(with:)` behind `PhoneMusicPlaying` (4 tests); the player in `App/PhoneMusicPlayer.swift`. On the iPhone 15 Pro (development build 202611121237): the song moved instantly, the Mac paused about a second later, and once the Mac looked up songs outside its library, the queue came over too. 190 StandByKit tests pass.

**Continue on Mac (12 November).** The reverse, for the round trip (`AppModel.sendBackToMac`). The Continue Listening box shows **Continue on iPhone** whenever the Mac's song can move, and **Continue on Mac** while Apple Music here plays or holds a paused song from the Mac's queue (`AppModel.macQueuePosition(of:)`, by catalogue ID). Each is greyed out while the music is already on that side; with both paused, both work, and Continue on Mac starts from the phone's paused point. The Mac, paused since Continue on iPhone, still holds that queue, so only existing commands are needed: `next` once per song ahead, `seek` to the phone's position (+0.3 s for the trip), `play`. The phone then re-reads the session (`PlaybackTransport.refreshState()`, new) until the Mac's state shows that song playing, and only then pauses Apple Music here; after 10 s without, Apple Music here carries on. Only an explicit refusal from the Mac counts as one: a reply the relay gave up waiting for (1.2 s) is logged and the Mac's state decides, since Music can be slow while headphones switch back to the Mac and does the step anyway. The note says Music is still playing on the iPhone only when it is. It works for songs outside the Mac's library too, since it's Music's own queue. Songs started on the phone that the Mac's queue doesn't have aren't offered. 3 tests (193). On the iPhone 15 Pro (development build): it went back.

**A session without a track still shows (11 November).** To hide a long-paused player without ending the session, a test relay pushed the session with its track removed 45 s after a pause. Control Centre and the Lock Screen (checked by hand) both kept an empty player, with Previous, Play and Next but no song, rather than hiding it. When Music played again, the song came back by itself, with no need to open the app. Not adopted: an empty player is no better than the paused song, and ending the session would hide the next song until the app is opened. My XCUITest driver can't see the Lock Screen's player while the phone is locked and the screen asleep, even while playing, so Lock Screen checks are by hand.

**Apple Watch (by hand, 11 November).** The session appears in the Watch's Now Playing, and its skip buttons work. The Digital Crown does nothing: the session's `MediaDevice` declares no capabilities. NowPlaying offers `absoluteVolume` and `relativeVolume` if Mac volume control is wanted.

**Artwork on the phone (11 November).** After the Mac's artwork fixes, songs on the phone showed no artwork at all. In the phone's log, iOS suspends the extension about a second after each update and doesn't wake it again just to get an image. A fetch that started only when the system asked for the image stalled mid-way and finished on the next song. Three changes, one in each part:

- **Mac:** uploads a song's artwork before sending the state that names it, waiting at most 2 s.
- **Extension:** starts fetching the artwork as soon as an update arrives, instead of waiting for the system to ask. The song's content id now includes the artwork id (`<track id>#<16 hex>`), because iOS asks for an item's artwork when the item first appears, not when artwork is added to it later.
- **Relay:** sends the same update again 0.7 s after one with new artwork. That wakes the extension again once the image is cached.

The extension logs each request for the image ("asked for at WxH, cached: …", "handed over"). One song in the log: update at 20:59:02.287, fetch started at once, the system asked at 171×171 77 ms later, the image was cached in 508 ms and handed over, and the follow-up update came at 03.326. The artwork then showed on the phone (by hand). Checked over a handful of songs, not a long session.

## What exists

| Area | Location |
| --- | --- |
| App (intro, pairing, status, controls, diagnostics) | `iPhoneCompanion/App/` |
| Remote media session extension | `iPhoneCompanion/NowPlayingExtension/` |
| Shared logic, `AppModel`, session lifecycle | `iPhoneCompanion/StandByKit/` |
| Shortcuts actions and App Shortcuts | `iPhoneCompanion/App/Shortcuts/`; relay route `StandByKit/…/MacRemote.swift` |
| Relay client, credentials, command path | `StandByKit/Sources/StandByKit/Relay/` |
| Mock transport for development | `StandByKit/Sources/StandByKit/Mock/` |
| Wire protocol | `Shared/StandByProtocol/`, merged from `main` |
| Relay API the client uses | [docs/relay/API-v1.md](../relay/API-v1.md) (the 9 November assumptions are in [docs/archive](../archive/RELAY-CLIENT-CONTRACT.md)) |

## Observed on a physical iPhone

iPhone 15 Pro, iOS 27.2, free Personal Team, mock transport, connected by USB. "Hand" means reported by the person holding the phone. "Log" means read from the phone.

| Behaviour | Result | Evidence |
| --- | --- | --- |
| Landscape StandBy | Works | Hand |
| Song details, skip and pause on the Lock Screen | Work | Hand |
| Placeholder artwork | Shows | Hand |
| Control Centre | Works | Hand |
| Locked for 10 minutes | Session stays, progress moves | Hand |
| Force-quit the app | Session stays, Next still works | Hand |
| Lock Screen Next with the new code | Track changes, time moves | Hand, at `4b306d5` plus temporary test logging |
| Shared Keychain, free team | App wrote an item, extension read it, including at each tap | Log |
| HTTPS from a command handler | 120 to 250 ms, status 200, on each tap | Log |
| Extension memory | **Hard 6 MB limit** | Log |
| Extension network | iOS marks it "network restriction applied". HTTPS still worked. What it restricts is unknown | Log |
| PNG encoding in the extension | Never finished, and the process was replaced. Likely the memory limit; not confirmed | Log |
| Artwork sizes iOS requests | 88, 156, 171 and 807 points or pixels | Log |

**Another app playing audio**

| Situation | Result |
| --- | --- |
| Our session off, Music plays | Music appears |
| Music playing, then Show in Now Playing | Our session takes over |
| Our session showing, then Music starts | Music takes over |
| Music stops | Music's last track stays. Our session does not return by itself |

Once, on an older build, neither app appeared when audio started. That wasn't reproduced with the newer build.

**System Primary** read No once while the session was on screen. A later check reported no errors, but the value wasn't recorded. It hasn't affected StandBy or the Lock Screen. On 17 November 2026 it read false again for the app's only session, for 10 s after the app opened and asked (no error), with Second Chair on the Lock Screen. So Home no longer shows a Status ("Showing" / "Another app is showing") for the Lock Screen; Diagnostics keeps the raw value.

**Installing over a live session leaves a broken extension.** iOS relaunched the extension from the outgoing copy of the app at the moment of install. That process had its file writes denied, failed every command, and survived ending and restarting the session. Separately, a launch 5 s after an install failed, while one about 50 s later worked. Could affect real app updates. Not yet tested whether a phone restart clears it. Seen again on 11 November: an extension launched 3 s before an install finished kept the old code (its debug dylib had the old build's UUID), and crashed on the new app's attributes. Once it had crashed, the next launch ran the new code.

## Still to test on a device

- Real-sized artwork as image data. Only a 100-pixel image has run through that route with logging, and the 600 and 1200-pixel test was blocked by the stale process above.
- The Time Sensitive reminder arriving in StandBy under a Focus.
- Seek and volume from the StandBy screen and the locked Lock Screen. The XCUITest driver can't see either, so these are by hand.
- A finger, rather than XCUITest's drag, ending a drag on the app's progress bar.
- HTTPS and Keychain without USB, and over cellular.
- The Shortcuts actions from Siri, the Action button and a locked phone (all work from the Shortcuts app).

## Passes automated tests

`swift test` from `iPhoneCompanion/StandByKit`: **209 tests**, macOS, Xcode 27.2 (run again on 12 November, evening). `Shared/StandByProtocol`: 59 tests on this branch. `feature/macos` has 60: its copy also has the song-ID change from 11 November (`pid:<id>-<12 hex>`), which the phone doesn't need, since it only compares IDs for equality. The extension's artwork prefetch has no automated test.

| Area | Covers |
| --- | --- |
| Session lifecycle (audit B3) | Ends on stop, Music quit, refused Automation, unpair, deliberate disconnect, and a drop past 60 s. Pause, read errors and brief drops keep it. Push tokens go with it |
| Event loop (audit C3) | Survives cancellation and restart, and reports the true connection state afterwards |
| Failed activation (audit C4) | Retries on the next update and on foreground, with the newest state |
| Relay client | Pairing, commands, acks and failures, tokens, reconnection, revocation, revision ordering |
| Real networking | Against a loopback server: round trip, redirects refused, response size cap, timeouts |
| Extension command path (audit B1, B2) | Sends directly; no optimistic change; mock only on the Debug route; an unreadable Keychain never falls back to the mock |
| Artwork (audit C1) | PNG and JPEG, size limits, HTTPS and relay-host only, missing artwork |

Deliberately reintroducing 14 of these bugs made the tests fail. One further change, removing an early check that the size cap also covers, did not. These tests run on macOS and don't exercise `NowPlaying`.

## Compiles only

App and extension build for the iOS 27.2 device SDK, Debug and Release. `RemoteSessionController` and the views have no automated tests.

## Open

- **Not yet seen in use:** the Continue on Mac button on Apple Watch; Continue on iPhone a second time from a CarPlay automation; the station after a short queue in the car (seen on the phone with `StationProbe`).
- **Still to try by hand:** a locked phone and StandBy with pushes, and late artwork arriving by push.
- Done since this list began: the App Group is registered (TestFlight's export checks it), and TestFlight has been in use since 12 November. The MusicKit app service was turned on for the App ID on 15 November.

Pairing with a real Mac, Lock Screen controls reaching it, artwork from the relay and the relay endpoints were done on 10 November; see [docs/archive/RELAY-CLIENT-CONTRACT.md](../archive/RELAY-CLIENT-CONTRACT.md).

## Decisions

- App and extension use the Swift 5 language mode. `StandByKit` is Swift 6.
- The relay route never changes the screen optimistically. Only the Debug mock does.
- Debug builds use the mock unless a relay credential exists. Release builds never use it.
- 60 s reconnect grace, 1.5 s command timeout, 5 s foreground polling and the extension's 1 MB and 800-pixel artwork limits are judgement calls. None are measured.
- A paused session is not ended on the phone. The proposal gives the 15-minute timeout to the relay.
- The session doesn't try to reclaim the Lock Screen when local audio stops. Apple only honours that request from the foreground, so the app re-requests it each time it opens.
