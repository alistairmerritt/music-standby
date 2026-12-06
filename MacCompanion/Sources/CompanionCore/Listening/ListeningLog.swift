import os

/// What listening decides, in macOS's own log, for diagnosing everyday use
/// (6 December 2026): `log stream --predicate 'category == "listening"'`.
/// Only steps, counts and HTTP statuses: never a song, the account's name or
/// the token. Nothing is written while listening is off, because nothing
/// here runs then. macOS keeps these lines for hours to days, then drops them.
let listeningLog = Logger(subsystem: "com.alistairmerritt.MusicStandBy.Mac", category: "listening")
