import Foundation

/// What the human may change by hand on one prepared Review action before approving it
/// (10 December): a creation's title and date, or the new date of a suggested date change.
/// Removals and reply drafts have nothing to edit.
struct ReviewActionEditFields:Equatable {
    var titleEditable:Bool
    var title:String
    var date:Date?
    var hasTime:Bool
    /// The human may switch between a day and an exact time (new events and reminders).
    var timeChoice:Bool
    /// False for reminders, tasks and projects, which may have no date.
    var dateRequired:Bool
}

enum ReviewActionEditRules {
    static let titleLimit=160
    static func day(_ date:Date,zone:TimeZone = .current)->String {
        let f=DateFormatter();f.calendar=Calendar(identifier:.gregorian);f.locale=Locale(identifier:"en_US_POSIX");f.timeZone=zone;f.dateFormat="yyyy-MM-dd";return f.string(from:date)
    }
    /// A timestamp with its UTC offset, to the minute, as suggestions store exact times.
    static func stamp(_ date:Date,zone:TimeZone = .current)->String {
        let whole=Date(timeIntervalSinceReferenceDate:(date.timeIntervalSinceReferenceDate/60).rounded(.down)*60)
        let f=ISO8601DateFormatter();f.formatOptions=[.withInternetDateTime];f.timeZone=zone;return f.string(from:whole)
    }
    /// The edited date in a suggestion's own format. An event keeps its length when its kind of
    /// date (a day, or an exact time) is unchanged; otherwise the end is left for the usual default.
    static func proposedDate(_ date:Date,hasTime:Bool,replacing old:DiscoveryProposedDate?,zone:TimeZone = .current)->DiscoveryProposedDate {
        var end:String?
        if let old,old.hasTime == hasTime,let start=old.date(),let finish=old.end.flatMap({old.date($0)}),finish >= start {
            let moved=date.addingTimeInterval(finish.timeIntervalSince(start))
            end=hasTime ? stamp(moved,zone:zone) : day(moved,zone:zone)
        }
        return .init(start:hasTime ? stamp(date,zone:zone) : day(date,zone:zone),end:end,hasTime:hasTime,timeZoneID:zone.identifier)
    }
    static func cleanTitle(_ value:String)->String? {
        let title=value.trimmingCharacters(in:.whitespacesAndNewlines)
        return title.isEmpty || title.count > titleLimit ? nil : title
    }
}
