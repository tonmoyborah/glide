import Cocoa
import SwiftUI

// MARK: - State

final class WidgetState: ObservableObject {
    enum Mode: Equatable {
        case starting
        case listening
        case paused
        case needsAccessibility
        case problem(String)
    }

    @Published var mode: Mode = .starting
    @Published var level: Float = 0
    @Published var heard: String = ""
    @Published var flash: SlideCommand?
    @Published var flashCount = 0

    private var clearFlash: DispatchWorkItem?
    private var clearHeard: DispatchWorkItem?

    func push(level newLevel: Float) {
        // Fast attack, smooth decay.
        level = newLevel > level ? newLevel : level * 0.82 + newLevel * 0.18
    }

    func show(heard text: String) {
        let words = text.split(separator: " ")
        heard = words.suffix(6).joined(separator: " ")
        clearHeard?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.heard = "" }
        clearHeard = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
    }

    func show(command: SlideCommand) {
        flash = command
        flashCount += 1
        clearFlash?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flash = nil }
        clearFlash = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }
}

// MARK: - View

struct WidgetView: View {
    @ObservedObject var state: WidgetState

    var body: some View {
        HStack(spacing: 11) {
            indicator
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .contentTransition(.opacity)
                Text(subtitle)
                    .font(.system(size: 10.5, weight: .regular, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(width: WidgetPanel.size.width, height: WidgetPanel.size.height)
        .background(VisualEffect())
        .overlay(
            Capsule().fill(accent.opacity(state.flash == nil ? 0 : 0.28))
        )
        .overlay(
            Capsule().strokeBorder(Color.white.opacity(state.flash == nil ? 0.10 : 0.35), lineWidth: 1)
        )
        .clipShape(Capsule())
        .scaleEffect(state.flash == nil ? 1 : 1.035)
        .animation(.spring(response: 0.28, dampingFraction: 0.62), value: state.flashCount)
        .animation(.easeOut(duration: 0.35), value: state.flash)
        .animation(.easeInOut(duration: 0.2), value: state.mode)
        .environment(\.colorScheme, .dark)
    }

    private var title: String {
        if let flash = state.flash { return flash == .next ? "Next slide  →" : "←  Previous slide" }
        switch state.mode {
        case .starting: return "Starting…"
        case .listening: return "Listening"
        case .paused: return "Paused"
        case .needsAccessibility: return "Allow Accessibility"
        case .problem: return "Needs attention"
        }
    }

    private var subtitle: String {
        switch state.mode {
        case .starting: return "Getting the mic ready"
        case .listening: return state.heard.isEmpty ? "Say “next slide” or “go back”" : state.heard
        case .paused: return "Click to resume"
        case .needsAccessibility: return "Click to open Settings, then turn Glide on"
        case .problem(let message): return message
        }
    }

    private var accent: Color {
        if let flash = state.flash { return flash == .next ? Color(red: 0.25, green: 0.85, blue: 0.55) : Color(red: 0.4, green: 0.65, blue: 1.0) }
        switch state.mode {
        case .listening: return Color(red: 0.25, green: 0.85, blue: 0.55)
        case .starting: return .white.opacity(0.6)
        case .paused: return .white.opacity(0.4)
        case .needsAccessibility, .problem: return .orange
        }
    }

    @ViewBuilder private var indicator: some View {
        ZStack {
            Circle()
                .fill(accent.opacity(0.18))
                .frame(width: 30, height: 30)
            if let flash = state.flash {
                Image(systemName: flash == .next ? "arrow.right" : "arrow.left")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(accent)
                    .transition(.scale.combined(with: .opacity))
            } else if state.mode == .listening {
                LevelBars(level: state.level, color: accent)
                    .transition(.opacity)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                    .transition(.opacity)
            }
        }
        .frame(width: 30, height: 30)
    }

    private var symbol: String {
        switch state.mode {
        case .paused: return "mic.slash.fill"
        case .needsAccessibility: return "hand.raised.fill"
        case .problem: return "exclamationmark.triangle.fill"
        default: return "mic.fill"
        }
    }
}

struct LevelBars: View {
    var level: Float
    var color: Color
    private let weights: [CGFloat] = [0.55, 0.85, 1.0, 0.75, 0.5]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(weights.indices, id: \.self) { i in
                Capsule()
                    .fill(color)
                    .frame(width: 2.5, height: 3 + 11 * CGFloat(level) * weights[i])
            }
        }
        .frame(height: 16)
        .animation(.easeOut(duration: 0.09), value: level)
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active  // stay frosted even though the panel is never key
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - Panel

/// Floating, non-activating panel: clicking it never steals focus from
/// Chrome/Keynote, so key presses still land in the presentation.
final class WidgetPanel: NSPanel {
    static let size = NSSize(width: 252, height: 50)

    init(rootView: some View, onClick: @escaping () -> Void, menu: @escaping () -> NSMenu) {
        super.init(contentRect: NSRect(origin: .zero, size: WidgetPanel.size),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = false

        let container = NSView(frame: NSRect(origin: .zero, size: WidgetPanel.size))
        let host = NSHostingView(rootView: rootView)
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)

        let interaction = InteractionView(frame: container.bounds)
        interaction.autoresizingMask = [.width, .height]
        interaction.onClick = onClick
        interaction.menuProvider = menu
        container.addSubview(interaction)
        contentView = container

        setFrameAutosaveName("GlideWidget")
        if !setFrameUsingName("GlideWidget") { placeDefault() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.invalidateShadow() }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private func placeDefault() {
        guard let screen = NSScreen.main else { return }
        let f = screen.visibleFrame
        setFrameOrigin(NSPoint(x: f.maxX - WidgetPanel.size.width - 20,
                               y: f.maxY - WidgetPanel.size.height - 16))
    }
}

/// Click toggles, drag moves, right-click (or ctrl-click) opens the menu.
final class InteractionView: NSView {
    var onClick: () -> Void = {}
    var menuProvider: () -> NSMenu = { NSMenu() }

    private var mouseStart: NSPoint = .zero
    private var originStart: NSPoint = .zero
    private var dragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            NSMenu.popUpContextMenu(menuProvider(), with: event, for: self)
            return
        }
        mouseStart = NSEvent.mouseLocation
        originStart = window?.frame.origin ?? .zero
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        let now = NSEvent.mouseLocation
        let dx = now.x - mouseStart.x, dy = now.y - mouseStart.y
        if !dragging && hypot(dx, dy) < 3 { return }
        dragging = true
        window?.setFrameOrigin(NSPoint(x: originStart.x + dx, y: originStart.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return }
        if dragging {
            window?.saveFrame(usingName: "GlideWidget")
        } else {
            onClick()
        }
        dragging = false
    }

    override func rightMouseDown(with event: NSEvent) {
        NSMenu.popUpContextMenu(menuProvider(), with: event, for: self)
    }
}
