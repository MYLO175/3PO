#if DEBUG
import SwiftUI

/// Fictional, read-only events for any range: checks week scrolling and multi-day Agenda rows without Calendar access.
struct CalendarScrollPreview: View {
    @Bindable var model: DashboardModel
    var startsNarrow = false
    var startsMode = "week"
    var startsFitted = false
    @Environment(\.colorScheme) private var scheme
    private var palette: WorkspacePalette { .resolved(raw:"",mode:scheme == .dark ? "dark" : "light",theme:"",accent:"") }
    @State private var configuration = WidgetConfiguration(calendarMode:"week")
    @State private var narrow = false
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Picker("Widget width",selection:$narrow) { Text("Wide").tag(false); Text("Narrow").tag(true) }.pickerStyle(.segmented).frame(width:200)
            CalendarWidgetView(model:model,configuration:$configuration,previewSnapshot:Self.snapshot)
                .frame(maxWidth:narrow ? 470 : .infinity)
                // The dashboard's tiles hide scroll bars; without this the preview's grid stops short of the edge.
                .scrollIndicators(.never)
                // The dashboard tile shows the widget's right-click menu; the preview stands in for it.
                .widgetMenuHost()
                .workspaceSurface(palette)
        }.padding(16).environment(\.workspacePalette,palette).foregroundStyle(palette[.text]).tint(palette[.accent]).background(palette[.canvas]).onAppear { Self.seedReminders(model); narrow = startsNarrow; configuration.calendarMode = startsMode; if startsFitted { configuration.calendarHoursShown = 24 } }
    }
    /// `--snapshot`: the week view (wide and narrow) and the day view drawn offscreen, light and dark, written to /tmp; then quits.
    @MainActor static func render(_ model: DashboardModel) async {
        for mode in ["light","dark"] {
            for (name,narrow,view) in [("week-wide",false,"week"),("week-narrow",true,"week"),("day",true,"day"),("week-fitted",false,"week")] {
                let hosting = NSHostingView(rootView:CalendarScrollPreview(model:model,startsNarrow:narrow,startsMode:view,startsFitted:name == "week-fitted"))
                let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1180,height:760),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
                window.isReleasedWhenClosed = false; window.contentView = hosting
                window.appearance = NSAppearance(named:mode == "dark" ? .darkAqua : .aqua)
                window.orderFront(nil)
                try? await Task.sleep(for:.milliseconds(1500))
                hosting.layoutSubtreeIfNeeded(); hosting.displayIfNeeded()
                if let bitmap = hosting.bitmapImageRepForCachingDisplay(in:hosting.bounds) {
                    hosting.cacheDisplay(in:hosting.bounds,to:bitmap)
                    try? bitmap.representation(using:.png,properties:[:])?.write(to:EvaluationOutput.url("/tmp/missioncontrol-calendar-\(name)-\(mode).png"),options:.atomic)
                }
                window.close()
            }
        }
    }
    /// Made-up dated reminders: date-only and timed. Ticking one saves in memory only; nothing reaches Reminders.
    @MainActor static func seedReminders(_ model: DashboardModel) {
        let calendar = Calendar.current, today = calendar.startOfDay(for:.now)
        let list = SourceOption(id:"fictional-reminders",title:"Personal",account:"Preview",writable:true,color:SourceRGB(red:0.98,green:0.62,blue:0.15))
        func item(_ title: String,_ days: Int,_ hour: Int?) -> TaskItem {
            let day = calendar.date(byAdding:.day,value:days,to:today)!
            return TaskItem(id:"preview-" + title,listID:list.id,title:title,due:hour.map { calendar.date(bySettingHour:$0,minute:30,second:0,of:day)! } ?? day,hasTime:hour != nil,sourceLabel:list.title,writable:true,recurring:false)
        }
        model.previewReminderCompletion = { _ in try await Task.sleep(for:.milliseconds(250)) }
        model.reminderData = ReminderSnapshot(sources:[list],reminders:[item("Return library books",0,nil),item("Email tutor",1,nil),item("Collect parcel",1,16),item("Call home",-1,20),item("Buy printer paper",2,12)])
    }
    static func snapshot(_ range: DateInterval) -> CalendarSnapshot {
        let calendar = Calendar.current
        let sources = [SourceOption(id:"fictional-study",title:"Study",account:"Preview",writable:false,color:SourceRGB(red:0.96,green:0.27,blue:0.27)),
                       SourceOption(id:"fictional-home",title:"Home",account:"Preview",writable:false,color:SourceRGB(red:0.39,green:0.78,blue:0.33)),
                       SourceOption(id:"fictional-club",title:"Clubs",account:"Preview",writable:false,color:SourceRGB(red:0.25,green:0.56,blue:0.97))]
        // Starts a week early so multi-day events already under way overlap the range, as a real load returns them.
        var events: [AgendaEvent] = [], day = calendar.date(byAdding:.day,value:-7,to:calendar.startOfDay(for:range.start))!
        while day < range.end {
            func add(_ hour: Int,_ minute: Int,_ length: Int,_ title: String,_ source: Int = 0,allDay: Bool = false,days: Int = 1,place: String = "") {
                let start = allDay ? day : calendar.date(bySettingHour:hour,minute:minute,second:0,of:day)!
                let end = allDay ? calendar.date(byAdding:.day,value:days,to:day)! : start.addingTimeInterval(Double(length)*60)
                events.append(AgendaEvent(id:"preview-\(title)-\(start.timeIntervalSince1970)",calendarID:sources[source].id,title:title,start:start,end:end,allDay:allDay,location:place,sourceLabel:sources[source].title))
            }
            let weekday = calendar.component(.weekday,from:day), date = day.formatted(.dateTime.day().month(.abbreviated))
            if (2...6).contains(weekday) { add(9,0,30,"Planning " + date) }
            if weekday == 2 || weekday == 4 { add(10,30,90,"Lecture",place:"Hall B") }
            if weekday == 3 { add(9,30,120,"Room cleaning",1); add(10,0,45,"Supervision") }
            if weekday == 3 || weekday == 5 { add(14,0,120,"Lab session",place:"Room 2.14") }
            if weekday == 6 { add(18,0,60,"Football",2) }
            if weekday == 7 { add(11,0,90,"Brunch " + date,1); add(12,30,120,"Graduands' lunch with the Warden",2,place:"Dining hall") }
            if weekday == 5 { add(0,0,0,"Field trip",2,allDay:true,days:4) }
            if weekday == 7 { add(0,0,0,"Water plants",1,allDay:true) }
            if weekday == 6 { add(0,0,0,"Parents visiting",1,allDay:true,days:4) }
            if calendar.component(.day,from:day) == 1 { add(0,0,0,"Month start",allDay:true) }
            day = calendar.date(byAdding:.day,value:1,to:day)!
        }
        return CalendarSnapshot(sources:sources,events:events.filter { $0.start < range.end && $0.end > range.start })
    }
}
#endif
