import AppKit
import CompanionCore
import SwiftUI

/// The Listening and Listening History windows (6 December 2026), opened
/// from the gear menu. Plain AppKit windows rather than SwiftUI scenes, so
/// neither can open by itself at launch; each is let go when it closes, so a
/// closed window does no work.
@MainActor
final class ListeningWindows: NSObject, NSWindowDelegate {
    let controller: ListeningController
    private var settings: NSWindow?
    private var history: NSWindow?

    init(controller: ListeningController) {
        self.controller = controller
    }

    func showSettings() {
        settings = show(settings, title: "Listening Settings", autosave: "Listening", resizable: false) { [unowned self] in
            AnyView(ListeningSettingsWindow(controller: controller, showHistory: { [weak self] in self?.showHistory() }))
        }
    }

    func showHistory() {
        history = show(history, title: "Listening History", autosave: "ListeningHistory", resizable: true) { [unowned self] in
            AnyView(ListeningHistoryWindow(controller: controller, showSettings: { [weak self] in self?.showSettings() }))
        }
    }

    private func show(_ existing: NSWindow?, title: String, autosave: String, resizable: Bool,
                      content: () -> AnyView) -> NSWindow {
        let window = existing ?? makeWindow(title: title, autosave: autosave, resizable: resizable, content: content())
        // A menu bar app isn't frontmost when its menu is used.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private func makeWindow(title: String, autosave: String, resizable: Bool, content: AnyView) -> NSWindow {
        // The window follows the content: settings grow as sections open.
        // In whole points, as a window's frame is: with History on, the
        // settings are 481.25 points high, and AppKit resized the window
        // between 481 and 482 until it gave up and quit the app (7 December
        // 2026).
        let host = NSHostingController(rootView: resizable ? content : AnyView(WholePoints { content }))
        if !resizable { host.sizingOptions = [.preferredContentSize] }
        let window = NSWindow(contentViewController: host)
        window.title = title
        window.styleMask = resizable ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName(autosave)
        window.delegate = self
        return window
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow else { return }
        if closed === settings { settings = nil }
        if closed === history { history = nil }
        closed.contentViewController = nil
    }
}

/// Its content, sized up to whole points.
struct WholePoints: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
