#if DEBUG
import SwiftUI
import AppKit

/// `--preview-chat-send --lab-quick-ask`: the fictional dashboard with the offline stand-in AI, and the
/// quick-ask shortcut turned on, so pressing it in any app opens the pill. Nothing real is read or changed.
/// `--snapshot` draws the pill in a borderless window placed off every screen, types and sends a
/// message, writes images of each step and a log to /tmp, then quits. `--quick-long` makes the reply
/// taller than the pill's message area, so it crosses the height where the area starts to scroll.
/// `--lab-chat-attention` (8 December) tries chat notifications instead: a question left unanswered
/// when the pill closes, reopening and answering, a failure and a success after closing mid-reply.
/// The snapshot logs what would be posted or withdrawn; macOS is never asked.
enum QuickAskLab {
    @MainActor static func render(_ model: DashboardModel) async {
        ChatSendPreview.prepare(model)
        let controller = QuickAskController()
        let hosting = NSHostingView(rootView: QuickAskView(model: model, controller: controller))
        hosting.sizingOptions = []
        // The real pill's own panel, kept off every screen; it grows and shrinks with its content
        // exactly as the shown pill does, so a sizing loop hangs this run as it would the app.
        let window = QuickAskPanel(contentRect: NSRect(x: -30000, y: -30000, width: QuickAskRules.width, height: 80))
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.contentView = hosting
        controller.adoptForLab(window, visible: CGRect(x: -31000, y: -31000, width: 4000, height: 4000))
        window.orderBack(nil)
        var log: [String] = []
        func capture(_ step: String, dark: Bool) {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            // The pill sizes its own panel, as in the app; the image is whatever it chose.
            hosting.layoutSubtreeIfNeeded(); hosting.displayIfNeeded()
            let size = window.frame.size
            log.append("\(step)\(dark ? "-dark" : ""): height \(Int(size.height)), draft \"\(model.assistant.drafts.text(registration: model.inference.activeID, widget: QuickAskRules.widgetID, conversation: model.assistant.feed?.chatSession?.id ?? model.assistant.feed?.id))\", busy \(model.assistant.busy)")
            if let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: EvaluationOutput.url("/tmp/missioncontrol-quick-ask-\(step)\(dark ? "-dark" : "").png"), options: .atomic)
            }
        }
        try? await Task.sleep(for: .seconds(1.5))
        capture("0-empty", dark: false); capture("0-empty", dark: true)
        guard let composer = composers(hosting).first else { log.append("no message box"); return finish(log) }
        window.makeFirstResponder(composer)
        if ProcessInfo.processInfo.arguments.contains("--lab-chat-attention") {
            let coordinator = NotificationCoordinator.shared
            coordinator.labChatLog = { log.append("  notification " + $0) }
            // A background-only snapshot copy never counts its off-screen panel as visible, so the
            // lab tracks open and closed itself and calls the same hooks the pill's show and hide do.
            var open = true
            coordinator.pillVisible = { open }
            coordinator.appActive = { false }
            func close() { open = false; coordinator.quickAskHidden(since: controller.since) }
            func send(_ text: String) async {
                composer.insertText(text, replacementRange: composer.selectedRange())
                composer.insertNewline(nil)
                try? await Task.sleep(for: .milliseconds(200))
            }
            func settle() async {
                for _ in 0..<300 where model.assistant.busy { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .milliseconds(400))
            }
            func reopen() { open = true; coordinator.quickAskShown(); window.makeFirstResponder(composer) }
            log.append("step: a question while the pill is open (nothing posts yet)")
            await send("Fictional request: add a lab meeting tomorrow, what time?")
            await settle()
            capture("5-question", dark: false); capture("5-question", dark: true)
            log.append("step: pill closed on the unanswered question")
            close()
            log.append("step: pill reopened before the reminder")
            reopen()
            log.append("step: pill closed again")
            close()
            reopen()
            log.append("step: answered 14:00")
            await send("14:00"); await settle()
            capture("6-answered", dark: false)
            log.append("step: failing request, pill closed while it replies")
            await send("Fictional request: add Trial event today (fail)")
            close()
            await settle()
            reopen()
            log.append("step: ordinary request, pill closed while it replies (silent)")
            await send("Fictional request: move tomorrow's design studio to Friday")
            close()
            await settle()
            reopen()
            capture("7-after", dark: false)
            log.append("step: done; turns in feed \(model.assistant.feed?.turns.count ?? 0)")
            return finish(log)
        }
        if ProcessInfo.processInfo.arguments.contains("--quick-long") {
            for greeting in ["hi", "hello"] {
                composer.insertText(greeting, replacementRange: composer.selectedRange())
                composer.insertNewline(nil)
                try? await Task.sleep(for: .milliseconds(300))
                for _ in 0..<100 where model.assistant.busy { try? await Task.sleep(for: .milliseconds(100)) }
            }
            log.append("greeted: height \(Int(window.frame.height)), turns \(model.assistant.feed?.turns.count ?? 0)")
        }
        for word in "Fictional request: move tomorrow's design studio to Friday morning, same time, and keep lunch with Alex where it is please".split(separator: " ") {
            composer.insertText(word + " ", replacementRange: composer.selectedRange())
            try? await Task.sleep(for: .milliseconds(15))
        }
        try? await Task.sleep(for: .milliseconds(500))
        capture("1-typed", dark: false)
        composer.insertNewline(nil)
        try? await Task.sleep(for: .milliseconds(400))
        capture("2-replying", dark: false)
        for _ in 0..<300 where model.assistant.busy { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(600))
        capture("3-replied", dark: false); capture("3-replied", dark: true)
        log.append("error \(model.assistant.error ?? "none"); turns in feed \(model.assistant.feed?.turns.count ?? 0)")
        controller.startOver()
        try? await Task.sleep(for: .milliseconds(400))
        capture("4-cleared", dark: false)
        finish(log)
    }
    @MainActor private static func finish(_ log: [String]) {
        try? log.joined(separator: "\n").write(to: EvaluationOutput.url("/tmp/missioncontrol-quick-ask.log"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }
    private static func composers(_ view: NSView) -> [PAComposerTextView] {
        (view as? PAComposerTextView).map { [$0] } ?? view.subviews.flatMap(composers)
    }
}
#endif
