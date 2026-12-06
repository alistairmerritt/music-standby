import Foundation

/// Whether the Mac's current song is in the Apple Music library, as far as
/// the phone can honestly tell, for the song menu's Add to Library
/// (5 December 2026). When it can't tell, the menu offers nothing rather
/// than a state that might be wrong.
public enum SongLibraryState: Equatable, Sendable {
    /// Not known: no Apple Music access here, a song Apple Music doesn't
    /// have, or one that may be the Mac's own file. Nothing is offered.
    case unknown
    case inLibrary
    case notInLibrary

    /// - Parameters:
    ///   - macCatalogID: the catalogue ID the Mac sent for its song, if any.
    ///     The Mac knows it for a library song, and looks it up for a song
    ///     from Apple Music outside the library.
    ///   - resolvedCatalogID: the Apple Music song the phone found for it: the
    ///     Mac's ID, or a search by title, artist and length. Without it the
    ///     menu has no Apple Music items, and no library item either.
    ///   - source: where the Mac plays from (`MacUpNext.source`), when it
    ///     can tell. Music reports an album, or the shuffled library, only
    ///     when it plays from the library's own list, so the song is in the
    ///     library. A playlist proves nothing: it may be one from Apple Music
    ///     added to the library, whose songs needn't be in it (review, 5
    ///     December 2026).
    ///   - phoneLibraryHas: whether this phone's library has a song with that
    ///     catalogue ID; nil when the library can't be read here.
    public static func assess(macCatalogID: String?, resolvedCatalogID: String?, source: MacUpNext.Source?,
                              phoneLibraryHas: (String) -> Bool?) -> SongLibraryState {
        guard let resolvedCatalogID else { return .unknown }
        switch source {
        case .album?, .library?: return .inLibrary
        case .playlist?, .appleMusic?, nil: break
        }
        guard let has = phoneLibraryHas(resolvedCatalogID) else { return .unknown }
        if has { return .inLibrary }
        // No ID from the Mac and nothing saying it's from Apple Music: it may
        // be a file of the Mac's own, in the library already, and the song
        // found here only a lookalike. Adding that would add a second copy.
        if macCatalogID == nil, source != .appleMusic { return .unknown }
        return .notInLibrary
    }
}
