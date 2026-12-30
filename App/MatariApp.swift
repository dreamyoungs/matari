import SwiftUI
import AppKit

@main
struct MatariApp: App {
    @StateObject private var viewModel = UsageViewModel()
    @StateObject private var floatingPanel = FloatingUsagePanel()

    var body: some Scene {
        MenuBarExtra {
            if floatingPanel.isPinned {
                VStack(alignment: .leading, spacing: 12) {
                    Text("MATARI 독립창으로 보는 중").font(.headline)
                    Button("독립창 앞으로 가져오기") { floatingPanel.show() }
                    Button("메뉴바로 돌아가기") { floatingPanel.unpin() }
                }
                .padding(16)
            } else {
                UsagePanelView(viewModel: viewModel, togglePin: {
                    floatingPanel.pin(viewModel: viewModel)
                })
            }
        } label: {
            MenuBarLabelView(snapshot: viewModel.snapshot, antigravityQuota: viewModel.antigravityQuota,
                isLoading: viewModel.isScanning, now: viewModel.currentTime)
        }
        .menuBarExtraStyle(.window)

    }
}

@MainActor
final class FloatingUsagePanel: ObservableObject {
    @Published private(set) var isPinned = false
    private var panel: NSPanel?
    private var lastOrigin: NSPoint?

    func pin(viewModel: UsageViewModel) {
        guard panel == nil else { show(); return }
        let menuWindow = NSApp.keyWindow
        let window = UsageFloatingWindow(
            contentRect: NSRect(x: 0, y: 0, width: UsagePanelView.preferredWidth, height: 640),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "MATARI 사용량"
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = false
        window.hasShadow = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let content = UsagePanelView(viewModel: viewModel, isPinned: true, setAlwaysOnTop: { [weak window] enabled in
            window?.isFloatingPanel = enabled
            window?.level = enabled ? .floating : .normal
        }) { [weak self] in
            self?.unpin()
        }
        .fixedSize()
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: PanelSizePreference.self, value: geometry.size)
            }
        }
        .onPreferenceChange(PanelSizePreference.self) { [weak self] size in
            self?.resize(to: size)
        }
        let hosting = NSHostingView(rootView: content)
        window.contentView = hosting
        window.setContentSize(hosting.fittingSize)
        if let lastOrigin {
            window.setFrameOrigin(lastOrigin)
        } else {
            window.center()
        }
        // A disconnected monitor must not strand the panel offscreen.
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) {
            window.center()
        }
        panel = window
        keepOnScreen(window)
        isPinned = true
        menuWindow?.orderOut(nil)
        show()
    }

    func show() {
        panel?.makeKeyAndOrderFront(nil)
    }

    private func resize(to size: CGSize) {
        guard let panel, size.width > 0, size.height > 0,
              panel.contentView?.frame.size != size else { return }
        let top = panel.frame.maxY
        panel.setContentSize(size)
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: top - panel.frame.height))
        keepOnScreen(panel)
    }

    private func keepOnScreen(_ window: NSWindow) {
        guard let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        window.setFrameOrigin(NSPoint(
            x: max(visible.minX, min(window.frame.minX, visible.maxX - window.frame.width)),
            y: max(visible.minY, min(window.frame.minY, visible.maxY - window.frame.height))
        ))
    }

    func unpin() {
        lastOrigin = panel?.frame.origin
        panel?.close()
        panel = nil
        isPinned = false
    }
}

private struct PanelSizePreference: PreferenceKey {
    static let defaultValue = CGSize.zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

struct WindowDragRegion: NSViewRepresentable {
    var leadingExclusion: CGFloat = 0
    var trailingExclusion: CGFloat = 0

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {
        nsView.leadingExclusion = leadingExclusion
        nsView.trailingExclusion = trailingExclusion
        nsView.window?.invalidateCursorRects(for: nsView)
    }

    final class DragView: NSView {
        var leadingExclusion: CGFloat = 0
        var trailingExclusion: CGFloat = 0
        private var dragBounds: NSRect {
            NSRect(x: bounds.minX + leadingExclusion, y: bounds.minY,
                   width: max(0, bounds.width - leadingExclusion - trailingExclusion), height: bounds.height)
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard dragBounds.contains(convert(point, from: superview)) else { return nil }
            return super.hitTest(point)
        }
        override func resetCursorRects() {
            addCursorRect(dragBounds, cursor: .openHand)
        }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
}

private final class UsageFloatingWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) {
        // Escape does not dismiss an explicitly pinned usage panel.
    }
}

/// Track the screen containing this window, including moving it between displays
/// and changes to display scaling or the Dock's reserved space.
struct PanelScreenObserver: NSViewRepresentable {
    let onChange: (CGRect) -> Void

    func makeNSView(context: Context) -> ScreenView {
        let view = ScreenView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ScreenView, context: Context) {
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: ScreenView, coordinator: ()) {
        NotificationCenter.default.removeObserver(view)
        view.onChange = nil
    }

    final class ScreenView: NSView {
        var onChange: ((CGRect) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                    name: NSWindow.didChangeScreenNotification, object: window)
                NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                    name: NSApplication.didChangeScreenParametersNotification, object: nil)
            }
            screenChanged()
        }

        @objc private func screenChanged() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let screen = self.window?.screen ?? NSScreen.main else { return }
                self.onChange?(screen.visibleFrame)
            }
        }

        deinit { NotificationCenter.default.removeObserver(self) }
    }
}
