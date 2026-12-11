// Copied from Darkroom.
import AppKit
import SwiftUI

/// No title bar: a 40 pt top bar takes its place (Studio Matte §5). AppKit keeps the traffic lights
/// at the top of a 28 pt bar, so they are moved down to the bar's middle (20 pt from the top) and
/// put back after every resize or full-screen change.
enum WindowChrome {
    static let barHeight: CGFloat = 40
    static let lightsWidth: CGFloat = 94
    static let fullScreenInset: CGFloat = 14

    @MainActor private static var observers: [ObjectIdentifier: [NSObjectProtocol]] = [:]

    @MainActor
    static func configure(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard observers[id] == nil else { placeLights(window); return }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = false
        window.backgroundColor = .matteWindow
        window.appearance = NSAppearance(named: .darkAqua)
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        if let tb = window.toolbar { tb.isVisible = false }
        placeLights(window)

        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
            NSWindow.didExitFullScreenNotification, NSWindow.didEnterFullScreenNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didDeminiaturizeNotification,
            NSWindow.didChangeScreenNotification,
        ]
        var tokens: [NSObjectProtocol] = names.map { name in
            nc.addObserver(forName: name, object: window, queue: .main) { note in
                MainActor.assumeIsolated { if let w = note.object as? NSWindow { placeLights(w) } }
            }
        }
        tokens.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { observers.removeValue(forKey: id)?.forEach { nc.removeObserver($0) } }
        })
        observers[id] = tokens
    }

    @MainActor
    static func placeLights(_ window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        for (i, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let b = window.standardWindowButton(kind), let bar = b.superview else { continue }
            let y = bar.frame.height - barHeight / 2 - b.frame.height / 2
            let x = 14 + CGFloat(i) * 20
            if abs(b.frame.origin.y - y) > 0.5 || abs(b.frame.origin.x - x) > 0.5 {
                b.setFrameOrigin(NSPoint(x: x, y: y))
            }
        }
    }

    /// Double-click on the empty bar: what the user set in System Settings.
    @MainActor
    static func doubleClick(_ w: NSWindow?) {
        guard let w else { return }
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize" {
        case "Minimize": w.performMiniaturize(nil)
        case "None": break
        default: w.performZoom(nil)
        }
    }
}

/// Gets hold of the hosting NSWindow once the view is in it.
struct WindowHook: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    final class Probe: NSView {
        var onWindow: ((NSWindow) -> Void)?
        private weak var hooked: NSWindow?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let w = window, hooked !== w else { return }
            hooked = w
            onWindow?(w)
        }
    }

    func makeNSView(context: Context) -> Probe { let v = Probe(); v.onWindow = onWindow; return v }
    func updateNSView(_ v: Probe, context: Context) { v.onWindow = onWindow }
}

/// The empty part of the top bar: drags the window, double-click does the system's action.
struct DragArea: NSViewRepresentable {
    final class V: NSView {
        override func mouseDown(with e: NSEvent) {
            if e.clickCount == 2 { WindowChrome.doubleClick(window) } else { window?.performDrag(with: e) }
        }
    }
    func makeNSView(context: Context) -> V { V() }
    func updateNSView(_ nsView: V, context: Context) {}
}
