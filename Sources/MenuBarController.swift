import SwiftUI
import AppKit

private final class StatusBarDropView: NSView {
    var onDragEntered: (() -> Void)?
    var onFileDropped: ((URL) -> Void)?
    var onLeftClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if hasFileURL(in: sender.draggingPasteboard) {
            onDragEntered?()
            return .copy
        }
        return []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        hasFileURL(in: sender.draggingPasteboard) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], let first = urls.first else {
            return false
        }
        onFileDropped?(first)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            onRightClick?(event)
        } else {
            onLeftClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?(event)
    }

    private func hasFileURL(in pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }
}

@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    let nav: AppNavigationModel

    private var statusItem: NSStatusItem?
    private var popover: NSPopover!
    private var hostingController: NSHostingController<AnyView>!
    private var dragMonitor: Any?
    private var lastDragAutoOpen: Date = .distantPast
    private var isActive = false

    init(nav: AppNavigationModel) {
        self.nav = nav
        super.init()
        setupPopover()
    }

    func activate() {
        guard !isActive else { return }
        isActive = true
        setupStatusItem()
        setupProximityDragMonitor()
    }

    func deactivate() {
        guard isActive else { return }
        isActive = false
        popover.performClose(nil)
        if let monitor = dragMonitor {
            NSEvent.removeMonitor(monitor)
            dragMonitor = nil
        }
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: 28)
        statusItem = item
        guard let button = item.button else { return }

        if let img = NSImage(systemSymbolName: "arrow.down.right.and.arrow.up.left", accessibilityDescription: "Squeeze") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            let configured = img.withSymbolConfiguration(cfg) ?? img
            configured.isTemplate = true
            button.image = configured
        }
        button.toolTip = "Squeeze — Drop a file here"

        let dropView = StatusBarDropView(frame: button.bounds)
        dropView.autoresizingMask = [.width, .height]
        dropView.onDragEntered = { [weak self] in
            Task { @MainActor in
                self?.showPopover(activate: false)
            }
        }
        dropView.onFileDropped = { [weak self] url in
            Task { @MainActor in
                self?.openFile(url)
            }
        }
        dropView.onLeftClick = { [weak self] in
            Task { @MainActor in
                self?.togglePopover()
            }
        }
        dropView.onRightClick = { [weak self] event in
            Task { @MainActor in
                self?.showContextMenu(event: event)
            }
        }
        button.addSubview(dropView)
    }

    private func setupPopover() {
        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.appearance = NSAppearance(named: .darkAqua)

        let root = ContentView(nav: nav)
            .preferredColorScheme(.dark)
        hostingController = NSHostingController(rootView: AnyView(root))
        hostingController.sizingOptions = .preferredContentSize
        popover.contentViewController = hostingController
    }

    private func setupProximityDragMonitor() {
        // Quando trascini un file vicino all'icona nella barra dei menu, apre subito il popover
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            Task { @MainActor in
                self?.handleGlobalDrag()
            }
        }
    }

    private func handleGlobalDrag() {
        guard isActive, !popover.isShown else { return }
        guard Date().timeIntervalSince(lastDragAutoOpen) > 0.6 else { return }
        guard let button = statusItem?.button, let win = button.window else { return }

        // Verifica che il cursore sia vicino all'icona nella barra dei menu (area generosa)
        let mouse = NSEvent.mouseLocation
        let iconRect = win.frame
        let proximityRect = NSRect(
            x: iconRect.minX - 65,
            y: iconRect.minY - 45,
            width: iconRect.width + 130,
            height: iconRect.height + 55
        )
        guard proximityRect.contains(mouse) else { return }

        // Controlla che nel trascinamento ci sia davvero almeno un file
        let dragPB = NSPasteboard(name: .drag)
        let hasFile = dragPB.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || (dragPB.types?.contains(.fileURL) ?? false)
        guard hasFile else { return }

        lastDragAutoOpen = Date()
        showPopover(activate: false)
    }

    func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover(activate: true)
        }
    }

    func showPopover(activate: Bool) {
        guard let button = statusItem?.button else { return }
        if !popover.isShown {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            if let popWin = popover.contentViewController?.view.window {
                popWin.appearance = NSAppearance(named: .darkAqua)
            }
        }
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func openFile(_ url: URL) {
        showPopover(activate: true)
        nav.openIncomingFile(url)
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        if NSApp.modalWindow != nil { return false }
        if nav.imageVM.isCompressing || nav.audioVM.isCompressing || nav.videoVM.isCompressing {
            return false
        }
        return true
    }

    private func showContextMenu(event: NSEvent) {
        let menu = NSMenu()
        let openItem = NSMenuItem(title: "Open Squeeze", action: #selector(menuOpen), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(menuSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Squeeze", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        if let button = statusItem?.button {
            NSMenu.popUpContextMenu(menu, with: event, for: button)
        }
    }

    @objc private func menuOpen() {
        showPopover(activate: true)
    }

    @objc private func menuSettings() {
        nav.selectedTool = .settings
        showPopover(activate: true)
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}
