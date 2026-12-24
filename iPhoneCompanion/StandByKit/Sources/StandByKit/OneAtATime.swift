import Foundation

/// Runs pieces of work one after another, in the order they were asked for.
///
/// Coming to the front and the Mac's first state arriving both start the
/// player when there is none. Each asked iOS, found none and started one: two
/// under one id, of which only one heard of later changes (seen on an iPhone,
/// 23 December 2026).
@MainActor
public final class OneAtATime {
    private var last: Task<Void, Never>?

    public init() {}

    public func run(_ work: @escaping @MainActor () async -> Void) async {
        let before = last
        let mine = Task {
            await before?.value
            await work()
        }
        last = mine
        await mine.value
    }
}
