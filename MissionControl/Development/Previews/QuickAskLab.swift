#if DEBUG
import SwiftUI
import AppKit

/// `--preview-chat-send --lab-quick-ask`: the fictional dashboard with the offline stand-in AI, and the
/// quick-ask shortcut turned on, so pressing it in any app opens the pill. Nothing real is read or changed.
/// `--snapshot` draws the pill in a borderless window placed off every screen, types and sends a
/// message, writes images of each step and a log to /tmp, then quits.
enum QuickAskLab {
    @MainActor static func render(_ model: DashboardModel) async {
        ChatSendPreview.prepare(model)
        let controller = QuickAskController()
        let hosting = NSHostingView(rootView: QuickAskView(model: model, controller: controller))
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: QuickAskRules.width, height: 80), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.isOpaque = false; window.backgroundColor = .clear
        window.contentView = hosting
        window.orderBack(nil)
        var log: [String] = []
        func capture(_ step: String, dark: Bool) {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            hosting.layoutSubtreeIfNeeded()
            let size = hosting.fittingSize
            window.setContentSize(NSSize(width: QuickAskRules.width, height: max(40, size.height)))
            hosting.layoutSubtreeIfNeeded(); hosting.displayIfNeeded()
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
        for word in "Fictional request: move tomorrow's design studio to Friday morning, same time, and keep lunch with Alex where it is please".split(separator: " ") {
            composer.insertText(word + " ", replacementRange: composer.selectedRange())
            try? await Task.sleep(for: .milliseconds(15))
        }
        try? await Task.sleep(for: .milliseconds(500))
        capture("1-typed", dark: false)
        composer.insertNewline(nil)
        try? await Task.sleep(for: .milliseconds(400))
        capture("2-replying", dark: false)
        for _ in 0..<100 where model.assistant.busy { try? await Task.sleep(for: .milliseconds(100)) }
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
