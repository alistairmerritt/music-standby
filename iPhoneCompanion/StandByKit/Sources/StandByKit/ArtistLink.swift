import Foundation

/// The song menu's View Artist in Apple Music (6 December 2026; first named
/// Go to Artist). A catalogue song's `artistURL` is the artist's page for a
/// song by one artist. For a song by two or more it's a `viewCollaboration`
/// link, which Apple Music on the iPhone (iOS 27.2) receives and then shows
/// nothing for, so the menu offers View Artist only for an artist's page.
public enum ArtistLink {
    /// The link when it opens an artist's page (`…/artist/<name>/<id>`), else nil.
    public static func page(_ url: URL?) -> URL? {
        guard let url, url.pathComponents.contains("artist") else { return nil }
        return url
    }
}
