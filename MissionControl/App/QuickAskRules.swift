import Foundation
import CoreGraphics

/// The keyboard shortcut that opens the quick-ask pill from any app. Each choice is Space with
/// modifiers, so it never types a character into the app in front.
enum QuickAskShortcut: String, CaseIterable, Identifiable {
    case optionShiftSpace, controlOptionSpace, optionSpace, commandShiftSpace, off
    static let key = "quickAskShortcut"
    /// Option-Space is ChatGPT's and Claude's own shortcut, so 3PO starts on Option-Shift-Space.
    static let standard = QuickAskShortcut.optionShiftSpace
    static let spaceKeyCode: UInt32 = 49
    var id: String { rawValue }
    var label: String {
        switch self {
        case .optionShiftSpace: return "⌥⇧Space"
        case .controlOptionSpace: return "⌃⌥Space"
        case .optionSpace: return "⌥Space"
        case .commandShiftSpace: return "⌘⇧Space"
        case .off: return "Off"
        }
    }
    /// Carbon modifier bits: cmdKey 0x100, shiftKey 0x200, optionKey 0x800, controlKey 0x1000.
    var carbonModifiers: UInt32? {
        switch self {
        case .optionShiftSpace: return 0x800 | 0x200
        case .controlOptionSpace: return 0x1000 | 0x800
        case .optionSpace: return 0x800
        case .commandShiftSpace: return 0x100 | 0x200
        case .off: return nil
        }
    }
    static func saved(_ defaults: UserDefaults) -> Self { Self(rawValue: defaults.string(forKey: key) ?? "") ?? standard }
}

/// What the floating quick-ask pill shows and where it sits. It is the ordinary chat in a small
/// window: the same conversation, sending, approvals and receipts; only this opening's messages show.
enum QuickAskRules {
    /// The pill keeps its own unsent draft, apart from every dashboard chat tile.
    static let widgetID = UUID(uuidString: "3B0A5C00-0000-4000-8000-000000000001")!
    static let width: CGFloat = 580
    /// The messages area fits its content between these heights, then scrolls.
    static let transcriptMinHeight: CGFloat = 60
    static let transcriptMaxHeight: CGFloat = 380
    static func transcriptHeight(content: CGFloat) -> CGFloat { min(transcriptMaxHeight, max(transcriptMinHeight, content.rounded(.up))) }
    /// Reopening within this long after hiding shows the same messages; later it starts empty.
    /// Nothing is deleted: every message stays in 3PO's chat.
    static let freshAfter: TimeInterval = 5 * 60
    static func since(previous: Date?, hiddenAt: Date?, now: Date) -> Date {
        guard let previous, let hiddenAt, now.timeIntervalSince(hiddenAt) < freshAfter, hiddenAt >= previous else { return now }
        return previous
    }
    /// A message belongs to this opening when it was written after the pill opened.
    static func shows(created: Date?, since: Date) -> Bool { (created ?? .distantPast) >= since }
    /// Clicking another app hides the pill, except while a reply to a message sent from it is
    /// still arriving, so the answer (and any receipt) can be seen. Escape always hides it.
    static func hidesOnClickAway(busy: Bool, replyCreated: Date?, since: Date) -> Bool {
        !(busy && shows(created: replyCreated, since: since))
    }
    /// Where the pill's top-left corner goes: centred, a fifth of the way down the screen.
    static func origin(visible: CGRect, size: CGSize) -> CGPoint {
        let top = visible.maxY - visible.height * 0.2
        return CGPoint(x: (visible.midX - size.width / 2).rounded(), y: (top - size.height).rounded())
    }
    /// Whole points: the window rounds a fractional height, and a frame that differs from what the
    /// content asked for makes it measure and ask again.
    static func panelHeight(_ content: CGFloat) -> CGFloat { content.rounded(.up) }
    /// Growing or shrinking keeps the top edge where it is, so the message box doesn't jump.
    static func resized(_ frame: CGRect, height: CGFloat, visible: CGRect) -> CGRect {
        var result = frame
        result.size.height = height
        result.origin.y = frame.maxY - height
        // Never grow below the bottom of the screen: move up instead.
        if result.minY < visible.minY { result.origin.y = visible.minY }
        return result
    }
}
