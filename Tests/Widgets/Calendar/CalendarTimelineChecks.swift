import Foundation
@main struct Checks {
    static func main() {
        var calendar = Calendar(identifier:.gregorian); calendar.timeZone = TimeZone(identifier:"Europe/London")!
        func day(_ y:Int,_ m:Int,_ d:Int)->DateInterval { calendar.dateInterval(of:.day,for:calendar.date(from:DateComponents(year:y,month:m,day:d))!)! }
        func event(_ id:String,_ start:Date,_ end:Date)->AgendaEvent { .init(id:id,calendarID:"test",title:id,start:start,end:end,allDay:false,location:"",sourceLabel:"Test") }
        let range = day(2026,10,2), start = range.start.addingTimeInterval(9*3600)
        let a = event("a",start,start.addingTimeInterval(3600)), b = event("b",start.addingTimeInterval(1800),start.addingTimeInterval(7200)), c = event("c",start.addingTimeInterval(3600),start.addingTimeInterval(5400))
        let result = CalendarTimelineLayout.segments([c,b,a],interval:range)
        assert(result.map(\.id) == ["a","b","c"])
        assert(result.map(\.lane) == [0,1,0]); assert(result.allSatisfy { $0.lanes == 2 })
        let overnight = CalendarTimelineLayout.segments([event("night",range.start.addingTimeInterval(-3600),range.start.addingTimeInterval(1800))],interval:range)
        assert(overnight[0].start == range.start && overnight[0].end == range.start.addingTimeInterval(1800))
        assert(day(2026,3,29).duration == 23*3600 && day(2026,10,25).duration == 25*3600)
        let fall = day(2026,10,25), first = fall.start.addingTimeInterval(1.5*3600), second = first.addingTimeInterval(3600)
        assert(calendar.component(.hour,from:first) == calendar.component(.hour,from:second))
        let repeated = CalendarTimelineLayout.segments([event("first",first,first.addingTimeInterval(600)),event("second",second,second.addingTimeInterval(600))],interval:fall)
        assert(repeated.count == 2 && repeated[1].start.timeIntervalSince(repeated[0].start) == 3600)
        assert(CalendarTimelineFocus.columnWidth(available:700,days:7) == 125)
        assert(CalendarTimelineFocus.columnWidth(available:900,days:1) == 900)
        // Week columns fill the width with whole days: seven when they fit, fewer in a narrow widget.
        assert(CalendarTimelineFocus.weekColumnWidth(available:1200)*7+48 == 1200)
        let narrowWeek = CalendarTimelineFocus.weekColumnWidth(available:392)
        assert(CalendarWeekStrip.visibleColumns(viewport:392,columnWidth:narrowWeek) == 3 && abs(narrowWeek*3+16-392) < 0.001)
        assert(CalendarTimelineFocus.weekColumnWidth(available:60) == 60)
        // Hours shown: unset keeps the standard hour; a choice sizes the hours so that many fit, within the floor and ceiling.
        assert(CalendarTimelineFocus.hourHeight(hoursShown:nil,viewport:700) == CalendarTimelineFocus.hourHeight)
        let fitted = CalendarTimelineFocus.hourHeight(hoursShown:24,viewport:700)
        assert(fitted == 26 && fitted*24+70 <= 700)
        assert(CalendarTimelineFocus.hourHeight(hoursShown:12,viewport:700) == 52.5 && CalendarTimelineFocus.hourHeight(hoursShown:8,viewport:700) == 78.5)
        // The whole day always fits, header and margin included, even in a short widget or under a tall all-day band.
        for (viewport,header) in [(300.0,60.0),(700,106),(451,32)] {
            let hour = CalendarTimelineFocus.hourHeight(hoursShown:24,viewport:viewport,header:header)
            assert(hour*24+header+CalendarTimelineFocus.gridMargin <= viewport)
        }
        assert(CalendarTimelineFocus.hourHeight(hoursShown:16,viewport:300) == CalendarTimelineFocus.tightestHour && CalendarTimelineFocus.hourHeight(hoursShown:8,viewport:3000) == CalendarTimelineFocus.roomiestHour)
        assert(CalendarTimelineMove.start(on:range.start,y:9.14*fitted,calendar:calendar,hourHeight:fitted) == CalendarTimelineMove.start(on:range.start,y:9.14*CalendarTimelineFocus.hourHeight,calendar:calendar))
        assert(CalendarTimelineFocus.offset(range.start.addingTimeInterval(2*3600),calendar:calendar,hourHeight:fitted) == 2*fitted)
        // Reminders as stand-in events: undated ones are left out, a date-only one is all-day on its due day, a timed one has no length.
        func reminder(_ id:String,_ due:Date?,_ timed:Bool)->TaskItem { .init(id:id,listID:"list",title:id,due:due,hasTime:timed,sourceLabel:"List",writable:true,recurring:false) }
        let standIns = CalendarReminderEvents.events([reminder("timed",start,true),reminder("someday",nil,false),reminder("dayonly",range.start.addingTimeInterval(3600),false),reminder("far",day(2027,1,1).start,false)],in:range,calendar:calendar)
        assert(standIns.map(\.id) == ["reminder:dayonly","reminder:timed"] && standIns.allSatisfy(CalendarReminderEvents.isReminder) && !CalendarReminderEvents.isReminder(a))
        assert(standIns[0].allDay && standIns[0].start == range.start && standIns[0].end == range.end && !standIns[1].allDay && standIns[1].start == start && standIns[1].end == start)
        assert(CalendarTimelineLayout.segments(standIns,interval:range).map(\.id) == ["reminder:timed"] && CalendarAllDayRows.lanes(standIns) == ["reminder:dayonly":0])
        // All-day rows: a multi-day event keeps its row, a later one reuses a freed row, and the band counts rows, not events.
        func allDay(_ id:String,_ from:DateInterval,_ days:Int)->AgendaEvent { .init(id:id,calendarID:"test",title:id,start:from.start,end:calendar.date(byAdding:.day,value:days,to:from.start)!,allDay:true,location:"",sourceLabel:"Test") }
        let trip = allDay("trip",day(2026,10,1),4), plants = allDay("plants",day(2026,10,3),1), later = allDay("later",day(2026,10,5),1)
        let rowsByID = CalendarAllDayRows.lanes([later,plants,trip,a])
        assert(rowsByID == ["trip":0,"plants":1,"later":0])
        assert(CalendarAllDayRows.needed(rowsByID,events:[trip,plants,later],interval:day(2026,10,2)) == 1)
        assert(CalendarAllDayRows.needed(rowsByID,events:[trip,plants,later],interval:day(2026,10,3)) == 2)
        assert(CalendarAllDayRows.needed(rowsByID,events:[trip,plants,later],interval:day(2026,10,6)) == 0)
        assert(CalendarAllDayRows.shown(3) == 3 && CalendarAllDayRows.shown(4) == 2 && CalendarAllDayRows.height(rows:0) == 0 && CalendarAllDayRows.height(rows:2) == 43)
        assert(CalendarTimelineFocus.columnWidth(available:1200,days:7)*7+48 == 1200)
        let early = range.start.addingTimeInterval(3*3600), afternoon = range.start.addingTimeInterval(15*3600)
        assert(calendar.component(.hour,from:CalendarTimelineFocus.hour(on:range.start,now:early,events:[],calendar:calendar)) == 8)
        assert(calendar.component(.hour,from:CalendarTimelineFocus.hour(on:range.start,now:afternoon,events:[],calendar:calendar)) == 14)
        let future = day(2026,10,4)
        assert(calendar.component(.hour,from:CalendarTimelineFocus.hour(on:future.start,now:early,events:[],calendar:calendar)) == 8)
        let morningEvent = event("early",future.start.addingTimeInterval(7*3600),future.start.addingTimeInterval(8*3600))
        assert(calendar.component(.hour,from:CalendarTimelineFocus.hour(on:future.start,now:early,events:[morningEvent],calendar:calendar)) == 6)
        let work = CalendarTimelineFocus.workingHours(on:fall.start,calendar:calendar)
        assert(calendar.component(.hour,from:work.start) == 9 && calendar.component(.hour,from:work.end) == 18)
        assert(work.duration == 9*3600)
        assert(CalendarTimelineFocus.offset(second,calendar:calendar)-CalendarTimelineFocus.offset(first,calendar:calendar) == CalendarTimelineFocus.hourHeight)
        // Week strip: whole calendar days across DST, week-boundary continuity and bounded work.
        let strip = CalendarWeekStrip.start(around:fall.start,calendar:calendar), centre = CalendarWeekStrip.weeksEachSide*7
        assert(CalendarWeekStrip.index(of:fall.start.addingTimeInterval(13*3600),from:strip,calendar:calendar) == centre)
        assert(CalendarWeekStrip.day(centre,from:strip,calendar:calendar) == fall.start && CalendarWeekStrip.day(centre+1,from:strip,calendar:calendar) == fall.end)
        assert(CalendarWeekStrip.day(CalendarWeekStrip.index(of:day(2026,3,29).start,from:strip,calendar:calendar),from:strip,calendar:calendar) == day(2026,3,29).start)
        let saturday = CalendarWeekStrip.day(centre+6,from:strip,calendar:calendar), sunday = CalendarWeekStrip.day(centre+7,from:strip,calendar:calendar)
        assert(calendar.dateComponents([.day],from:saturday,to:sunday).day == 1 && calendar.isDate(sunday,equalTo:saturday.addingTimeInterval(86400),toGranularity:.day))
        assert(CalendarWeekStrip.visibleColumns(viewport:1200,columnWidth:CalendarTimelineFocus.columnWidth(available:1200,days:7)) == 7)
        assert(CalendarWeekStrip.visibleColumns(viewport:400,columnWidth:125) == 3 && CalendarWeekStrip.visibleColumns(viewport:0,columnWidth:125) == 1)
        let thursday = day(2026,10,29).start.addingTimeInterval(15*3600)
        assert(CalendarWeekStrip.leading(for:thursday,visible:7,calendar:calendar) == fall.start)
        assert(CalendarWeekStrip.leading(for:thursday,visible:3,calendar:calendar) == day(2026,10,29).start)
        assert(CalendarWeekStrip.rendered(leading:centre,visible:7) == centre-7..<centre+14)
        assert(CalendarWeekStrip.rendered(leading:0,visible:3) == 0..<10 && CalendarWeekStrip.rendered(leading:CalendarWeekStrip.days-3,visible:7).upperBound == CalendarWeekStrip.days)
        let loaded = CalendarWeekStrip.loaded(leading:centre,start:strip,calendar:calendar)
        assert(loaded.contains(CalendarWeekStrip.day(centre-7,from:strip,calendar:calendar)) && loaded.contains(CalendarWeekStrip.day(centre+13,from:strip,calendar:calendar)))
        assert(CalendarWeekStrip.index(of:loaded.end,from:loaded.start,calendar:calendar) == 3*CalendarWeekStrip.block)
        assert(CalendarWeekStrip.loaded(leading:0,start:strip,calendar:calendar).start == strip)
        assert(CalendarWeekStrip.comfortable(centre,visible:7) && !CalendarWeekStrip.comfortable(10,visible:7) && !CalendarWeekStrip.comfortable(CalendarWeekStrip.days-20,visible:7))
        // Week columns take their bounds from consecutive strip days; across both clock changes those are the calendar's own days.
        for date in [fall.start,day(2026,3,29).start] {
            let i = CalendarWeekStrip.index(of:date,from:strip,calendar:calendar)
            let bounds = DateInterval(start:CalendarWeekStrip.day(i,from:strip,calendar:calendar),end:CalendarWeekStrip.day(i+1,from:strip,calendar:calendar))
            assert(bounds == calendar.dateInterval(of:.day,for:date)!)
            for e in [event("midnight",bounds.start,bounds.start),event("overnight",bounds.start.addingTimeInterval(-3600),bounds.start.addingTimeInterval(60)),event("before",bounds.start.addingTimeInterval(-3600),bounds.start)] {
                assert(DateRules.overlaps(e,interval:bounds) == DateRules.overlaps(e,day:date,calendar:calendar))
            }
        }
        let dropped = CalendarTimelineMove.start(on:range.start,y:9.14*CalendarTimelineFocus.hourHeight,calendar:calendar)!
        assert(dropped == range.start.addingTimeInterval(9.25*3600))
        assert(CalendarTimelineMove.start(on:range.start,y:-1,calendar:calendar) == nil && CalendarTimelineMove.start(on:range.start,y:.nan,calendar:calendar) == nil)
        assert(CalendarTimelineMove.start(on:fall.start,y:1.5*CalendarTimelineFocus.hourHeight,calendar:calendar) == first)
        assert(CalendarTimelineMove.start(on:fall.start,y:2.5*CalendarTimelineFocus.hourHeight,calendar:calendar) == second)
        let spring = day(2026,3,29)
        assert(CalendarTimelineMove.start(on:spring.start,y:2000,calendar:calendar) == spring.end.addingTimeInterval(-900))
        let shifted = CalendarTimelineMove.translated(start:afternoon,day:range.start,dx:100,dy:52,columnWidth:125,visibleDays:7,range:DateInterval(start:range.start,end:range.start.addingTimeInterval(7*86400)),calendar:calendar)!
        assert(shifted.day == range.end && shifted.y == 16*52)
        let single = CalendarTimelineMove.translated(start:afternoon,day:range.start,dx:300,dy:-52,columnWidth:900,visibleDays:1,range:range,calendar:calendar)!
        assert(single.day == range.start && single.y == 14*52)
        assert(CalendarTimelineMove.translated(start:afternoon,day:range.start,dx:-500,dy:0,columnWidth:125,visibleDays:7,range:range,calendar:calendar) == nil)
        assert(CalendarTimelineMove.translated(start:afternoon,day:range.start,dx:.nan,dy:0,columnWidth:125,visibleDays:7,range:range,calendar:calendar) == nil)
        let dstDrag = CalendarTimelineMove.translated(start:second,day:fall.start,dx:0,dy:0,columnWidth:900,visibleDays:1,range:fall,calendar:calendar)!
        assert(CalendarTimelineMove.start(on:dstDrag.day,y:dstDrag.y,calendar:calendar) == second)
        assert(CalendarTimelineMove.destination(start:start,day:range.start,dx:0,dy:65,columnWidth:900,visibleDays:1,range:range,calendar:calendar) == start.addingTimeInterval(4500))
        assert(CalendarTimelineMove.destination(start:range.start.addingTimeInterval(-3600),day:range.start,dx:0,dy:52,columnWidth:900,visibleDays:1,range:range,calendar:calendar) == range.start)
        assert(CalendarTimelineMove.destination(start:start,day:range.start,dx:-500,dy:0,columnWidth:125,visibleDays:7,range:range,calendar:calendar) == nil)
        assert(CalendarTimelineMove.destination(start:second,day:fall.start,dx:0,dy:0,columnWidth:900,visibleDays:1,range:fall,calendar:calendar) == second)
        print("PASS: overlap lanes, clipped overnight moves, quarter-hour direct drops, week boundaries, viewport focus, distinct repeated DST hours, the continuous week strip and its day bounds")
    }
}
