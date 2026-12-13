import Foundation
import CoreGraphics

/// Source-free checks for the quick-ask pill's rules: shortcuts, which messages show, when it
/// hides and where it sits. Fictional values only; no window, shortcut or AI.
@main struct Checks {
    static var failures = 0
    static func expect(_ value: Bool, _ name: String) { if !value { failures += 1; print("FAIL \(name)") } }

    static func main() {
        // Shortcuts: Option-Shift-Space by default (Option-Space belongs to ChatGPT and Claude).
        // Settings live at a path in this run's temporary folder: a bare suite name leaves a file in ~/Library/Preferences that removePersistentDomain empties but never deletes.
        let suite = FileManager.default.temporaryDirectory.appendingPathComponent("3PO.checks.quick-ask").path
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removeObject(forKey: QuickAskShortcut.key)
        expect(QuickAskShortcut.saved(defaults) == .optionShiftSpace, "default shortcut")
        defaults.set("nonsense", forKey: QuickAskShortcut.key)
        expect(QuickAskShortcut.saved(defaults) == .optionShiftSpace, "unknown value falls back")
        defaults.set("off", forKey: QuickAskShortcut.key)
        expect(QuickAskShortcut.saved(defaults) == .off && QuickAskShortcut.off.carbonModifiers == nil, "off registers nothing")
        expect(QuickAskShortcut.allCases.filter { $0 != .off }.allSatisfy { ($0.carbonModifiers ?? 0) != 0 }, "every shortcut has a modifier")
        expect(Set(QuickAskShortcut.allCases.compactMap(\.carbonModifiers)).count == QuickAskShortcut.allCases.count - 1, "shortcuts differ")
        defaults.removePersistentDomain(forName: suite)

        // Which messages show: only those written since the pill opened.
        let opened = Date(timeIntervalSince1970: 1_000_000)
        expect(QuickAskRules.shows(created: opened, since: opened), "message at opening shows")
        expect(QuickAskRules.shows(created: opened.addingTimeInterval(5), since: opened), "later message shows")
        expect(!QuickAskRules.shows(created: opened.addingTimeInterval(-1), since: opened), "earlier message hidden")
        expect(!QuickAskRules.shows(created: nil, since: opened), "undated message hidden")

        // Reopening soon keeps the same messages; after five minutes it starts empty.
        let hidden = opened.addingTimeInterval(60)
        expect(QuickAskRules.since(previous: opened, hiddenAt: hidden, now: hidden.addingTimeInterval(120)) == opened, "reopen soon keeps")
        let later = hidden.addingTimeInterval(QuickAskRules.freshAfter + 1)
        expect(QuickAskRules.since(previous: opened, hiddenAt: hidden, now: later) == later, "reopen later starts empty")
        expect(QuickAskRules.since(previous: opened, hiddenAt: nil, now: later) == later, "first opening starts now")
        expect(QuickAskRules.since(previous: opened, hiddenAt: opened.addingTimeInterval(-10), now: opened.addingTimeInterval(1)) == opened.addingTimeInterval(1), "hidden before the last start doesn't keep")

        // Clicking elsewhere hides it, except while a reply to a message sent from it is arriving.
        expect(QuickAskRules.hidesOnClickAway(busy: false, replyCreated: hidden, since: opened), "idle hides")
        expect(!QuickAskRules.hidesOnClickAway(busy: true, replyCreated: hidden, since: opened), "own reply arriving stays")
        expect(QuickAskRules.hidesOnClickAway(busy: true, replyCreated: opened.addingTimeInterval(-30), since: opened), "dashboard reply arriving still hides")

        // Placement: centred, top fifth; growing keeps the top edge and never leaves the screen.
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = QuickAskRules.origin(visible: screen, size: CGSize(width: 580, height: 64))
        expect(origin.x == 430 && origin.y == 900 - 180 - 64, "origin")
        let frame = CGRect(origin: origin, size: CGSize(width: 580, height: 64))
        let grown = QuickAskRules.resized(frame, height: 460, visible: screen)
        expect(grown.maxY == frame.maxY && grown.height == 460, "grows downward from the top edge")
        let low = CGRect(x: 0, y: 100, width: 580, height: 64)
        expect(QuickAskRules.resized(low, height: 460, visible: screen).minY == 0, "moves up rather than off the bottom")

        // The messages area fits short replies and scrolls long ones.
        expect(QuickAskRules.transcriptHeight(content: 120.2) == 121, "fits content")
        expect(QuickAskRules.transcriptHeight(content: 10) == QuickAskRules.transcriptMinHeight, "minimum height")
        expect(QuickAskRules.transcriptHeight(content: 2000) == QuickAskRules.transcriptMaxHeight, "long reply scrolls")
        expect(QuickAskRules.panelHeight(398.02) == 399 && QuickAskRules.panelHeight(400) == 400, "pill height in whole points")

        print(failures == 0 ? "quick-ask: all checks passed" : "quick-ask: \(failures) failure(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
