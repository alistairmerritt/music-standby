import Foundation

/// Home's composition for the space its window has (14 December 2026,
/// Display Mode and adaptive layouts). Decided by size alone, never by the
/// kind of device, so an iPad window, an open iPhone Duo and an iPhone on
/// its side each get what fits.
public enum ListeningLayout: Equatable, Sendable {
    /// The established Home: one column, scrolling when it must. iPhone
    /// upright, a closed iPhone Duo, a narrow iPad window, and any short
    /// wide space at the largest text sizes.
    case portrait
    /// Artwork beside the song and its controls, for a wide, short space:
    /// an iPhone on its side.
    case landscape
    /// More room in both directions: an iPad, an open iPhone Duo, a large
    /// window. The artwork beside everything else when the space is wide,
    /// above it when it's upright (`stacked`).
    case expanded(stacked: Bool)

    /// Narrower than this upright, Home keeps its single column.
    public static let expandedMinWidth: Double = 600
    /// Wide spaces shorter or narrower than these take the landscape layout.
    public static let expandedMinHeight: Double = 560
    public static let expandedMinWideWidth: Double = 760
    /// A wide space this short can't hold the landscape layout at the
    /// accessibility text sizes: Home's column scrolls instead.
    public static let accessibleLandscapeMinHeight: Double = 600

    /// The layout for a space of this size, inside its safe areas.
    public static func decide(width: Double, height: Double, accessibilityText: Bool) -> ListeningLayout {
        guard width > 0, height > 0 else { return .portrait }
        if width <= height {
            return width >= expandedMinWidth && !accessibilityText ? .expanded(stacked: true) : .portrait
        }
        if accessibilityText && height < accessibleLandscapeMinHeight { return .portrait }
        if height < expandedMinHeight || width < expandedMinWideWidth { return .landscape }
        return .expanded(stacked: false)
    }

    /// Display Mode has room here: every layout but the single column.
    public var offersDisplayMode: Bool { self != .portrait }
}

/// Keep Screen Awake (14 December 2026): whether Second Chair holds the
/// screen on while it's open. Off unless chosen, so the screen locks as
/// usual.
public enum KeepScreenAwake: String, CaseIterable, Sendable {
    case off
    case whileCharging
    case always

    public static let key = "keepScreenAwake"
    public static let standard: KeepScreenAwake = .off

    public var title: String {
        switch self {
        case .off: "Off"
        case .whileCharging: "While Charging"
        case .always: "Always"
        }
    }

    /// Whether the screen is held on now. Only while Second Chair is in
    /// front and active, and shows a song: with nothing to show, or once
    /// it's left, the screen sleeps and locks as usual. While Charging
    /// needs power: plugged in, charging or full. Unknown counts as not.
    public func holdsScreen(isActive: Bool, showsSong: Bool, isOnPower: Bool) -> Bool {
        guard isActive, showsSong else { return false }
        switch self {
        case .off: return false
        case .whileCharging: return isOnPower
        case .always: return true
        }
    }

    /// Whether the battery's state is needed: only for While Charging, so
    /// nothing is watched otherwise.
    public var watchesPower: Bool { self == .whileCharging }
}

/// Display Mode's dimming (14 December 2026): after a while untouched the
/// interface dims, drawn darker rather than the screen's brightness
/// changed, and the next touch brings it back.
public enum DisplayDimming {
    /// How long untouched before it dims.
    public static let after: TimeInterval = 120
    /// How much of the light stays.
    public static let level: Double = 0.45

    public static func isDimmed(lastTouch: Date, now: Date, enabled: Bool, after: TimeInterval = after) -> Bool {
        enabled && now.timeIntervalSince(lastTouch) >= after
    }
}
