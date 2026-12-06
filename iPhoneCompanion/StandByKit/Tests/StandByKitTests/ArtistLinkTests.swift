import Foundation
import Testing
@testable import StandByKit

/// View Artist in Apple Music only for a link that opens an artist's page
/// (6 December 2026).
@Suite struct ArtistLinkTests {
    @Test func anArtistsPageIsKept() {
        let url = URL(string: "https://music.apple.com/au/artist/lit-windows/100000001")!
        #expect(ArtistLink.page(url) == url)
        let noStorefront = URL(string: "https://music.apple.com/artist/lit-windows/100000001")!
        #expect(ArtistLink.page(noStorefront) == noStorefront)
    }

    @Test func aCollaborationLinkIsDropped() {
        // Apple Music's link for a song by two artists: the iPhone's Music app shows nothing for it.
        let url = URL(string: "https://music.apple.com/WebObjects/MZStore.woa/wa/viewCollaboration?cc=au&ids=100000001-100000002")!
        #expect(ArtistLink.page(url) == nil)
    }

    @Test func noLinkIsNoLink() {
        #expect(ArtistLink.page(nil) == nil)
    }
}
