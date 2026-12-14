import Foundation

/// What this device is called and drawn as (14 December 2026): "iPhone" or
/// "iPad", in "Continue on iPhone", "Playing on iPad" and the like. Set once
/// as the app or its widgets start, from the system's model name; until
/// then, and for anything else, iPhone. Shortcuts' action names are fixed
/// when the app is built, so they keep saying iPhone.
public enum ThisDevice {
    public nonisolated(unsafe) private(set) static var name = "iPhone"
    public nonisolated(unsafe) private(set) static var symbol = "iphone"

    /// Takes the device's words from `UIDevice.model` ("iPhone", "iPad").
    public static func adopt(model: String) {
        (name, symbol) = words(forModel: model)
    }

    public static func words(forModel model: String) -> (name: String, symbol: String) {
        model.hasPrefix("iPad") ? ("iPad", "ipad") : ("iPhone", "iphone")
    }
}
