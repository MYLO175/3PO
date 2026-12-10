import SwiftUI
import AppKit
import UserNotifications
import Darwin

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
    /// A click opens 3PO on the exact Review card and its page (or just Review if it has gone), or
    /// a chat notification's exchange in the quick-ask pill; a Review notification's Dismiss button
    /// dismisses that card without bringing 3PO forward. No AI, source read or approval.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let chat = ChatAttentionRules.target(from: info)
        let target = chat == nil ? ReviewNotificationRules.target(from: info) : nil
        let opened = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        let dismissed = response.actionIdentifier == ReviewNotificationRules.dismissAction
        completionHandler()
        if dismissed, chat == nil {
            Task { @MainActor in NotificationCoordinator.shared.dismiss(target) }
            return
        }
        guard opened else { return }
        Task { @MainActor in
            if let chat { NotificationCoordinator.shared.openChat(chat) } else { NotificationCoordinator.shared.open(target) }
        }
    }
    private var appearanceObserver: NSObjectProtocol?
    /// Light, Dark or System for the whole app, set through AppKit. SwiftUI's preferredColorScheme on each
    /// window could stick after Dark, so choosing Light or System didn't always take effect.
    private func applyAppearance() {
        let value = UserDefaults.standard.string(forKey:"workspaceAppearance") ?? "system"
        let target: NSAppearance? = value == "light" ? NSAppearance(named:.aqua) : value == "dark" ? NSAppearance(named:.darkAqua) : nil
        if NSApp.appearance?.name != target?.name { NSApp.appearance = target }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        applyAppearance()
        appearanceObserver = NotificationCenter.default.addObserver(forName:UserDefaults.didChangeNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in self?.applyAppearance() }
        }
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--small-window") || arguments.contains("--dark-window") else { return }
        // SwiftUI may restore a fullscreen window after didFinishLaunching.
        // Retry after restoration and identify the dashboard without relying on
        // its title (which can be empty while fullscreen).
        for attempt in 1...4 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(attempt)) {
                guard let window = NSApp.windows.first(where: { $0.isVisible && !$0.isFloatingPanel }) else { return }
                if arguments.contains("--dark-window") { window.appearance = NSAppearance(named: .darkAqua) }
                if arguments.contains("--small-window") {
                    if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
                    else { window.setContentSize(NSSize(width: 820, height: 640)); window.center() }
                }
            }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
@main struct MissionControlApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var model:DashboardModel
    init() {
        #if DEBUG
        let evaluationDebug = true
        #else
        let evaluationDebug = false
        #endif
        switch EvaluationLaunchGuard.decision(arguments:ProcessInfo.processInfo.arguments, isDebug:evaluationDebug) {
        case .proceed: break
        case .exit(let code, let output):
            (code == 0 ? FileHandle.standardOutput : FileHandle.standardError).write(Data(output.utf8))
            Darwin.exit(code)
        }
        let dashboard=DashboardModel()
        if dashboard.storageOwnershipBlocked {
            let alert=NSAlert()
            alert.messageText="3PO is already using this storage"
            alert.informativeText="Close the other copy of 3PO before opening this one. No saved data was opened or changed."
            alert.addButton(withTitle:"Close this copy")
            alert.runModal()
            Darwin.exit(0)
        }
        // Apply the approved centre/right layout once. Retain the human's visible
        // item choices/order and every unrelated native toolbar preference.
        if !ProcessInfo.processInfo.arguments.contains(where:{$0.hasPrefix("--preview") || $0.hasPrefix("--validate") || $0.hasPrefix("--render") || $0.hasPrefix("--evaluation")}) {
            let defaults=UserDefaults.standard,key="NSToolbar Configuration mission-control.workspace.native-toolbar"
            if !defaults.bool(forKey:"workspaceToolbarCentredActionsV1"),var value=defaults.dictionary(forKey:key),let ids=value["TB Item Identifiers"] as? [String],ids.contains("assistant") {
                let trailing=ids.filter{!["sidebar","assistant","NSToolbarFlexibleSpaceItem"].contains($0)}
                value["TB Item Identifiers"]=(ids.contains("sidebar") ? ["sidebar"] : [])+["NSToolbarFlexibleSpaceItem","assistant","NSToolbarFlexibleSpaceItem"]+trailing
                defaults.set(value,forKey:key);defaults.set(true,forKey:"workspaceToolbarCentredActionsV1")
            }
            // Dashboards in the top bar (30 October): a layout saved before the item existed would hide
            // it, leaving no way to switch dashboards. Add it once, right after the sidebar button.
            if !defaults.bool(forKey:"workspaceToolbarDashboardsV1"),var value=defaults.dictionary(forKey:key),var ids=value["TB Item Identifiers"] as? [String] {
                if !ids.contains("dashboards") { ids.insert("dashboards",at:ids.firstIndex(of:"sidebar").map{$0+1} ?? 0);value["TB Item Identifiers"]=ids;defaults.set(value,forKey:key) }
                defaults.set(true,forKey:"workspaceToolbarDashboardsV1")
            }
        }
        _model=State(initialValue:dashboard)
        NotificationCoordinator.shared.attach(dashboard)
        AppShortcutBridge.model=dashboard
        // The quick-ask pill's system-wide shortcut (never in previews or checks except its own lab).
        if QuickAskController.enabled(arguments:ProcessInfo.processInfo.arguments) { DispatchQueue.main.async { QuickAskController.shared.attach(dashboard) } }
        #if DEBUG
        // This local diagnostic must not depend on a visible window mounting while the Mac is locked.
        if ProcessInfo.processInfo.arguments.contains("--render-projects") || EvaluationLaunchGuard.modes.contains(where: { mode in mode.first.map(ProcessInfo.processInfo.arguments.contains) ?? false }) {
            DispatchQueue.main.async { dashboard.start() }
        }
        if ProcessInfo.processInfo.arguments.contains("--preview-design") && ProcessInfo.processInfo.arguments.contains("--snapshot") {
            DispatchQueue.main.async { Task { await DesignPreview.render(dashboard); NSApp.terminate(nil) } }
        }
        if ProcessInfo.processInfo.arguments.contains("--preview-calendar-scroll") && ProcessInfo.processInfo.arguments.contains("--snapshot") {
            DispatchQueue.main.async { Task { await CalendarScrollPreview.render(dashboard); NSApp.terminate(nil) } }
        }
        if ProcessInfo.processInfo.arguments.contains("--preview-widget-sizes") && ProcessInfo.processInfo.arguments.contains("--sample") && ProcessInfo.processInfo.arguments.contains("--snapshot") {
            DispatchQueue.main.async { Task { await WidgetSizesPreview.render(dashboard); NSApp.terminate(nil) } }
        }
        if ProcessInfo.processInfo.arguments.contains("--preview-chat-send") && ProcessInfo.processInfo.arguments.contains("--snapshot") {
            DispatchQueue.main.async { Task { if ProcessInfo.processInfo.arguments.contains("--lab-replies") { await ChatRepliesLab.render(dashboard) } else if ProcessInfo.processInfo.arguments.contains("--lab-quick-ask") { await QuickAskLab.render(dashboard) } else { await ChatSendPreview.render(dashboard) } } }
        }
        if ProcessInfo.processInfo.arguments.contains("--preview-settings") && ProcessInfo.processInfo.arguments.contains("--lab-models") && ProcessInfo.processInfo.arguments.contains("--snapshot") {
            DispatchQueue.main.async { Task { await ChoreModelsPreview.render(dashboard) } }
        }
        if ProcessInfo.processInfo.arguments.contains("--preview-settings") && !["--lab-models","--lab-notifications","--heartbeat-history"].contains(where: ProcessInfo.processInfo.arguments.contains) && ProcessInfo.processInfo.arguments.contains("--snapshot") {
            DispatchQueue.main.async { Task { await SettingsPagesPreview.render(dashboard) } }
        }
        if ProcessInfo.processInfo.arguments.contains("--preview-settings-context") && ProcessInfo.processInfo.arguments.contains("--snapshot") {
            DispatchQueue.main.async { Task { await SettingsContextPreview.render(dashboard) } }
        }
        #endif
    }
    @AppStorage("workspaceAppearance") private var appearance = "system"
    private var selectedColorScheme: ColorScheme? {
        if ProcessInfo.processInfo.arguments.contains("--dark-window") { return .dark }
        switch appearance { case "light": return .light; case "dark": return .dark; default: return nil }
    }
    var body: some Scene {
        Window("3PO", id: ProcessInfo.processInfo.arguments.contains("--preview-chat-approval") ? "chatApprovalPreview" : ProcessInfo.processInfo.arguments.contains("--preview-review-inbox") ? "reviewInboxPreview" : ProcessInfo.processInfo.arguments.contains("--validate-review-inbox") ? "reviewInboxValidation" : ProcessInfo.processInfo.arguments.contains("--preview-life-and-plans") ? "lifePlansPreview" : ProcessInfo.processInfo.arguments.contains("--validate-commitment-reports") ? "commitmentValidation" : ProcessInfo.processInfo.arguments.contains("--validate-advice-context") ? "adviceValidation" : ProcessInfo.processInfo.arguments.contains("--preview-memory-review") ? "memoryReviewPreview" : "dashboard") {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--preview-chat-approval") {
                if ProcessInfo.processInfo.arguments.contains("--dashboard") { DashboardPreview(model:model) } else if ProcessInfo.processInfo.arguments.contains("--lab-alongside") { ChatAlongsidePreview(model:model) } else if ProcessInfo.processInfo.arguments.contains("--lab-chat-instructions") { ChatInstructionsPreview(model:model) } else { ChatApprovalPreview(model:model) }
            } else if ProcessInfo.processInfo.arguments.contains("--preview-calendar-drag") {
                CalendarDragPreview(model:model)
            } else if ProcessInfo.processInfo.arguments.contains("--preview-calendar-scroll") {
                CalendarScrollPreview(model:model)
            } else if ProcessInfo.processInfo.arguments.contains("--preview-design") {
                DesignPreview(model:model)
            } else if ProcessInfo.processInfo.arguments.contains("--preview-widget-sizes") {
                WidgetSizesPreview(model:model)
            } else if ProcessInfo.processInfo.arguments.contains("--preview-chat-send") {
                // --snapshot draws its own window; one chat at a time keeps the run like the real app.
                if ProcessInfo.processInfo.arguments.contains("--snapshot") { Text("Rendering the chat-send preview…").padding() } else if ProcessInfo.processInfo.arguments.contains("--lab-replies") { ChatRepliesLab(model:model) } else { ChatSendPreview(model:model) }
            } else if ProcessInfo.processInfo.arguments.contains("--preview-review-inbox") {
                if ProcessInfo.processInfo.arguments.contains("--heartbeat-progress-preview") {HeartbeatProgressPreviewScreen(model:model)}
                else if ProcessInfo.processInfo.arguments.contains("--workspace-colours-preview") {WorkspaceThemePreview()}
                else if ProcessInfo.processInfo.arguments.contains("--lab-motion") {MotionLabPreview(model:model).preferredColorScheme(selectedColorScheme)}
                else {ReviewInboxPreview(model:model).preferredColorScheme(selectedColorScheme)}
            } else if ProcessInfo.processInfo.arguments.contains("--preview-life-and-plans") {
                LifeAndPlanPreview(model:model)
            } else if ProcessInfo.processInfo.arguments.contains("--preview-settings") {
                if ProcessInfo.processInfo.arguments.contains("--heartbeat-history") {BackgroundActivityView(model:model).preferredColorScheme(selectedColorScheme)}
                else if ProcessInfo.processInfo.arguments.contains("--lab-models") {ChoreModelsPreview(model:model).preferredColorScheme(selectedColorScheme)}
                else if ProcessInfo.processInfo.arguments.contains("--lab-notifications") {NotificationsLabPreview(model:model).preferredColorScheme(selectedColorScheme)}
                else if ProcessInfo.processInfo.arguments.contains("--snapshot") {Text("Rendering the Settings pages…").padding()}
                else {SettingsPagesPreview(model:model).preferredColorScheme(selectedColorScheme)}
            } else if ProcessInfo.processInfo.arguments.contains("--preview-settings-context") {
                SettingsContextPreview(model:model).preferredColorScheme(selectedColorScheme)
            } else if ProcessInfo.processInfo.arguments.contains("--preview-memory-review") {
                MemoryReviewPreview(model:model)
            } else if ProcessInfo.processInfo.arguments.contains("--preview-memory-inspection") {
                MemoryInspectionPreview(model:model)
            } else if ProcessInfo.processInfo.arguments.contains("--preview-images") {
                ChatImageInteractivePreview(model:model)
            } else if ProcessInfo.processInfo.arguments.contains("--preview-projects") {
                LifeProjectInteractivePreview(model:model)
            } else if ProcessInfo.processInfo.arguments.contains("--preview-source-timeline") {
                SourceTimelinePreview(model:model)
            } else if ProcessInfo.processInfo.arguments.contains("--render-projects") || ProcessInfo.processInfo.arguments.contains("--validate-review-inbox") || ProcessInfo.processInfo.arguments.contains("--validate-commitment-reports") || ProcessInfo.processInfo.arguments.contains("--validate-advice-context") || ProcessInfo.processInfo.arguments.contains("--validate-native-memory") || ProcessInfo.processInfo.arguments.contains("--validate-memory-inspection") || ProcessInfo.processInfo.arguments.contains("--validate-source-timeline") || ProcessInfo.processInfo.arguments.contains("--validate-native-capabilities") || ProcessInfo.processInfo.arguments.contains("--validate-native-editors") {
                Text("Running disposable validation…").padding().task {model.start()}
            } else { WorkspaceView(model:model) }
            #else
            WorkspaceView(model:model)
            #endif
        }.defaultSize(width: ProcessInfo.processInfo.arguments.contains("--small-window") ? 820 : 1200, height: ProcessInfo.processInfo.arguments.contains("--small-window") ? 640 : 780)
        .windowToolbarStyle(.unified(showsTitle:false))
        .commands {
            WorkspaceCommands(model:model)
            HelpCommands()
            NotificationWindowCommands()
            #if DEBUG
            CommandGroup(after: .help) {
                Menu("Developer checks") {
                Button("Run disposable Calendar check") { model.validateCalendarIntegration() }
                Button("Invalidate today's test briefing") { model.briefings.invalidateToday(model) }
                Button("Check proactive suggestions (fictional)") { model.validateProactivePrompt() }.keyboardShortcut("p",modifiers:[.command,.option,.shift])
                Button("Check Mail search folders") { model.validateMailFolders() }.keyboardShortcut("m",modifiers:[.command,.option,.shift])
                Button("Run disposable editor check") { let current = model; Task { guard !current.writing else { return }; current.writing = true; defer { current.writing = false; current.refresh(retryMail:false) }; do { current.validationReport = try await current.eventKit.validateNativeEditors() } catch { current.validationReport = error.localizedDescription } } }
                Button("Run disposable action check") { let current = model; Task { guard !current.writing else { return }; current.writing = true; defer { current.writing = false }; do { current.validationReport = try await current.eventKit.validateDisposableActions() } catch { current.validationReport = error.localizedDescription } } }
                Button("Check memory learning (fictional)") { model.validateMemoryLearning() }
                Button("Check life notebook intelligence (fictional)") { model.validateLifeNotebook() }
                Button("Preview compact dashboard") { if let window = NSApp.windows.first(where:{ $0.isVisible && !$0.isFloatingPanel }) { window.setContentSize(NSSize(width:820,height:640)); window.center() } }
                Button("Restore dashboard window size") { if let window = NSApp.windows.first(where:{ $0.isVisible && !$0.isFloatingPanel }) { window.setContentSize(NSSize(width:1200,height:780)); window.center() } }
                Button("Check email triage (fictional)") { let current = model; Task { do { current.validationReport = try await current.emailSummaries.validateTriage(current) } catch { current.validationReport = error.localizedDescription } } }
                Button("Clean assistant action fixtures") { let current = model; Task { do { current.validationReport = try await current.assistantActions.cleanupFixtures(current) } catch { current.validationReport = error.localizedDescription } } }
                }
            }
            #endif
        }
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            Image(nsImage: MenuBarIcon.image)
                .accessibilityLabel("3PO")
        }
        Settings { SettingsView(model: model) }
        Window("3PO Help",id:"help") {
            PAHelpView(model:model)
        }.defaultSize(width:760,height:650)
    }
}
struct HelpCommands:Commands {
    @Environment(\.openWindow) private var openWindow
    var body:some Commands {
        CommandGroup(replacing:.help) {
            Button("3PO Help") { openWindow(id:"help") }.keyboardShortcut("?",modifiers:[.command,.shift])
        }
    }
}
/// Opens the quick-ask pill; the menu shows the shortcut chosen in Settings → General.
struct QuickAskMenuButton: View {
    @AppStorage(QuickAskShortcut.key) private var saved = QuickAskShortcut.standard.rawValue
    var body: some View {
        let shortcut = QuickAskShortcut(rawValue: saved) ?? .standard
        Button(shortcut == .off ? "Quick ask" : "Quick ask (\(shortcut.label))") { QuickAskController.shared.show() }
    }
}
struct MenuContent: View {
    var model: DashboardModel
    @Environment(\.openWindow) var openWindow
    var body: some View {
        Button("Open dashboard") { NSApp.activate(ignoringOtherApps: true); openWindow(id: "dashboard") }
        QuickAskMenuButton()
        Button("Run heartbeat") { model.heartbeat.check(model,manual:true) }.disabled(model.heartbeat.manualCheckBlockReason(model) != nil).help(model.heartbeat.manualCheckHelp(model))
        Button("Refresh sources only") { model.refresh() }.help("Update cached sources without AI")
        SettingsLink { Text("Settings…") }
        Divider()
        Button("Quit 3PO") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
