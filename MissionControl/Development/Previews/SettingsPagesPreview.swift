#if DEBUG
import SwiftUI
import AppKit

/// `--preview-settings` (16 November Settings tidy): the real Settings window with fictional
/// calendars, reminder lists and mail accounts, so Sources shows its menus, and a fictional
/// account with context pages for Memory (the disposable in-memory store, as in
/// SettingsContextPreview). Sources, helpers and AI never start; choices are saved only in the
/// preview copy's own preferences.
/// `--snapshot` draws every page in light and dark offscreen into
/// /tmp/missioncontrol-settings-pages/, then quits.
struct SettingsPagesPreview: View {
    var model: DashboardModel
    @State private var ready = false
    var body: some View {
        Group { if ready { SettingsView(model: model) } else { ProgressView() } }
            .task { Self.seed(model); ready = true }
    }

    @MainActor static func seed(_ model: DashboardModel) {
        guard model.calendarData.sources.isEmpty else { return }
        model.calendarData = .init(sources: [
            .init(id: "fictional-home", title: "Home", account: "Fictional iCloud", writable: true),
            .init(id: "fictional-uni", title: "Lectures", account: "Fictional iCloud", writable: true),
            .init(id: "fictional-birthdays", title: "Birthdays", account: "Other", writable: false),
        ], events: [])
        model.reminderData = .init(sources: [
            .init(id: "fictional-todo", title: "To do", account: "Fictional iCloud", writable: true),
            .init(id: "fictional-shopping", title: "Shopping", account: "Fictional iCloud", writable: true),
        ], reminders: [])
        model.mailData = MailSnapshot(messages: [], accounts: [
            .init(id: "fictional-personal", title: "Personal"),
            .init(id: "fictional-university", title: "University"),
        ], errors: [])
        if model.assistant.excludedCalendars.isEmpty { model.assistant.excludedCalendars = ["fictional-birthdays"] }
        model.inference.useChatGPTForFictionalEvaluation()
        model.chatGPT.activeID = "fictional-settings-preview"
        try? MemoryInspectionPreview.seedContextPages(model)
    }

    @MainActor static func render(_ model: DashboardModel) async {
        seed(model)
        let folder = "/tmp/missioncontrol-settings-pages/"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var report: [String] = []
        // Every page in light and dark at a roomy size, then the longest pages at the window's minimum.
        var runs: [(page: SettingsPage, tab: SettingsMemoryTab?, size: NSSize, suffix: String)] = []
        for page in SettingsPage.allCases {
            for tab in page == .memory ? SettingsMemoryTab.allCases.map(Optional.some) : [nil] { runs.append((page, tab, NSSize(width: 900, height: 760), "")) }
        }
        runs += [(.memory, .knows, NSSize(width: 780, height: 620), "-minimum"), (.sources, nil, NSSize(width: 780, height: 620), "-minimum")]
        for run in runs {
            let page = run.page, tab = run.tab
            for (scheme, appearance, colours) in [("light", NSAppearance.Name.aqua, ColorScheme.light), ("dark", .darkAqua, .dark)] {
                UserDefaults.standard.set(page.rawValue, forKey: "settingsSelectedPage")
                if let tab { UserDefaults.standard.set(tab.rawValue, forKey: "settingsMemoryTab") }
                let hosting = NSHostingView(rootView: SettingsView(model: model).background(Color(nsColor: .windowBackgroundColor)).preferredColorScheme(colours))
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: run.size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = hosting; window.appearance = NSAppearance(named: appearance)
                window.orderFront(nil)
                try? await Task.sleep(for: .milliseconds(700))
                hosting.layoutSubtreeIfNeeded(); hosting.displayIfNeeded()
                report.append("\(page.rawValue)\(tab.map { "/" + $0.rawValue } ?? "")\(run.suffix) \(scheme): window content \(window.contentLayoutRect.size), frame \(window.frame.size), hosting \(hosting.frame), minimum \(window.contentMinSize), fitting \(hosting.fittingSize)")
                if let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                    let name = page.rawValue.lowercased() + (tab.map { "-" + $0.rawValue } ?? "") + run.suffix + "-" + scheme
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + name + ".png"), options: .atomic)
                }
                window.close()
            }
        }
        try? report.joined(separator: "\n").write(toFile: folder + "report.txt", atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }
}
#endif
