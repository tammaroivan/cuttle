import AppKit
import SwiftUI

/// A small, non-activating toast at the top centre of the screen, under the menu bar:
/// "Masked 2 NAME, 1 EMAIL   Undo". Same spot in every app. Clicking it never steals focus.
@MainActor
final class Toast {
    static let shared = Toast()

    private var panel: ToastPanel?
    private var hideWork: DispatchWorkItem?
    private let state = ToastState()

    private init() {
        state.onClose = { [weak self] in self?.hide() }
        state.onHover = { [weak self] inside in
            if inside { self?.hideWork?.cancel() } else { self?.scheduleHide(after: 1.5) }
        }
    }

    func show(title: String, detail: String?, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        state.title = title
        state.detail = detail
        state.actionTitle = actionTitle
        state.action = action.map { act in { [weak self] in self?.hide(); act() } }

        let panel = self.panel ?? makePanel()
        self.panel = panel
        let size = panel.contentView?.fittingSize ?? NSSize(width: ToastView.width, height: 40)
        panel.setContentSize(size)
        panel.setFrameOrigin(Self.origin(for: size))
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; panel.animator().alphaValue = 1 }
        scheduleHide(after: action == nil ? 2.5 : 4.5)
    }

    func hide() {
        hideWork?.cancel()
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.18; panel.animator().alphaValue = 0 }) {
            panel.orderOut(nil)
        }
    }

    private func scheduleHide(after seconds: Double) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func makePanel() -> ToastPanel {
        let panel = ToastPanel(
            contentRect: NSRect(x: 0, y: 0, width: ToastView.width, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true
        )
        panel.level = .popUpMenu
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = NSHostingView(rootView: ToastView(state: state))
        return panel
    }

    /// Top centre of the active screen, just under the menu bar.
    private static func origin(for size: NSSize) -> NSPoint {
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 10)
    }
}

private final class ToastPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class ToastState: ObservableObject {
    @Published var title = ""
    @Published var detail: String?
    @Published var actionTitle: String?
    var action: (() -> Void)?
    var onClose: (() -> Void)?
    var onHover: ((Bool) -> Void)?
}

private struct ToastView: View {
    /// Fixed, so every toast lines up in the same place whatever it says.
    static let width: CGFloat = 400
    @ObservedObject var state: ToastState

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: CuttleIcon.image(active: true))
                .renderingMode(.template)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(state.title).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = state.detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let actionTitle = state.actionTitle {
                Button(actionTitle) { state.action?() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.leading, 4)
            }
            Button { state.onClose?() } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .onHover { state.onHover?($0) }
    }
}
