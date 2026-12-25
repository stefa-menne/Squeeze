import SwiftUI
import AppKit

final class CompareWindowController {
    static let shared = CompareWindowController()
    private var window: NSWindow?

    @MainActor
    func show(
        originalURL: URL,
        compressedURL: URL,
        originalSize: Int64,
        compressedSize: Int64,
        originalDims: String,
        compressedDims: String
    ) {
        if let existing = window {
            existing.close()
            window = nil
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Compare"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.backgroundColor = .black
        win.isOpaque = true
        win.appearance = NSAppearance(named: .darkAqua)
        win.collectionBehavior = [.fullScreenPrimary]
        win.minSize = NSSize(width: 600, height: 440)
        win.isReleasedWhenClosed = false

        let view = ImageCompareView(
            originalURL: originalURL,
            compressedURL: compressedURL,
            originalSize: originalSize,
            compressedSize: compressedSize,
            originalDims: originalDims,
            compressedDims: compressedDims,
            onToggleFullScreen: { [weak win] in
                win?.toggleFullScreen(nil)
            },
            onClose: { [weak win] in
                win?.close()
            }
        )

        win.contentView = NSHostingView(rootView: view)
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
    }
}

enum CompareDragMode {
    case none
    case slider
    case pan
}

@MainActor
final class CompareViewModel: ObservableObject {
    @Published var split: CGFloat = 0.5
    @Published var zoom: CGFloat = 1.0
    @Published var pan: CGSize = .zero
    @Published var originalImage: NSImage?
    @Published var compressedImage: NSImage?
    @Published var isFullScreen = false

    // Stato temporaneo per gesture continue
    var baseZoom: CGFloat = 1.0
    var basePan: CGSize = .zero
    var dragMode: CompareDragMode = .none

    let minZoom: CGFloat = 1.0
    let maxZoom: CGFloat = 8.0

    func load(originalURL: URL, compressedURL: URL) {
        Task.detached(priority: .userInitiated) {
            let orig = NSImage(contentsOf: originalURL)
            let comp = NSImage(contentsOf: compressedURL)
            await MainActor.run {
                self.originalImage = orig
                self.compressedImage = comp
            }
        }
    }

    func clampPan(_ proposed: CGSize, fitSize: CGSize, forZoom z: CGFloat) -> CGSize {
        guard z > 1.0 else { return .zero }
        let maxX = fitSize.width * (z - 1.0) / 2.0
        let maxY = fitSize.height * (z - 1.0) / 2.0
        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    func setZoom(_ newZoom: CGFloat, fitSize: CGSize) {
        let clamped = min(max(newZoom, minZoom), maxZoom)
        zoom = clamped
        baseZoom = clamped
        pan = clampPan(pan, fitSize: fitSize, forZoom: clamped)
        basePan = pan
    }

    func zoomIn(fitSize: CGSize) {
        setZoom(zoom * 1.5, fitSize: fitSize)
    }

    func zoomOut(fitSize: CGSize) {
        setZoom(zoom / 1.5, fitSize: fitSize)
    }

    func resetZoom() {
        zoom = 1.0
        baseZoom = 1.0
        pan = .zero
        basePan = .zero
    }
}

struct ImageCompareView: View {
    let originalURL: URL
    let compressedURL: URL
    let originalSize: Int64
    let compressedSize: Int64
    let originalDims: String
    let compressedDims: String
    let onToggleFullScreen: () -> Void
    let onClose: () -> Void

    @StateObject private var model = CompareViewModel()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                // Barra superiore minimal: controlli zoom + Schermo intero + Chiudi
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Spacer()

                        // Pillola zoom minimal (− | 100% | +)
                        HStack(spacing: 2) {
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    model.setZoom(model.zoom / 1.5, fitSize: currentFitSizeHint)
                                }
                            } label: {
                                Image(systemName: "minus")
                                    .font(.caption.weight(.semibold))
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                            .disabled(model.zoom <= model.minZoom)
                            .keyboardShortcut("-", modifiers: .command)

                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    model.resetZoom()
                                }
                            } label: {
                                Text("\(Int((model.zoom * 100).rounded()))%")
                                    .font(.caption.weight(.semibold))
                                    .monospacedDigit()
                                    .frame(minWidth: 42)
                            }
                            .buttonStyle(.plain)
                            .keyboardShortcut("0", modifiers: .command)
                            .help("Reset zoom to 100%")

                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    model.setZoom(model.zoom * 1.5, fitSize: currentFitSizeHint)
                                }
                            } label: {
                                Image(systemName: "plus")
                                    .font(.caption.weight(.semibold))
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                            .disabled(model.zoom >= model.maxZoom)
                            .keyboardShortcut("+", modifiers: .command)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .glassEffect(.regular.interactive(), in: Capsule())

                        Button {
                            onToggleFullScreen()
                        } label: {
                            Label(
                                model.isFullScreen ? "Exit Full Screen" : "Full Screen",
                                systemImage: model.isFullScreen
                                    ? "arrow.down.right.and.arrow.up.left"
                                    : "arrow.up.left.and.arrow.down.right"
                            )
                            .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.glass)

                        Button {
                            onClose()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .semibold))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.glass)
                        .clipShape(Circle())
                        .keyboardShortcut(.escape, modifiers: [])
                        .help("Close")
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 10)

                // Area confronto immagine con zoom (pinch / doppio clic / pulsanti) + pan + slider
                if let orig = model.originalImage, let comp = model.compressedImage {
                    GeometryReader { geo in
                        let fitSize = aspectFitSize(for: orig.size, in: geo.size)
                        let splitX = fitSize.width * model.split

                        ZStack {
                            // Destra: immagine compressa (zoomata e spostata in sincrono)
                            Image(nsImage: comp)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: fitSize.width, height: fitSize.height)
                                .scaleEffect(model.zoom)
                                .offset(model.pan)

                            // Sinistra: immagine originale ritagliata allo slider (stesso zoom e pan)
                            Image(nsImage: orig)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: fitSize.width, height: fitSize.height)
                                .scaleEffect(model.zoom)
                                .offset(model.pan)
                                .mask(alignment: .leading) {
                                    Rectangle()
                                        .frame(width: max(0, splitX), height: fitSize.height)
                                }

                            // Etichette chiare in basso a sinistra (Originale) e in basso a destra (Compressa)
                            VStack {
                                Spacer()
                                HStack {
                                    sideLabel(
                                        arrow: "arrow.left",
                                        title: "ORIGINAL",
                                        detail: "\(ByteFormatter.exact(originalSize)) · \(originalDims)",
                                        leadingArrow: true
                                    )
                                    Spacer()
                                    sideLabel(
                                        arrow: "arrow.right",
                                        title: "COMPRESSED",
                                        detail: "\(ByteFormatter.exact(compressedSize)) · \(compressedDims)",
                                        leadingArrow: false
                                    )
                                }
                                .padding(14)
                            }
                            .frame(width: fitSize.width, height: fitSize.height)
                            .allowsHitTesting(false)

                            // Linea divisoria + maniglia Liquid Glass
                            ZStack {
                                Rectangle()
                                    .fill(Color.white.opacity(0.95))
                                    .frame(width: 2, height: fitSize.height)
                                    .shadow(color: .black.opacity(0.7), radius: 3)

                                Image(systemName: "chevron.left.chevron.right")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 40, height: 40)
                                    .glassEffect(.regular.interactive(), in: Circle())
                                    .shadow(color: .black.opacity(0.5), radius: 6, y: 2)
                            }
                            .position(x: splitX, y: fitSize.height / 2)
                        }
                        .frame(width: fitSize.width, height: fitSize.height)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    if model.dragMode == .none {
                                        let nearDivider = abs(value.startLocation.x - splitX) < 30
                                        if model.zoom <= 1.01 || nearDivider {
                                            model.dragMode = .slider
                                        } else {
                                            model.dragMode = .pan
                                            model.basePan = model.pan
                                        }
                                    }

                                    switch model.dragMode {
                                    case .slider:
                                        let clamped = min(max(value.location.x / max(1, fitSize.width), 0.0), 1.0)
                                        model.split = clamped
                                    case .pan:
                                        let proposed = CGSize(
                                            width: model.basePan.width + value.translation.width,
                                            height: model.basePan.height + value.translation.height
                                        )
                                        model.pan = model.clampPan(proposed, fitSize: fitSize, forZoom: model.zoom)
                                    case .none:
                                        break
                                    }
                                }
                                .onEnded { _ in
                                    model.dragMode = .none
                                    model.basePan = model.pan
                                }
                        )
                        .simultaneousGesture(
                            MagnificationGesture()
                                .onChanged { scale in
                                    let proposed = min(max(model.baseZoom * scale, model.minZoom), model.maxZoom)
                                    model.zoom = proposed
                                    model.pan = model.clampPan(model.pan, fitSize: fitSize, forZoom: proposed)
                                }
                                .onEnded { _ in
                                    model.baseZoom = model.zoom
                                    model.basePan = model.pan
                                }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.snappy(duration: 0.22)) {
                                if model.zoom > 1.05 {
                                    model.resetZoom()
                                } else {
                                    model.setZoom(3.0, fitSize: fitSize)
                                }
                            }
                        }
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 18)
                } else {
                    Spacer()
                    ProgressView()
                        .controlSize(.large)
                    Spacer()
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            model.load(originalURL: originalURL, compressedURL: compressedURL)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            model.isFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            model.isFullScreen = false
        }
    }

    private var currentFitSizeHint: CGSize {
        guard let img = model.originalImage else { return CGSize(width: 800, height: 600) }
        return aspectFitSize(for: img.size, in: CGSize(width: 880, height: 580))
    }

    private func sideLabel(arrow: String, title: String, detail: String, leadingArrow: Bool) -> some View {
        HStack(spacing: 6) {
            if leadingArrow {
                Image(systemName: arrow)
                    .font(.caption.weight(.bold))
            }
            VStack(alignment: leadingArrow ? .leading : .trailing, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.bold))
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.85))
                    .monospacedDigit()
            }
            if !leadingArrow {
                Image(systemName: arrow)
                    .font(.caption.weight(.bold))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.black.opacity(0.55), in: Capsule())
        .glassEffect(.regular, in: Capsule())
    }

    private func aspectFitSize(for imageSize: CGSize, in container: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return container
        }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }
}
