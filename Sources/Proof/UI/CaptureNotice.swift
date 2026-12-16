import AppKit

/// A brief status message excluded from captures.
@MainActor
enum CaptureNotice {
    private static var panel: NoticePanel?
    private static var hideTask: Task<Void, Never>?

    static func show(_ message: String, symbol: String = "sparkles") {
        show(message, symbol: symbol, captureScreen: nil)
    }

    static func showTextCopied(on screen: NSScreen) {
        show("Text copied to clipboard", symbol: "checkmark.circle.fill", captureScreen: screen, success: true)
    }

    static func showOCR(_ message: String, symbol: String = "text.viewfinder", on screen: NSScreen,
                        inProgress: Bool = false) {
        show(message, symbol: symbol, captureScreen: screen, inProgress: inProgress)
    }

    private static func show(_ message: String, symbol: String, captureScreen: NSScreen?,
                             success: Bool = false, inProgress: Bool = false) {
        let panel = self.panel ?? NoticePanel()
        self.panel = panel
        panel.setSuccessStyle(success)
        panel.label.stringValue = message
        panel.icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        let size = NSSize(width: min(panel.label.intrinsicContentSize.width + (success ? 60 : 52), 460),
                          height: captureScreen == nil ? 34 : 52)
        let screen = captureScreen ?? NSScreen.screens.first ?? ScreenGeometry.screenUnderMouse
        let visible = screen.visibleFrame
        let origin = captureScreen == nil
            ? NSPoint(x: visible.maxX - size.width - 12, y: visible.maxY - size.height - 8)
            : NSPoint(x: visible.midX - size.width / 2, y: max(screen.frame.minY + 60, visible.minY + 12))
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        hideTask?.cancel()
        hideTask = nil
        guard !inProgress else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.3
                panel.animator().alphaValue = 0
            }, completionHandler: nil)
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
        }
    }
}

private final class NoticePanel: NSPanel, CaptureChrome {
    let label = NSTextField(labelWithString: "")
    let icon = NSImageView()
    private let box = NSView()
    private let material = NSVisualEffectView()

    func setSuccessStyle(_ success: Bool) {
        let green = NSColor(srgbRed: 0.05, green: 0.32, blue: 0.20, alpha: 1)
        box.layer?.backgroundColor = success ? green.cgColor : nil
        material.isHidden = success
        label.font = .systemFont(ofSize: success ? 16 : 13, weight: success ? .semibold : .medium)
        label.textColor = success ? .white : .labelColor
        icon.symbolConfiguration = .init(pointSize: success ? 19 : 13, weight: .regular)
        icon.contentTintColor = success ? .white : .controlAccentColor
    }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        box.wantsLayer = true
        box.layer?.cornerRadius = 10
        box.layer?.masksToBounds = true
        material.material = .hudWindow
        material.state = .active
        material.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(material)
        label.lineBreakMode = .byTruncatingTail
        let row = NSStackView(views: [icon, label])
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 14)
        row.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(row)
        NSLayoutConstraint.activate([
            material.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            material.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            material.topAnchor.constraint(equalTo: box.topAnchor),
            material.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            row.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        contentView = box
        appearance = NSAppearance(named: .vibrantDark)
    }
}
