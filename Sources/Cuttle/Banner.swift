import AppKit
import CuttleCore
import SwiftUI

/// The paste banner: a pill at the top centre of the screen, under the menu bar (and the notch).
/// "3 values masked · Undo". Hovering opens it into the list of what was replaced, each with
/// "Never mask". It drains in 5 seconds; hovering holds it. Clicking it never takes focus away
/// from the field the user pasted into.
///
/// The panel never changes size: it is a fixed, transparent window big enough for the opened
/// banner, and the pill grows inside it. Resizing a window under the pointer makes AppKit send
/// false exit/enter events, which made hover flap.
///
/// The panel ignores the mouse everywhere except over the pill, so the transparent part never
/// swallows a click on the tab bar underneath. Hover comes from the same pointer check rather
/// than SwiftUI's onHover, which can't fire while the window ignores the mouse.
@MainActor
final class Banner {
    static let shared = Banner()

    private var panel: BannerPanel?
    private let state = BannerState()
    private var hideWork: DispatchWorkItem?
    private var hiding = false
    private var pointerTimer: Timer?

    private init() {
        state.onUndo = { [weak self] in self?.undo() }
        state.onNeverMask = { [weak self] item in self?.neverMask(item) }
    }

    // MARK: Showing

    func showMasked(_ items: [MaskedItem], in place: String) {
        guard !items.isEmpty else { return }
        let settings = AppSettings.shared
        settings.pasteCount += 1
        state.showHint = settings.alwaysMaskShortcut && settings.pasteCount <= 3
        present(.masked(items: items, place: place), duration: 5)
        announce("\(plural(items.count, "value")) masked")
    }

    /// A short note in the same spot: "Pasted original", "Will always mask "Acme"".
    func showMessage(_ text: String, symbol: String? = nil, duration: TimeInterval = 2) {
        present(.message(text: text, symbol: symbol), duration: duration)
        announce(text)
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        guard let panel, panel.isVisible else { return }
        hiding = true
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 0
            if !reduceMotion { panel.animator().setFrame(panel.frame.offsetBy(dx: 0, dy: 8), display: true) }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hideWork == nil, self.state.content != nil, panel.alphaValue == 0 else { return }
                panel.orderOut(nil)
                self.state.content = nil
                self.state.expanded = false
                self.state.hovering = false
                self.hiding = false
                self.stopTracking()
            }
        })
    }

    private func present(_ content: BannerState.Content, duration: TimeInterval) {
        let wasVisible = panel?.isVisible == true && state.content != nil
        state.content = content
        state.expanded = false
        state.duration = duration
        state.hovering = false
        hiding = false
        start(remaining: duration)

        let panel = self.panel ?? makePanel()
        self.panel = panel
        let target = panelFrame()
        if wasVisible && panel.alphaValue > 0 {
            panel.setFrame(target, display: true)
            panel.alphaValue = 1
        } else {
            // Appear: fade in while sliding down 8pt (opacity only with Reduce Motion).
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            panel.setFrame(reduceMotion ? target : target.offsetBy(dx: 0, dy: 8), display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(target, display: true)
            }
        }
        startTracking()
        DispatchQueue.main.async { [weak self] in self?.pointerMoved() }   // once the pill is laid out
    }

    // MARK: Pointer

    /// Polls the pointer while the banner is up (a few seconds at a time). Mouse-moved events
    /// aren't reliable here: Cuttle never takes focus, and its panel is never key.
    private func startTracking() {
        guard pointerTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
    }

    private func stopTracking() {
        pointerTimer?.invalidate()
        pointerTimer = nil
        panel?.ignoresMouseEvents = true
    }

    /// Takes mouse events only over the pill, and opens or closes it as the pointer comes and goes.
    private func pointerMoved() {
        guard let panel, panel.isVisible, state.content != nil, !hiding else { return }
        let pill = state.pillFrame   // in the hosting view, top-left origin
        let onScreen = NSRect(x: panel.frame.minX + pill.minX, y: panel.frame.maxY - pill.maxY,
                              width: pill.width, height: pill.height)
        let inside = !pill.isEmpty && onScreen.contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        hover(inside)
    }

    // MARK: Timer

    /// (Re)starts the countdown with `remaining` seconds left.
    private func start(remaining: TimeInterval) {
        hideWork?.cancel()
        state.deadline = Date().addingTimeInterval(remaining)
        state.heldRemaining = nil
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.hideWork = nil
                self?.hide()
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
    }

    private func hover(_ inside: Bool) {
        guard state.content != nil, panel?.isVisible == true, !hiding, state.hovering != inside else { return }
        state.hovering = inside
        if inside {
            hideWork?.cancel()
            hideWork = nil
            state.heldRemaining = max(0, state.deadline.timeIntervalSinceNow)
            if case .masked = state.content { setExpanded(true) }
        } else {
            let left = max(state.heldRemaining ?? 0, 1.5)
            setExpanded(false)
            start(remaining: left)
        }
    }

    private func setExpanded(_ expanded: Bool) {
        guard state.expanded != expanded else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.8)) {
            state.expanded = expanded
        }
    }

    // MARK: Actions

    private func undo() {
        if PasteInterceptor.shared.undoLastPaste() {
            showMessage("Pasted original", symbol: "arrow.uturn.backward")
        } else {
            showMessage("Switch back to the app you pasted into, then undo there", symbol: "exclamationmark.circle", duration: 3)
        }
    }

    private func neverMask(_ item: MaskedItem) {
        AppSettings.shared.addLine(item.original, to: \.ignoreTermsText)
        guard case .masked(var items, let place) = state.content else { return }
        items.removeAll { $0 == item }
        if items.isEmpty {
            state.hovering = false
            hide()
            return
        }
        withAnimation(.easeOut(duration: 0.2)) {
            state.content = .masked(items: items, place: place)
        }
    }

    // MARK: Window

    private func makePanel() -> BannerPanel {
        let panel = BannerPanel(
            contentRect: NSRect(origin: .zero, size: BannerView.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true
        )
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false   // drawn by the pill, so it follows the pill as it grows
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = true   // until the pointer is over the pill
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let hosting = NSHostingView(rootView: BannerView(state: state))
        hosting.sizingOptions = []   // the panel keeps its fixed size
        panel.contentView = hosting
        return panel
    }

    /// Centred on the screen with the key window; the pill's top sits 6pt under the menu bar
    /// or the notch. The panel reaches `BannerView.shadowPad` past the pill on every side.
    private func panelFrame() -> NSRect {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let full = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var top = screen?.visibleFrame.maxY ?? full.maxY - 24
        if #available(macOS 12, *), let inset = screen?.safeAreaInsets.top, inset > 0 {
            top = min(top, full.maxY - inset)   // full-screen apps hide the menu bar but not the notch
        }
        let size = BannerView.panelSize
        return NSRect(x: (full.midX - size.width / 2).rounded(),
                      y: (top - 6 + BannerView.shadowPad - size.height).rounded(),
                      width: size.width, height: size.height)
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

private final class BannerPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class BannerState: ObservableObject {
    enum Content: Equatable {
        case masked(items: [MaskedItem], place: String)
        case message(text: String, symbol: String?)
    }

    @Published var content: Content?
    @Published var expanded = false
    @Published var hovering = false
    @Published var showHint = false
    /// When the countdown ends, and how long it was.
    @Published var deadline = Date()
    @Published var duration: TimeInterval = 5
    /// Seconds left when the countdown was paused by hovering; nil while it runs.
    @Published var heldRemaining: TimeInterval?

    /// The pill's frame in the hosting view, for hit-testing the pointer.
    var pillFrame = CGRect.zero
    var onUndo: (() -> Void)?
    var onNeverMask: ((MaskedItem) -> Void)?

    func fraction(at date: Date) -> Double {
        let left = heldRemaining ?? max(0, deadline.timeIntervalSince(date))
        return duration > 0 ? min(1, left / duration) : 0
    }
}

struct BannerView: View {
    static let collapsedWidth: CGFloat = 260
    static let expandedWidth: CGFloat = 380
    static let height: CGFloat = 42
    private static let rowHeight: CGFloat = 28
    private static let maxRows = 6
    /// Room around the pill for its shadow.
    static let shadowPad: CGFloat = 16
    /// Tallest the opened banner gets: header, a full scrolling list, and the hint line.
    private static let maxHeight: CGFloat = height + rowHeight * CGFloat(maxRows) + 6 + 40
    static let panelSize = NSSize(width: expandedWidth + shadowPad * 2, height: maxHeight + shadowPad * 2)

    @ObservedObject var state: BannerState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var cornerRadius: CGFloat { state.expanded ? 18 : Self.height / 2 }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous) }

    var body: some View {
        VStack(spacing: 0) {
            switch state.content {
            case .masked(let items, let place):
                header(title: "\(plural(items.count, "value")) masked", subtitle: state.expanded ? place : nil,
                       symbol: nil, undo: true)
                if state.expanded { list(items) }
            case .message(let text, let symbol):
                header(title: text, subtitle: nil, symbol: symbol, undo: false)
            case nil:
                EmptyView()
            }
        }
        .frame(width: state.expanded ? Self.expandedWidth : Self.collapsedWidth, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(BannerBackground(shape: shape))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .clipShape(shape)
        .contentShape(shape)
        .background(PillShadow(shape: shape))
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { state.pillFrame = geo.frame(in: .global) }
                .onChange(of: geo.frame(in: .global)) { state.pillFrame = $0 }
        })
        .padding(Self.shadowPad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func header(title: String, subtitle: String?, symbol: String?, undo: Bool) -> some View {
        HStack(spacing: 8) {
            ring(symbol: symbol)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: undo ? .semibold : .medium)).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if undo {
                Button("Undo") { state.onUndo?() }
                    .buttonStyle(PillButtonStyle())
            }
        }
        .padding(4)
        .padding(.trailing, undo ? 4 : 10)
        .frame(height: Self.height)
    }

    /// Countdown ring draining clockwise around the Cuttle mark (or a symbol for notes).
    private func ring(symbol: String?) -> some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: state.heldRemaining != nil)) { context in
            ZStack {
                Circle().stroke(Color.primary.opacity(0.12), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: state.fraction(at: context.date))
                    .stroke(Color.green, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .scaleEffect(x: -1)   // drains clockwise
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.green)
                } else {
                    Image(nsImage: CuttleIcon.image(active: true))
                        .resizable()
                        .renderingMode(.template)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 20)
                        .foregroundStyle(.green)
                }
            }
            .frame(width: 30, height: 30)
            .padding(2)
        }
        .accessibilityHidden(true)
    }

    private func list(_ items: [MaskedItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            let rows = VStack(spacing: 0) {
                ForEach(items, id: \.placeholder) { item in
                    ItemRow(item: item) { state.onNeverMask?(item) }
                        .frame(height: Self.rowHeight)
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
            if items.count > Self.maxRows {
                ScrollView { rows }.frame(height: Self.rowHeight * CGFloat(Self.maxRows) + 6)
            } else {
                rows
            }
            if state.showHint {
                Divider().opacity(0.6)
                Text("Select missed text, then ⌥⌘M")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
    }
}

/// A soft shadow outside the pill only. A plain `.shadow` on the pill would trace its text and
/// icons instead: the glass background isn't part of what the shadow is drawn from.
private struct PillShadow: View {
    let shape: RoundedRectangle

    var body: some View {
        shape.fill(Color.black.opacity(0.22))
            .blur(radius: 8)
            .offset(y: 3)
            .mask {
                ZStack {
                    Rectangle().padding(-BannerView.shadowPad)
                    shape.blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            .allowsHitTesting(false)
    }
}

private struct ItemRow: View {
    let item: MaskedItem
    let neverMask: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            Text(item.placeholder)
                .font(.system(size: 11, design: .monospaced))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.1)))
                .lineLimit(1)
                .fixedSize()
            Text(item.original)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Button("Never mask", action: neverMask)
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(Color.accentColor)
                .opacity(hovered ? 1 : 0)
                .accessibilityLabel("Never mask \(item.original)")
        }
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovered ? Color.primary.opacity(0.07) : .clear))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

private struct PillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.2 : 0.11)))
            .contentShape(Capsule())
    }
}

/// Liquid Glass on macOS 26, a material before that.
private struct BannerBackground: ViewModifier {
    let shape: RoundedRectangle

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
        #else
        content.background(.regularMaterial, in: shape)
        #endif
    }
}
