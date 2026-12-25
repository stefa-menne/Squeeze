import SwiftUI
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let nav = AppNavigationModel()
    private var menuBar: MenuBarController!
    private var mainWindow: NSWindow?
    private var modeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBar = MenuBarController(nav: nav)

        modeObserver = NotificationCenter.default.addObserver(
            forName: .appPresentationModeChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.applyPresentationMode(openImmediately: true)
            }
        }

        applyPresentationMode(openImmediately: true)
    }

    private func applyPresentationMode(openImmediately: Bool) {
        switch AppSettings.shared.presentationMode {
        case .menuBar:
            if let win = mainWindow {
                win.orderOut(nil)
                mainWindow = nil
            }
            NSApp.setActivationPolicy(.accessory)
            menuBar.activate()
            if openImmediately {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    self?.menuBar.showPopover(activate: true)
                }
            }

        case .window:
            menuBar.deactivate()
            NSApp.setActivationPolicy(.regular)
            showMainWindow()
        }
    }

    private func showMainWindow() {
        if let existing = mainWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 340),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Squeeze"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.backgroundColor = .black
        win.isOpaque = true
        win.appearance = NSAppearance(named: .darkAqua)
        win.isReleasedWhenClosed = false

        let host = NSHostingController(rootView: ContentView(nav: nav).preferredColorScheme(.dark))
        host.sizingOptions = .preferredContentSize
        win.contentViewController = host
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        mainWindow = win
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let first = urls.first else { return }
        switch AppSettings.shared.presentationMode {
        case .menuBar:
            menuBar?.openFile(first)
        case .window:
            showMainWindow()
            nav.openIncomingFile(first)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if AppSettings.shared.presentationMode == .window && !flag {
            showMainWindow()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        AppSettings.shared.presentationMode == .window
    }
}

@main
struct SqueezeMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
