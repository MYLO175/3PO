#if DEBUG
import SwiftUI

/// Fictional, source-free look at the 30 October design: the swirl orb in every state, a simulated
/// heartbeat, glass or solid widgets over the glow, and the real Settings → Appearance controls.
/// Preferences live in a throwaway suite, so the installed app's look is untouched.
struct DesignPreview: View {
    var model: DashboardModel
    @State private var suite: String = {
        let name = "threepo-design-preview-" + UUID().uuidString
        var colours = WorkspaceColorOverrides(); colours.profiles = WorkspaceColorTheme.threePO.profiles
        UserDefaults(suiteName: name)?.set(colours.encoded, forKey: "workspaceColorOverrides")
        return name
    }()
    var body: some View {
        DesignPreviewContent(model: model)
            .defaultAppStorage(UserDefaults(suiteName: suite)!)
            .onDisappear { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }
}

extension DesignPreview {
    /// `--preview-design --snapshot`: still orb rows for three themes in both modes (ImageRenderer),
    /// and the whole preview window offscreen, written to /tmp. Motion is held so frames are repeatable.
    @MainActor static func render(_ model: DashboardModel) async {
        let moods: [VoiceBars.Mood] = [.ready, .thinking, .working(0.55), .done, .attention]
        for (name, preset) in [("3po", WorkspaceColorTheme.threePO), ("ocean", .ocean), ("nebula", .nebula)] {
            for mode in ["light", "dark"] {
                var overrides = WorkspaceColorOverrides(); overrides.profiles = preset.profiles
                let palette = WorkspacePalette.resolved(raw: overrides.encoded, mode: mode, theme: "warm", accent: "sage")
                let row = HStack(spacing: 24) {
                    ForEach(Array(moods.enumerated()), id: \.offset) { _, mood in VoiceBars(mood: mood, accent: palette[.accent], height: 80, reduceMotion: true).frame(width: 120, height: 120) }
                }.padding(30).background(palette[.canvas])
                let renderer = ImageRenderer(content: row); renderer.scale = 2
                if let image = renderer.cgImage { write(NSBitmapImageRep(cgImage: image), "orbs-\(name)-\(mode)") }
            }
        }
        for mode in ["light", "dark"] {
            let suite = "threepo-design-snapshot-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
            var colours = WorkspaceColorOverrides(); colours.profiles = WorkspaceColorTheme.threePO.profiles
            defaults.set(colours.encoded, forKey: "workspaceColorOverrides"); defaults.set(mode, forKey: "workspaceAppearance"); defaults.set(WorkspaceMotion.reduced.rawValue, forKey: WorkspaceStyleKey.motion)
            let hosting = NSHostingView(rootView: DesignPreviewContent(model: model).defaultAppStorage(defaults))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = hosting
            window.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
            window.orderFront(nil)
            try? await Task.sleep(for: .milliseconds(900))
            hosting.layoutSubtreeIfNeeded(); hosting.displayIfNeeded()
            if let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) { hosting.cacheDisplay(in: hosting.bounds, to: bitmap); write(bitmap, "window-\(mode)") }
            window.close()
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        await renderPills()
        await traceBars()
    }
    /// The moving bars as Core Animation shows them: each mood's bar heights, sampled from the
    /// presentation layers for a second, written as text (a still image cannot show motion).
    @MainActor private static func traceBars() async {
        let view = VoiceBarsLayerView(frame: NSRect(x: 0, y: 0, width: 40, height: 20))
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 40, height: 20), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = view; window.orderFront(nil)
        var lines = ["Voice bar heights (points, of 17) every 0.12 s, then opacity; positions are x,y of each bar's centre."]
        let moods: [(String, VoiceBars.Mood)] = [("ready", .ready), ("thinking", .thinking), ("heartbeat 0.5", .working(0.5)), ("done", .done), ("attention", .attention)]
        for (name, mood) in moods {
            view.show(mood: mood, colour: SIMD3(0.35, 0.55, 0.45), metrics: .init(height: 17))
            try? await Task.sleep(for: .milliseconds(500))
            let centres = view.presentedBars.map { String(format: "%.1f,%.1f", $0.frame.midX, $0.frame.midY) }.joined(separator: " ")
            lines.append("\(name): centres \(centres)")
            for _ in 0..<9 {
                let bars = view.presentedBars
                lines.append("  " + bars.map { String(format: "%5.1f", $0.frame.height) }.joined(separator: " ") + "   " + bars.map { String(format: "%.2f", $0.opacity) }.joined(separator: " "))
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        window.close()
        try? lines.joined(separator: "\n").write(to: EvaluationOutput.url("/tmp/missioncontrol-design-bars-trace.txt"), atomically: true, encoding: .utf8)
    }
    /// The pill at rest, working, done and needing you, on the toolbar colour, for both modes.
    @MainActor private static func renderPills() async {
        for mode in ["light", "dark"] {
            var colours = WorkspaceColorOverrides(); colours.profiles = WorkspaceColorTheme.threePO.profiles
            let palette = WorkspacePalette.resolved(raw: colours.encoded, mode: mode, theme: "warm", accent: "sage")
            let registration = "design-preview", attention = AIActivityStore()
            attention.upsert(AIActivityRecord(id: "review:preview", registration: registration, kind: .review, state: .needsAnswer, title: "Dentist", message: "Is this the right dentist?"))
            let done = AIActivityFeedback(registration: registration, message: "Reminder created", date: .now)
            let working = AIActivityRecord(id: "heartbeat:preview", registration: registration, kind: .heartbeat, state: .running, title: "Heartbeat", message: "Email review", progress: 0.4)
            let sheet = VStack(spacing: 14) {
                AIActivityPill(store: AIActivityStore(), registration: registration, palette: palette, openChat: {}, openDestination: { _ in })
                AIActivityPill(store: AIActivityStore(), registration: registration, current: working, palette: palette, openChat: {}, openDestination: { _ in })
                AIActivityPill(store: AIActivityStore(), registration: registration, feedback: done, palette: palette, openChat: {}, openDestination: { _ in })
                AIActivityPill(store: attention, registration: registration, palette: palette, openChat: {}, openDestination: { _ in })
            }.padding(.horizontal, 30).padding(.vertical, 14).background(palette[.sidebar])
            let suite = "threepo-design-pills-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
            defaults.set(WorkspaceMotion.reduced.rawValue, forKey: WorkspaceStyleKey.motion)
            let hosting = NSHostingView(rootView: sheet.defaultAppStorage(defaults))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 228), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = hosting
            window.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
            window.orderFront(nil)
            try? await Task.sleep(for: .milliseconds(600))
            hosting.layoutSubtreeIfNeeded(); hosting.displayIfNeeded()
            if let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) { hosting.cacheDisplay(in: hosting.bounds, to: bitmap); write(bitmap, "pills-\(mode)") }
            window.close()
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
    }
    private static func write(_ bitmap: NSBitmapImageRep, _ name: String) {
        try? bitmap.representation(using: .png, properties: [:])?.write(to: EvaluationOutput.url("/tmp/missioncontrol-design-" + name + ".png"), options: .atomic)
    }
}

private struct DesignPreviewContent: View {
    var model: DashboardModel
    @State private var calendar = WidgetConfiguration(calendarMode: "day")
    @State private var reminders = WidgetConfiguration()
    @AppStorage("workspaceColorOverrides") private var colours = "{}"
    @AppStorage("workspaceAppearance") private var appearance = "system"
    @AppStorage(WorkspaceStyleKey.motion) private var motion = WorkspaceMotion.full.rawValue
    @Environment(\.colorScheme) private var systemScheme
    @State private var mood: VoiceBars.Mood = .ready
    @State private var run: Task<Void, Never>?
    @State private var store = AIActivityStore()
    @State private var feedbackDate = Date.now
    @State private var feedbackMessage = "Reminder created"
    private let registration = "design-preview"
    private var scheme: ColorScheme { appearance == "dark" ? .dark : appearance == "light" ? .light : systemScheme }
    private var palette: WorkspacePalette { .resolved(raw: colours, mode: scheme == .dark ? "dark" : "light", theme: "warm", accent: "sage") }
    private var reduced: Bool { motion == WorkspaceMotion.reduced.rawValue }
    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                WorkspaceBackdropView(palette: palette)
                widgets.padding(16)
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 22, style: .continuous))
            .background(palette[.sidebar])
            .environment(\.workspacePalette, palette)
            .foregroundStyle(palette[.text]).tint(palette[.accent])
            Divider()
            Form {
                Section("Try the pill") {
                    HStack(spacing: 18) {
                        VoiceBars(mood: mood, accent: palette[.accent], height: 80, reduceMotion: reduced).frame(width: 120, height: 120)
                        VStack(alignment: .leading, spacing: 8) {
                            Button("Ready") { set(.ready) }
                            Button("Thinking") { set(.thinking) }
                            Button("Run heartbeat") { runHeartbeat() }
                            Button("Done") { set(.done) }
                            Button("Needs you") { set(.attention) }
                        }.buttonStyle(.borderless)
                    }.padding(.vertical, 6)
                    Text("The pill, Calendar and Reminders are the real ones, fed made-up data. Reminders are look-only here.").font(.caption).foregroundStyle(.secondary)
                }
                AppearanceSettings()
            }
            .formStyle(.grouped).frame(width: 440)
        }
        .background(palette[.sidebar])
        .toolbar {
            ToolbarItem(placement: .principal) {
                AIActivityPill(store: store, registration: registration, current: current, feedback: feedback, palette: palette,
                               openChat: {}, openDestination: { _ in }, busy: mood == .thinking)
                    .frame(height: WorkspaceChrome.toolbarItemHeight, alignment: .center)
            }.sharedBackgroundVisibility(.hidden)
        }
        .toolbarBackground(palette[.sidebar], for: .windowToolbar)
        .toolbarBackground(.visible, for: .windowToolbar)
        .frame(minWidth: 1240, minHeight: 800)
        .onAppear { DesignFixtures.seedReminders(model, writable: false); if let start = Self.startingMood { set(start) } }
        .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
    }
    /// `--preview-design --pill-mood ready|thinking|heartbeat|done|attention`: open holding one mood,
    /// so each can be measured on its own.
    private static var startingMood: VoiceBars.Mood? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--pill-mood"), index + 1 < arguments.count else { return nil }
        return ["ready": .ready, "thinking": .thinking, "heartbeat": .working(0.5), "done": .done, "attention": .attention][arguments[index + 1]]
    }
    private var current: AIActivityRecord? {
        guard case .working(let progress) = mood else { return nil }
        let stage = ["Context", "Your feedback", "Email review", "Memory & organisation", "Suggestions & drafts", "Today’s brief"][min(5, Int((progress ?? 0) * 6))]
        return AIActivityRecord(id: "heartbeat:preview", registration: registration, kind: .heartbeat, state: .running, title: "Heartbeat", message: stage, progress: progress)
    }
    private var feedback: AIActivityFeedback? { mood == .done ? AIActivityFeedback(registration: registration, message: feedbackMessage, date: feedbackDate) : nil }
    private var widgets: some View {
        Grid(horizontalSpacing: 14, verticalSpacing: 14) {
            GridRow {
                card {
                    WidgetHeadline(text: "Good morning.", size: 30)
                    Text("A light day. Design studio is at 10:00 in Room 2.14, and your tutor asked everyone to bring printed drafts. Lunch with Alex is at 13:00. The parcel needs collecting from the post office before 17:30. Your essay draft is due on Monday, and Saturday morning is free if you want to start it then.")
                        .font(.system(size: 14)).lineSpacing(5)
                }
                tile { CalendarWidgetView(model: model, configuration: $calendar, previewSnapshot: DesignFixtures.events) }
            }
            GridRow {
                // Writable-looking but look-only: a click here never reaches Reminders.
                tile { DashboardView(model: model, widgetConfiguration: $reminders).remindersPanel.allowsHitTesting(false) }
                card {
                    HStack { Spacer(); Text("What’s left for today?").padding(.horizontal, 12).padding(.vertical, 7).background(palette[.userBubble], in: RoundedRectangle(cornerRadius: 14)) }
                    Text("Design studio at 10:00, lunch with Alex at 13:00, and the parcel before 17:30.")
                }
            }
        }
    }
    private func tile(@ViewBuilder content: () -> some View) -> some View {
        content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.inWorkspaceTile, true).workspaceSurface(palette)
    }
    private func card(@ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) { content(); Spacer(minLength: 0) }
            .font(.system(size: 13))
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .workspaceSurface(palette)
    }
    private func set(_ next: VoiceBars.Mood) {
        run?.cancel()
        store = AIActivityStore()
        if next == .attention {
            store.upsert(AIActivityRecord(id: "review:preview", registration: registration, kind: .review, state: .needsAnswer, title: "Dentist", message: "Is this the right dentist?"))
        }
        if next == .done { feedbackMessage = "Reminder created"; feedbackDate = .now }
        mood = next
    }
    /// Six stages like a real heartbeat, then success for six seconds, then Ready.
    private func runHeartbeat() {
        run?.cancel(); store = AIActivityStore()
        run = Task {
            for stage in 0...6 {
                mood = .working(Double(stage) / 6)
                try? await Task.sleep(for: .seconds(1.3))
                if Task.isCancelled { return }
            }
            feedbackMessage = "Heartbeat finished"; feedbackDate = .now; mood = .done
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { mood = .ready }
        }
    }
}
/// Made-up events and reminders for the design previews.
enum DesignFixtures {
    /// Today's made-up events, from a morning run to evening reading.
    static func events(_ range: DateInterval) -> CalendarSnapshot {
        let calendar = Calendar.current, source = SourceOption(id: "design-preview", title: "Fictional", account: "Preview", writable: false)
        var events: [AgendaEvent] = []
        var day = calendar.startOfDay(for: range.start)
        // `--evening`: today's events are all over, so the Day view shows its Tomorrow strip.
        let evening = ProcessInfo.processInfo.arguments.contains("--evening"), today = calendar.startOfDay(for: .now)
        while day < range.end {
            let offset = calendar.dateComponents([.day], from: today, to: day).day ?? 0
            if evening, offset == 0 {
                for (back, title) in [(6.0, "Morning run"), (4.0, "Design studio"), (2.0, "Gym")] {
                    let start = max(today, Date.now.addingTimeInterval(-back * 3600))
                    events.append(AgendaEvent(id: "design-\(title)-\(start.timeIntervalSince1970)", calendarID: source.id, title: title, start: start, end: start.addingTimeInterval(2400), allDay: false, location: "", sourceLabel: source.title))
                }
                day = calendar.date(byAdding: .day, value: 1, to: day)!; continue
            }
            for (hour, minute, length, title, place) in [(8, 0, 45, "Morning run", "Park loop"), (10, 0, 120, "Design studio", "Room 2.14"), (13, 0, 60, "Lunch with Alex", "Café by the library"),
                                                         (15, 30, 60, "Gym", "Sports centre"), (17, 0, 30, "Tutor call", ""), (18, 0, 60, "Seminar reading", "At home")] where !(offset == 2 && ["Gym", "Tutor call"].contains(title)) && !(offset == 3) {
                let start = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
                events.append(AgendaEvent(id: "design-\(title)-\(start.timeIntervalSince1970)", calendarID: source.id, title: title, start: start, end: start.addingTimeInterval(Double(length) * 60), allDay: false, location: place, sourceLabel: source.title))
            }
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return CalendarSnapshot(sources: [source], events: events)
    }
    /// Made-up reminders due today, tomorrow, later and never.
    @MainActor static func seedReminders(_ model: DashboardModel, writable: Bool = true) {
        let calendar = Calendar.current, list = SourceOption(id: "design-reminders", title: "Personal", account: "Preview", writable: writable)
        func item(_ title: String, _ due: Date?, _ hasTime: Bool) -> TaskItem { TaskItem(id: "design-" + title, listID: list.id, title: title, due: due, hasTime: hasTime, sourceLabel: list.title, writable: writable, recurring: false) }
        model.reminderData = ReminderSnapshot(sources: [list], reminders: [
            item("Collect parcel", calendar.date(bySettingHour: 17, minute: 30, second: 0, of: .now), true),
            item("Email tutor about the essay", calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: .now)), false),
            item("Return library books", calendar.date(byAdding: .day, value: 4, to: calendar.startOfDay(for: .now)), false),
            item("Buy printer paper", nil, false)
        ])
    }
}

/// `--preview-chat-approval --dashboard --sample`: the real dashboard window with made-up pages (Today,
/// Planning, Assistant). Only widgets that show the in-memory model or fixtures are placed; sample mode
/// blocks reminder completion, and the chat holds the fictional approval card.
struct DashboardPreview: View {
    @Bindable var model: DashboardModel
    @State private var seeded = false
    init(model: DashboardModel) {
        self.model = model
        // Set up before the first frame, so the default pages (Mail and others) never mount.
        let store = model.workspace, original = store.state.pages.map(\.id)
        guard !store.state.pages.contains(where: { $0.title == "Planning" && $0.widgets.count == 1 }) else { return }
        DesignFixtures.seedReminders(model)
        store.addPage("Today", symbol: "sun.max")
        for kind in [WidgetKind.calendar, .reminders, .conversation, .clock] { store.addWidget(kind) }
        store.addPage("Planning", symbol: "calendar")
        store.addWidget(.calendar)
        if var week = store.selected.widgets.first { week.configuration.calendarMode = "week"; store.update(week) }
        store.addPage("Assistant", symbol: "sparkles")
        store.addWidget(.conversation)
        for id in original { store.removePage(id) }
        if let today = store.state.pages.first?.id { store.select(today) }
    }
    var body: some View {
        WorkspaceView(model: model)
            .environment(\.calendarPreviewSnapshot, DesignFixtures.events)
            .task {
                guard !seeded else { return }; seeded = true
                do { model.assistant.seedChatApprovalPreview(try await ReviewInboxEvaluation.chatApprovalFixture(model)) }
                catch { model.assistant.error = error.localizedDescription }
            }
    }
}
#endif
