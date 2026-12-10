import Foundation

struct CalendarTimelineSegment: Identifiable {
    var id: String { event.id }
    var event: AgendaEvent
    var start: Date
    var end: Date
    var lane: Int
    var lanes: Int
}
enum CalendarTimelineLayout {
    static func segments(_ events: [AgendaEvent], interval: DateInterval, hourHeight: Double = CalendarTimelineFocus.hourHeight) -> [CalendarTimelineSegment] {
        let clipped = events.filter { !$0.allDay && $0.start < interval.end && ($0.end > interval.start || $0.end == $0.start && $0.start >= interval.start) }
            .sorted { ($0.start,$0.end,$0.id) < ($1.start,$1.end,$1.id) }
        var output: [CalendarTimelineSegment] = [], group: [CalendarTimelineSegment] = [], laneEnds: [Date] = [], groupEnd = interval.start
        func finish() { for var item in group { item.lanes = laneEnds.count; output.append(item) }; group = []; laneEnds = [] }
        for event in clipped {
            let start = max(event.start,interval.start), end = min(max(event.end,start),interval.end)
            // Minimum visual height is also reserved for collision layout.
            let visualEnd = min(interval.end,max(end,start.addingTimeInterval(CalendarTimelineFocus.minimumEventHeight/hourHeight*3600)))
            if !group.isEmpty && start >= groupEnd { finish(); groupEnd = interval.start }
            let lane = laneEnds.firstIndex(where: { $0 <= start }) ?? laneEnds.count
            if lane == laneEnds.count { laneEnds.append(visualEnd) } else { laneEnds[lane] = visualEnd }
            groupEnd = max(groupEnd,visualEnd)
            group.append(.init(event:event,start:start,end:end,lane:lane,lanes:1))
        }
        finish(); return output
    }
}

// Clock-based focus preserves daylight-saving days rather than assuming 24 hours.
enum CalendarTimelineFocus {
    static let hourHeight = 52.0
    static let minimumEventHeight = 20.0
    /// The one column of hour labels, pinned beside the days.
    static let gutter = 46.0
    /// Like Calendar's "show N hours at a time": the hours are sized so that many fit the widget, 24
    /// being the whole day with no scrolling. nil keeps the standard hour. The floor is where a one-hour
    /// event still holds its title (below it the day scrolls again); the ceiling stops a tall widget
    /// showing a few huge hours. The whole day is the exception: it always fits exactly, however short the
    /// widget, so it never scrolls. `viewport` is the widget's timeline height and `header` the pinned
    /// day names and all-day band above the grid (by default, room for one all-day row).
    static let tightestHour = 22.0
    static let roomiestHour = 96.0
    static let gridMargin = 10.0
    static let hoursShownChoices = [8,12,16,24]
    static func hourHeight(hoursShown: Int?, viewport: Double, header: Double = 60) -> Double {
        guard let hoursShown, hoursShown > 0, viewport > 0 else { return hourHeight }
        let fitted = ((viewport-header-gridMargin)/Double(hoursShown)*2).rounded(.down)/2
        return hoursShown >= 24 ? min(roomiestHour,max(4,fitted)) : min(roomiestHour,max(tightestHour,fitted))
    }
    static func columnWidth(available: Double, days: Int) -> Double {
        max(days == 1 ? 220 : 125,(available - Double(max(0,days-1))*8)/Double(max(1,days)))
    }
    /// Week columns always fill the width exactly: as many whole days as fit (seven at most), never a cut-off one.
    static func weekColumnWidth(available: Double) -> Double {
        let count = min(7,max(1,Int(((available+8)/(110+8)).rounded(.down))))
        return max(1,(available-Double(count-1)*8)/Double(count))
    }
    static func hour(on day: Date, now: Date, events: [AgendaEvent], calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for:day)
        let target: Int
        if calendar.isDate(day,inSameDayAs:now) {
            target = min(17,max(8,calendar.component(.hour,from:now)-1))
        } else {
            let first = events.filter { !$0.allDay && DateRules.overlaps($0,day:day,calendar:calendar) }.map { max($0.start,start) }.min()
            target = first.map { min(8,max(0,calendar.component(.hour,from:$0)-1)) } ?? 8
        }
        return calendar.date(bySettingHour:target,minute:0,second:0,of:start) ?? start
    }
    /// Elapsed time from midnight, so repeated DST hours keep distinct offsets.
    static func offset(_ date: Date, calendar: Calendar = .current, hourHeight: Double = CalendarTimelineFocus.hourHeight) -> Double {
        date.timeIntervalSince(calendar.startOfDay(for:date))/3600*hourHeight
    }
    static func workingHours(on day: Date, calendar: Calendar = .current) -> DateInterval {
        DateInterval(start:calendar.date(bySettingHour:9,minute:0,second:0,of:day)!,end:calendar.date(bySettingHour:18,minute:0,second:0,of:day)!)
    }
}

// Week view is one long strip of days, so horizontal scrolling runs across
// week boundaries. Only columns near the viewport are built and events load in
// four-week blocks; the strip is re-based only near its far ends.
enum CalendarWeekStrip {
    static let weeksEachSide = 104
    static let days = (2*weeksEachSide+1)*7
    static let buffer = 7
    static let block = 28
    static func start(around day: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding:.weekOfYear,value:-weeksEachSide,to:calendar.dateInterval(of:.weekOfYear,for:day)!.start)!
    }
    /// Calendar days, not elapsed time, so DST days count once.
    static func index(of day: Date, from start: Date, calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day],from:calendar.startOfDay(for:start),to:calendar.startOfDay(for:day)).day ?? 0
    }
    static func day(_ index: Int, from start: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding:.day,value:index,to:calendar.startOfDay(for:start))!
    }
    static func visibleColumns(viewport: Double, columnWidth: Double) -> Int {
        guard viewport > 0, columnWidth > 0 else { return 1 }
        return max(1,Int(((viewport+8)/(columnWidth+8)+0.01).rounded(.down)))
    }
    /// Lead with the week's first day when the date still fits on screen; otherwise with the date.
    static func leading(for date: Date, visible: Int, calendar: Calendar = .current) -> Date {
        let week = calendar.dateInterval(of:.weekOfYear,for:date)!.start
        return index(of:date,from:week,calendar:calendar) < visible ? week : calendar.startOfDay(for:date)
    }
    static func rendered(leading: Int, visible: Int) -> Range<Int> {
        let lower = min(days,max(0,leading-buffer))
        return lower..<min(days,max(lower,leading+visible+buffer))
    }
    /// The leading column's block plus one either side: the visible days are always loaded.
    static func loaded(leading: Int, start: Date, calendar: Calendar = .current) -> DateInterval {
        let current = max(0,min(days-1,leading))/block
        return DateInterval(start:day(max(0,(current-1)*block),from:start,calendar:calendar),end:day(min(days,(current+2)*block),from:start,calendar:calendar))
    }
    static func comfortable(_ leading: Int, visible: Int) -> Bool { leading >= 2*block && leading+visible <= days-2*block }
}

/// Dated reminders join the Day and Week views as stand-in events, so they share the all-day rows and
/// the hour grid; the views draw them with a tick circle instead of an event's bar. One without a time
/// is an all-day item on its due day; one with a time sits at that time with no length.
enum CalendarReminderEvents {
    static let prefix = "reminder:"
    static func isReminder(_ event: AgendaEvent) -> Bool { event.id.hasPrefix(prefix) }
    static func events(_ reminders: [TaskItem], in range: DateInterval, calendar: Calendar = .current) -> [AgendaEvent] {
        reminders.sorted { $0.id < $1.id }.compactMap { item in
            guard let due = item.due else { return nil }
            let start = item.hasTime ? due : calendar.startOfDay(for:due)
            let end = item.hasTime ? due : calendar.date(byAdding:.day,value:1,to:start)!
            guard start < range.end, end >= range.start else { return nil }
            return AgendaEvent(id:prefix+item.id,calendarID:item.listID,title:item.title,start:start,end:end,allDay:!item.hasTime,location:"",sourceLabel:item.sourceLabel)
        }
    }
}
enum CalendarTick: Equatable { case open, completing, locked }

/// All-day events keep one row across every day they span, like Calendar, so a multi-day
/// event reads as one bar. Rows are worked out over all loaded events, so they stay put while scrolling.
enum CalendarAllDayRows {
    static let most = 3
    static let rowHeight = 20.0
    static let spacing = 3.0
    static func lanes(_ events: [AgendaEvent]) -> [String:Int] {
        let sorted = events.filter(\.allDay).sorted { ($0.start,$1.end,$0.id) < ($1.start,$0.end,$1.id) }
        var ends: [Date] = [], lanes: [String:Int] = [:]
        for event in sorted {
            let lane = ends.firstIndex { $0 <= event.start } ?? ends.count
            if lane == ends.count { ends.append(event.end) } else { ends[lane] = event.end }
            lanes[event.id] = lane
        }
        return lanes
    }
    /// Rows the days in `interval` need: the lowest row any of their events sits in.
    static func needed(_ lanes: [String:Int], events: [AgendaEvent], interval: DateInterval) -> Int {
        events.reduce(0) { most,event in
            guard event.allDay, DateRules.overlaps(event,interval:interval), let lane = lanes[event.id] else { return most }
            return max(most,lane+1)
        }
    }
    /// With more rows than fit, the last one becomes "+N more".
    static func shown(_ needed: Int) -> Int { needed > most ? most-1 : needed }
    static func height(rows: Int) -> Double { rows == 0 ? 0 : Double(rows)*rowHeight + Double(rows-1)*spacing }
}

enum CalendarTimelineMove {
    static func destination(start: Date, day: Date, dx: Double, dy: Double, columnWidth: Double, visibleDays: Int, range: DateInterval, calendar: Calendar = .current, hourHeight: Double = CalendarTimelineFocus.hourHeight) -> Date? {
        guard let target = translated(start:max(start,calendar.startOfDay(for:day)),day:day,dx:dx,dy:dy,columnWidth:columnWidth,visibleDays:visibleDays,range:range,calendar:calendar,hourHeight:hourHeight), let displayed = self.start(on:target.day,y:target.y,calendar:calendar,hourHeight:hourHeight) else { return nil }
        // Overnight cards may be clipped at midnight. Move the real start by
        // the displayed segment's delta instead of shortening the event.
        return displayed.addingTimeInterval(min(0,start.timeIntervalSince(calendar.startOfDay(for:day))))
    }
    static func translated(start: Date, day: Date, dx: Double, dy: Double, columnWidth: Double, visibleDays: Int, range: DateInterval, calendar: Calendar = .current, hourHeight: Double = CalendarTimelineFocus.hourHeight) -> (day: Date,y: Double)? {
        guard dx.isFinite, dy.isFinite, columnWidth > 0, visibleDays > 0, range.contains(day), let interval = calendar.dateInterval(of:.day,for:day) else { return nil }
        let columns = visibleDays == 1 ? 0 : Int(max(-Double(visibleDays),min(Double(visibleDays),(dx/(columnWidth+8)).rounded())))
        guard let targetDay = calendar.date(byAdding:.day,value:columns,to:day), range.contains(targetDay) else { return nil }
        let y = max(0,start.timeIntervalSince(interval.start)/3600*hourHeight + dy)
        return (targetDay,y)
    }
    /// Snap elapsed timeline coordinates, preserving both occurrences of repeated DST hours.
    static func start(on day: Date, y: Double, calendar: Calendar = .current, hourHeight: Double = CalendarTimelineFocus.hourHeight) -> Date? {
        guard y.isFinite, y >= 0, let interval = calendar.dateInterval(of:.day,for:day) else { return nil }
        let elapsed = (y / hourHeight * 3600 / 900).rounded() * 900
        return interval.start.addingTimeInterval(min(max(0,elapsed),interval.duration-900))
    }
}
