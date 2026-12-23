import SwiftUI

/// What LidAwake is doing, as shown by the menu bar icon and announced by the banner.
struct Mode: Equatable {
    let symbol: String
    let title: String
    let detail: String
    let isOn: Bool
    /// Not shown, but picking the same duration again counts as a change.
    var deadline: Date?
}

private struct BannerView: View {
    let mode: Mode

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: mode.symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(mode.isOn ? Color.orange : .secondary)
                .frame(width: 40, height: 40)
                .overlay { Circle().strokeBorder(mode.isOn ? Color.orange : .secondary, lineWidth: 1.5) }
            VStack(alignment: .leading, spacing: 1) {
                Text(mode.title).font(.headline)
                Text(mode.detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .padding(.trailing, 16)
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.separator) }
        .fixedSize()
    }
}

/// A capsule at the top center of the screen that never takes focus or clicks.
@MainActor
final class Banner {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
    private var dismissal: Task<Void, Never>?

    init() {
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
    }

    func show(_ mode: Mode) {
        guard let screen = NSScreen.main else { return }
        dismissal?.cancel()

        let content = NSHostingView(rootView: BannerView(mode: mode))
        let size = content.fittingSize
        let area = screen.visibleFrame
        let frame = NSRect(x: area.midX - size.width / 2, y: area.maxY - size.height - 12,
                           width: size.width, height: size.height)
        let slide: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 16
        panel.contentView = content
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.setFrame(frame.offsetBy(dx: 0, dy: panel.isVisible ? 0 : slide), display: true)
        panel.orderFrontRegardless()
        animate(to: frame, alpha: 1)

        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: "\(mode.title). \(mode.detail)",
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])

        dismissal = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            animate(to: frame.offsetBy(dx: 0, dy: slide), alpha: 0)
            try? await Task.sleep(for: .seconds(0.3))
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
        }
    }

    private func animate(to frame: NSRect, alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.25
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = alpha
        }
    }
}
