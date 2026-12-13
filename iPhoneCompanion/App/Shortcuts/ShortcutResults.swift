import AppIntents

// What the actions that move music or change the library give back (14
// December 2026), so a shortcut can tell what happened rather than only show
// it. Each case is something the action can actually tell apart; failures
// stay errors, with their reason (`ShortcutError`).
//
// Raw values are kept in saved shortcuts: append only, never rename.

/// Continue on iPhone and Continue on Mac's result.
enum ContinueResultValue: String, AppEnum {
    /// Live: the Mac's song plays here from its point, and the Mac paused.
    case continued = "continued"
    /// It plays here, but the Mac didn't confirm it paused.
    case continuedMacStillPlaying = "continuedMacStillPlaying"
    /// Nothing new on the Mac: this iPhone carried on with what it had.
    case resumedOnIPhone = "resumedOnIPhone"
    case alreadyPlaying = "alreadyPlaying"
    /// The Mac was asleep, closed or offline: its last-known song plays here
    /// from where the Mac last was. Not a live handover.
    case resumedLastKnown = "resumedLastKnown"
    /// Continue on Mac: the song plays on the Mac from the same point.
    case continuedOnMac = "continuedOnMac"
    /// Continue on Mac: the song wasn't in the Mac's queue, so its station plays there.
    case continuedAsStation = "continuedAsStation"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Continue Result"
    static let caseDisplayRepresentations: [ContinueResultValue: DisplayRepresentation] = [
        .continued: "Continued",
        .continuedMacStillPlaying: "Continued, Mac Still Playing",
        .resumedOnIPhone: "Resumed on iPhone",
        .alreadyPlaying: "Already Playing",
        .resumedLastKnown: "Played Last-Known Song",
        .continuedOnMac: "Continued on Mac",
        .continuedAsStation: "Continued as Station",
    ]
}

/// Add Mac's Song to Library's result.
enum LibraryResultValue: String, AppEnum {
    case added = "added"
    case alreadyInLibrary = "alreadyInLibrary"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Library Result"
    static let caseDisplayRepresentations: [LibraryResultValue: DisplayRepresentation] = [
        .added: "Added",
        .alreadyInLibrary: "Already in Library",
    ]
}
