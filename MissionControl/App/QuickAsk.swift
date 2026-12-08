import AppKit
import SwiftUI
import Carbon.HIToolbox

/// The quick-ask pill: a keyboard shortcut from any app opens a small floating message box that is
/// 3PO's ordinary chat. A message sent there is the human's own request, exactly as if typed in the
/// dashboard, so it goes through the same send, checks, approvals, receipts and Undo.
/// The app in front stays in front; the pill takes the keyboard without activating 3PO.
@MainActor @Observable final class QuickAskController {
    static let shared = QuickAskController()
    /// Messages written after this moment show in the pill.
    private(set) var since = Date()
    /// Why the chosen shortcut couldn't be set up (for example, another app already uses it).
    private(set) var shortcutProblem: String?
    @ObservationIgnored private weak var model: DashboardModel?
    @ObservationIgnored private var panel: QuickAskPanel?
    @ObservationIgnored private var hiddenAt: Date?
    @ObservationIgnored private var hotKey: EventHotKeyRef?
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private var defaultsObserver: NSObjectProtocol?
    @ObservationIgnored private var registered: QuickAskShortcut?
    /// Watches for clicks in other apps while the pill is open. 3PO never becomes the active app,
    /// so macOS doesn't reliably tell the pill it lost the keyboard; a click elsewhere is the signal.
    /// Mouse monitors need no Accessibility permission and never see what is typed.
    @ObservationIgnored private var clickMonitor: Any?
    @ObservationIgnored private var activationObserver: NSObjectProtocol?

    /// Ordinary launches only; previews and checks never take a system-wide shortcut, except the
    /// quick-ask lab, which exists to try it.
    static func enabled(arguments: [String]) -> Bool {
        if arguments.contains("--lab-quick-ask") { return !arguments.contains("--snapshot") }
        return !arguments.contains(where: { $0.hasPrefix("--preview") || $0.hasPrefix("--validate") || $0.hasPrefix("--render") || $0.hasPrefix("--evaluation") })
    }

    func attach(_ model: DashboardModel) {
        self.model = model
        applyShortcut()
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyShortcut() }
        }
    }

    var shortcut: QuickAskShortcut { QuickAskShortcut.saved(.standard) }

    /// Registers the saved shortcut, or removes it when it is Off. Needs no Accessibility permission.
    func applyShortcut() {
        let wanted = shortcut
        guard wanted != registered || (hotKey == nil && wanted != .off) else { return }
        if let hotKey { UnregisterEventHotKey(hotKey); self.hotKey = nil }
        registered = wanted
        guard let modifiers = wanted.carbonModifiers else { shortcutProblem = nil; return }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { QuickAskController.shared.toggle() } }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(QuickAskShortcut.spaceKeyCode, modifiers, EventHotKeyID(signature: OSType(0x3350_4F51), id: 1), GetApplicationEventTarget(), 0, &reference)
        hotKey = status == noErr ? reference : nil
        shortcutProblem = status == noErr ? nil : "\(wanted.label) is already used by another app. Choose another shortcut."
    }

    var visible: Bool { panel?.isVisible == true }

    /// The shortcut opens the pill, and pressing it again while the pill shows closes it.
    func toggle() {
        if panel?.isVisible == true { hide() } else { show() }
    }

    /// `start` shows the messages from that moment, as a chat notification's click does for the
    /// exchange it is about. False when the pill isn't set up (previews, a validation run).
    @discardableResult func show(since start: Date? = nil) -> Bool {
        guard let model, !model.storageOwnershipBlocked else { return false }
        let now = Date()
        since = start ?? QuickAskRules.since(previous: since, hiddenAt: hiddenAt, now: now)
        let panel = self.panel ?? makePanel(model)
        if !panel.isVisible {
            let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                panel.setFrameOrigin(QuickAskRules.origin(visible: visible, size: panel.frame.size))
            }
        }
        panel.makeKeyAndOrderFront(nil)
        watchForClicksElsewhere()
        NotificationCoordinator.shared.quickAskShown()
        return true
    }

    func hide() {
        stopWatching()
        // Ordering out can make the panel resign the keyboard, which asks to hide again.
        guard let panel, panel.isVisible, !hiding else { return }
        hiding = true; defer { hiding = false }
        panel.orderOut(nil)
        hiddenAt = .now
        // A question left unanswered here would otherwise go unnoticed (8 December).
        NotificationCoordinator.shared.quickAskHidden(since: since)
    }
    @ObservationIgnored private var hiding = false

    /// A click elsewhere (another app, the desktop, the menu bar) or another app coming forward
    /// hides the pill, unless its own reply is still arriving.
    private func watchForClicksElsewhere() {
        if clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.clickedElsewhere() } }
            }
        }
        if activationObserver == nil {
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
                MainActor.assumeIsolated { self?.clickedElsewhere() }
            }
        }
    }
    private func stopWatching() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
    }
    func clickedElsewhere() {
        guard let panel, panel.isVisible, panel.attachedSheet == nil, panel.hidesOnResign() else { return }
        hide()
    }

    /// Clears the pill; the messages stay in 3PO's chat.
    func startOver() { since = .now }

    /// Shows the dashboard on the chat, where the same conversation continues.
    func openInDashboard() {
        hide()
        AppShortcutBridge.showWindow()
        model?.openAssistantComposer()
    }

    #if DEBUG
    /// The quick-ask lab's off-screen panel, with the area it may move within.
    @ObservationIgnored private var labVisible: CGRect?
    func adoptForLab(_ panel: QuickAskPanel, visible: CGRect) { self.panel = panel; labVisible = visible }
    #endif

    /// The SwiftUI content reports its height; the panel follows it, keeping its top edge still.
    func contentHeightChanged(_ measured: CGFloat) {
        let height = QuickAskRules.panelHeight(measured)
        guard let panel, height > 0, panel.frame.height != height else { return }
        var visible = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? panel.frame
        #if DEBUG
        if let labVisible { visible = labVisible }
        #endif
        panel.setFrame(QuickAskRules.resized(panel.frame, height: height, visible: visible), display: true)
        panel.invalidateShadow()
    }

    private func makePanel(_ model: DashboardModel) -> QuickAskPanel {
        let panel = QuickAskPanel(contentRect: NSRect(x: 0, y: 0, width: QuickAskRules.width, height: 64))
        let hosting = NSHostingView(rootView: QuickAskView(model: model, controller: self))
        hosting.sizingOptions = []
        panel.contentView = hosting
        panel.hidesOnResign = { [weak self, weak model] in
            guard let self, let model else { return true }
            let assistant = model.assistant
            let reply = assistant.feed?.turns.first(where: { $0.id == assistant.requestTurnID })?.created
            return QuickAskRules.hidesOnClickAway(busy: assistant.busy, replyCreated: reply, since: self.since)
        }
        panel.hidden = { [weak self] in self?.hide() }
        self.panel = panel
        return panel
    }
}

/// A borderless floating panel that takes the keyboard without making 3PO the active app.
final class QuickAskPanel: NSPanel {
    var hidesOnResign: () -> Bool = { true }
    var hidden: () -> Void = {}
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        animationBehavior = .utilityWindow
        setAccessibilityLabel("Quick ask 3PO")
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// 3PO isn't the active app while the pill is open, so its Edit menu may not see these keys.
    /// Send them straight to the message box: paste (text or images), copy, cut, select all, undo.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), !flags.contains(.control), !flags.contains(.option) else { return super.performKeyEquivalent(with: event) }
        let shift = flags.contains(.shift)
        let action: Selector?
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "v" where !shift: action = #selector(NSText.paste(_:))
        case "c" where !shift: action = #selector(NSText.copy(_:))
        case "x" where !shift: action = #selector(NSText.cut(_:))
        case "a" where !shift: action = #selector(NSText.selectAll(_:))
        case "z": action = shift ? Selector(("redo:")) : Selector(("undo:"))
        default: action = nil
        }
        if let action, NSApp.sendAction(action, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func resignKey() {
        super.resignKey()
        // A sheet (an image preview) or menu opened from the pill keeps it.
        guard attachedSheet == nil, isVisible, hidesOnResign() else { return }
        hidden()
    }
    override func cancelOperation(_ sender: Any?) { hidden() }
    /// Escape always closes the pill. In the message box it first stops dictation, if listening.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           !(firstResponder is PAComposerTextView) {
            hidden(); return
        }
        super.sendEvent(event)
    }
}

/// The pill's content: the real chat panel in its quick layout, on a frosted rounded surface.
struct QuickAskView: View {
    @Bindable var model: DashboardModel
    var controller: QuickAskController
    @AppStorage("workspaceTheme") private var theme = "warm"
    @AppStorage("workspaceAccent") private var accent = "sage"
    @AppStorage("workspaceColorOverrides") private var colorOverrides = "{}"
    @Environment(\.colorScheme) private var scheme
    private var palette: WorkspacePalette { .resolved(raw: colorOverrides, mode: scheme == .dark ? "dark" : "light", theme: theme, accent: accent) }
    private var hasMessages: Bool {
        (model.assistant.feed?.turns ?? []).contains { QuickAskRules.shows(created: $0.created, since: controller.since) }
    }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: hasMessages ? 24 : 27, style: .continuous)
        VStack(spacing: 0) {
            if hasMessages {
                HStack(spacing: 10) {
                    Text(model.assistant.displayName).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear", systemImage: "eraser") { controller.startOver() }
                        .help("Clear the pill. The messages stay in 3PO’s chat.")
                        .disabled(model.assistant.busy)
                    Button("Open in 3PO", systemImage: "arrow.up.forward.app") { controller.openInDashboard() }
                        .help("Continue this chat in the 3PO window")
                }
                .buttonStyle(.plain).labelStyle(.titleAndIcon).font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 2)
            }
            AssistantPanel(model: model, assistant: model.assistant, readingMode: .constant(false), supportsReadingMode: false, widgetID: QuickAskRules.widgetID,
                           quickAsk: QuickAskSession(since: controller.since, dismiss: { controller.hide() }))
        }
        .frame(width: QuickAskRules.width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controller.contentHeightChanged($0) }
        .background { QuickAskBackdrop(shape: shape, palette: palette, dark: scheme == .dark) }
        .clipShape(shape)
        .frame(maxHeight: .infinity, alignment: .top)
        .tint(palette[.accent]).foregroundStyle(palette[.text])
        .environment(\.workspacePalette, palette)
    }
}

/// Frosted glass that blurs what is behind the window, tinted with the workspace colours.
private struct QuickAskBackdrop: View {
    var shape: RoundedRectangle
    var palette: WorkspacePalette
    var dark: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        if reduceTransparency { shape.fill(palette[.widget]) } else {
            ZStack {
                BehindWindowBlur()
                shape.fill(palette[.widget].mix(with: dark ? Color(white: 0.1) : .white, by: dark ? 0.45 : 0.35).opacity(dark ? 0.72 : 0.6))
                shape.fill(LinearGradient(colors: [.white.opacity(dark ? 0.07 : 0.3), .white.opacity(0)], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.3)))
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(dark ? 0.12 : 0.5), lineWidth: 0.5))
        }
    }
}

private struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow; view.blendingMode = .behindWindow; view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// What the chat panel needs to know when it is the quick-ask pill.
struct QuickAskSession {
    var since: Date
    var dismiss: () -> Void
}
