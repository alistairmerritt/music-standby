import Testing
@testable import StandByKit

/// Add to Library's lookup cache (5 December 2026): bounded, least recently used out first.
@Suite struct RecentCacheTests {
    @Test func keepsNoMoreThanItsLimit() {
        var cache = RecentCache<String, Int>(limit: 3)
        for (i, key) in ["a", "b", "c", "d", "e"].enumerated() { cache.insert(i, for: key) }
        #expect(cache.count == 3)
        #expect(cache.value(for: "a") == nil)
        #expect(cache.value(for: "b") == nil)
        #expect(cache.value(for: "e") == 4)
    }

    @Test func aValueReadIsKeptOverOneNotRead() {
        var cache = RecentCache<String, Int>(limit: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        _ = cache.value(for: "a")
        cache.insert(3, for: "c")
        #expect(cache.value(for: "a") == 1)
        #expect(cache.value(for: "b") == nil)
        #expect(cache.value(for: "c") == 3)
    }

    @Test func insertingAgainReplacesWithoutGrowing() {
        var cache = RecentCache<String, Int>(limit: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "a")
        #expect(cache.count == 1)
        #expect(cache.value(for: "a") == 2)
    }

    @Test func aMissIsNil() {
        var cache = RecentCache<String, Int>(limit: 1)
        #expect(cache.value(for: "a") == nil)
        #expect(cache.count == 0)
    }
}
