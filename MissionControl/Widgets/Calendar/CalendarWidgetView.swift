import SwiftUI

struct CalendarWidgetView: View {
    @Environment(\.workspacePalette) private var palette
    @Bindable var model: DashboardModel
    @Binding var configuration: WidgetConfiguration
    var widgetID: UUID? = nil
    #if DEBUG
    var previewFixture: CalendarDragFixture? = nil
    var previewSnapshot: ((DateInterval) -> CalendarSnapshot)? = nil
    #endif
    @State private var snapshot = CalendarSnapshot(sources:[],events:[])
    @State private var loading = false
    @State private var error: String?
    @State private var updated: Date?
    @State private var showDatePicker = false
    @State private var selectedEvent: CalendarEventSelection?
    @State private var focusRequest = 0
    @State private var timelineSpace = UUID().uuidString
    @State private var dragCapture: CalendarEventDragCapture?
    @State private var pendingMove: AgendaEvent?
    @State private var moveError: String?
    @State private var mounted = false
    @State private var timelinePosition = ScrollPosition()
    @State private var timelineWidth = 0.0
    @State private var timelineHeight = 0.0
    @State private var weekStrip: Date?
    @State private var leadingIndex = 0
    /// The leading column when scrolling last rested; the all-day band is sized to the days from here.
    @State private var bandLeading = 0
    @State private var scrolling = false
    @State private var placedLeading: Date?
    @State private var writtenDate: Date?
    @State private var placement = 0
    private var calendar: Calendar { .current }
    private var mode: String { configuration.calendarMode }
    private var motion = MotionPreference()
    @Environment(\.calendarPreviewSnapshot) private var environmentSnapshot
    @Environment(\.widgetLayout) private var layout
    private var range: DateInterval {
        // Glances always look ahead from today, whatever view the full widget was left in.
        if layout.compact { let start = calendar.startOfDay(for:.now); return DateInterval(start:start,end:calendar.date(byAdding:.day,value:7,to:start)!) }
        if mode == "month" {
            let month = calendar.dateInterval(of:.month,for:configuration.date)!
            let start = calendar.dateInterval(of:.weekOfYear,for:month.start)!.start
            return DateInterval(start:start,end:calendar.date(byAdding:.day,value:42,to:start)!)
        }
        if mode == "week" { return CalendarWeekStrip.loaded(leading:weekStrip == nil ? CalendarWeekStrip.index(of:configuration.date,from:stripStart) : leadingIndex,start:stripStart) }
        let start = calendar.startOfDay(for:configuration.date)
        return DateInterval(start:start,end:calendar.date(byAdding:.day,value:mode == "day" ? 1 : 7,to:start)!)
    }
    private var stripStart: Date { weekStrip ?? CalendarWeekStrip.start(around:configuration.date) }
    /// The days share the width left beside the pinned hour gutter.
    private var daysWidth: Double { max(0,timelineWidth-CalendarTimelineFocus.gutter) }
    private var weekColumnWidth: Double { CalendarTimelineFocus.weekColumnWidth(available:max(1,daysWidth)) }
    private var hourHeight: Double { CalendarTimelineFocus.hourHeight(hoursShown:configuration.calendarHoursShown,viewport:timelineHeight) }
    private var visibleColumns: Int { CalendarWeekStrip.visibleColumns(viewport:daysWidth,columnWidth:weekColumnWidth) }
    private var dateTitle: String {
        if mode == "month" { return configuration.date.formatted(.dateTime.month(.wide).year()) }
        if mode == "week", weekStrip != nil, timelineWidth > 0 {
            let first = CalendarWeekStrip.day(leadingIndex,from:stripStart), last = CalendarWeekStrip.day(leadingIndex+visibleColumns-1,from:stripStart)
            return first < last ? (first..<last).formatted(.interval.day().month(.abbreviated)) : first.formatted(.dateTime.weekday(.abbreviated).day().month(.wide))
        }
        return configuration.date.formatted(.dateTime.weekday(.abbreviated).day().month(.wide))
    }
    private var events: [AgendaEvent] {
        snapshot.events.filter { !configuration.sourceExclusions.contains($0.calendarID) }.map { event in
            pendingMove?.id == event.id ? pendingMove! : event
        } + CalendarReminderEvents.events(Array(reminders.values),in:range)
    }
    /// Dated reminders shown in Day and Week, by their stand-in event's ID. They follow the lists chosen in
    /// Settings → Sources; a ticked one leaves at once.
    private var reminders: [String:TaskItem] {
        guard mode == "day" || mode == "week", !layout.compact, configuration.calendarShowsReminders != false else { return [:] }
        let shown = model.visibleReminders.filter { $0.due != nil && !model.completedReminderIDs.contains($0.id) }
        return Dictionary(shown.map { (CalendarReminderEvents.prefix+$0.id,$0) },uniquingKeysWith:{ first,_ in first })
    }
    private func ticks(_ events: [AgendaEvent]) -> [String:CalendarTick] {
        let reminders = self.reminders, read = ProcessInfo.processInfo.arguments.contains("--sample")
        return Dictionary(events.compactMap { event in
            reminders[event.id].map { (event.id,model.completingReminderIDs.contains($0.id) ? .completing : $0.writable && !read ? .open : .locked) }
        },uniquingKeysWith:{ first,_ in first })
    }
    private func complete(_ event: AgendaEvent) { if let item = reminders[event.id] { model.complete(item) } }
    var body: some View {
        Group {
            if layout.compact { glance } else { full }
        }.padding(16).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .widgetMenu("Calendar",health:SourceHealth(lastSuccess:updated,error:error,loading:loading)) { menuItems }
            .onAppear { mounted=true; returnToToday() }
            .onDisappear { mounted=false; dragCapture=nil }
            .onChange(of:widgetID) { dragCapture=nil; returnToToday() }
            .onChange(of:model.inference.activeID) { dragCapture=nil }
            .onChange(of:model.sourceRevision) { dragCapture=nil }
            .onChange(of:configuration.calendarMode) { dragCapture=nil }
            .onChange(of:configuration.sourceExclusions) { dragCapture=nil }
            .task(id:"\(range.start.timeIntervalSince1970):\(range.end.timeIntervalSince1970):\(model.widgetCalendars.revision)") { await load() }
            .onChange(of:configuration.date) { showDatePicker = false; dragCapture=nil }
            .sheet(item:$selectedEvent) { NativeItemEditor(model:model,target:$0.reminder.map { .reminder($0) } ?? .event($0.event)) }
            .alert("Calendar move",isPresented:Binding(get:{ moveError != nil },set:{ if !$0 { moveError=nil } })) {
                Button("OK",role:.cancel) { moveError=nil }
            } message: { Text(moveError ?? "") }
    }
    /// What's left of today, then the coming days: a date and the next events, more of them as the widget grows.
    private var glance: some View {
        let now = Date.now
        func key(_ event: AgendaEvent) -> (Date, Int, Date) { (calendar.startOfDay(for:max(event.start,now)), event.allDay ? 0 : 1, event.start) }
        let ahead = events.filter { $0.end > now }.sorted { key($0) < key($1) }
        // Two-row sizes keep to today and the next day that has something on; a tall one shows the week.
        let horizon = ahead.first.flatMap { calendar.date(byAdding:.day,value:calendar.isDateInToday(key($0).0) ? 2 : 1,to:key($0).0) }
        let upcoming = layout.short ? ahead.filter { key($0).0 < horizon ?? .distantFuture } : ahead
        return VStack(alignment:.leading,spacing:layout == .small ? 8 : 10) {
            // A small widget has no room for the medium one's date block, so the day leads its list.
            if layout == .small {
                Text(now.formatted(.dateTime.weekday(.wide).day()).uppercased()).font(.system(size:10.5,weight:.bold)).tracking(1).foregroundStyle(palette[.accent]).lineLimit(1)
            }
            HStack(alignment:.top,spacing:16) {
                if layout == .medium {
                    VStack(alignment:.leading,spacing:0) {
                        Text(now.formatted(.dateTime.weekday(.wide)).uppercased()).font(.system(size:10.5,weight:.bold)).tracking(1).foregroundStyle(palette[.accent]).lineLimit(1)
                        Text(now.formatted(.dateTime.day())).font(.system(size:38,weight:.semibold,design:.rounded)).monospacedDigit()
                        Text(now.formatted(.dateTime.month(.wide))).font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(width:78,alignment:.leading)
                }
                GlanceRows(items:upcoming,rowHeight:layout == .tall ? 40 : 32,empty:"Nothing else this week.",scrolls:layout == .tall) { event in glanceRow(event,now:now) }
            }
        }
    }
    /// The right-click menu. Day, Week and Month keep their date line in the widget, so only Agenda
    /// steers from here; glances always look ahead from today.
    @ViewBuilder private var menuItems: some View {
        Button("New event…") { model.newNativeItem(.event,date:layout.compact ? .now : configuration.date) }.disabled(model.writing)
        if !layout.compact {
            if mode == "agenda" {
                Button("Today",action:returnToToday)
                Button("Go to date…") { showDatePicker = true }
            }
            Picker("View",selection:$configuration.calendarMode) {
                Text("Agenda").tag("agenda"); Text("Day").tag("day"); Text("Week").tag("week"); Text("Month").tag("month")
            }
            if mode == "day" || mode == "week" {
                Toggle("Show reminders",isOn:Binding(get:{ configuration.calendarShowsReminders != false },set:{ configuration.calendarShowsReminders = $0 ? nil : false }))
                Picker("Hours shown",selection:$configuration.calendarHoursShown) {
                    Text("Standard").tag(Int?.none)
                    ForEach(CalendarTimelineFocus.hoursShownChoices,id:\.self) { hours in Text(hours == 24 ? "Whole day" : "\(hours) hours").tag(Int?.some(hours)) }
                }
            }
            Menu("Calendars") {
                Button("Show all") { configuration.sourceExclusions = [] }
                Divider()
                ForEach(snapshot.sources) { source in
                    Toggle(source.displayLabel,isOn:Binding(get:{ !configuration.sourceExclusions.contains(source.id) },set:{ enabled in if enabled { configuration.sourceExclusions.remove(source.id) } else { configuration.sourceExclusions.insert(source.id) } }))
                }
            }
        }
    }
    private func glanceRow(_ event: AgendaEvent, now: Date) -> some View {
        let day = calendar.startOfDay(for:max(event.start,now))
        let when = event.allDay ? "All day" : event.start <= now ? "Now · until " + event.end.formatted(date:.omitted,time:.shortened) : event.start.formatted(date:.omitted,time:.shortened)
        let dayLabel = calendar.isDateInToday(day) ? nil : calendar.isDateInTomorrow(day) ? "Tomorrow" : day.formatted(.dateTime.weekday(.abbreviated).day())
        return Button { select(event) } label: {
            HStack(alignment:.top,spacing:7) {
                RoundedRectangle(cornerRadius:2).fill(color(event)).frame(width:3)
                VStack(alignment:.leading,spacing:2) {
                    Text(event.title).font(.callout.weight(.medium)).lineLimit(layout == .tall ? 2 : 1)
                    Text([dayLabel,when].compactMap { $0 }.joined(separator:" · ")).font(.caption).foregroundStyle(event.start <= now && !event.allDay ? palette[.accent] : .secondary).lineLimit(1)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).help(event.title + (event.location.isEmpty ? "" : " · " + event.location))
    }
    private var full: some View {
        VStack(alignment:.leading,spacing:12) {
            // Day, Week and Month keep their date line; Agenda is a list of days and steers from the menu.
            if mode != "agenda" {
                HStack(spacing:8) {
                    Button { showDatePicker.toggle() } label: {
                        HStack(spacing:4) { Text(dateTitle).font(.callout.weight(.medium)); Image(systemName:"chevron.down").font(.caption2) }
                    }.help("Choose calendar date").accessibilityLabel("Choose calendar date").popover(isPresented:$showDatePicker) { datePicker }
                    Spacer(minLength:4)
                    Button { navigate(-1) } label: { Image(systemName:"chevron.left") }.help("Previous calendar period").accessibilityLabel("Previous calendar period")
                    Button(mode == "day" || mode == "week" ? "Now" : "Today",action:returnToToday)
                    Button { navigate(1) } label: { Image(systemName:"chevron.right") }.help("Next calendar period").accessibilityLabel("Next calendar period")
                }.buttonStyle(.borderless).controlSize(.small)
            }
            if mode == "month" { monthView }
            else if mode == "day" || mode == "week" { timelineView }
            else { agendaView }
        }
        // Agenda has no date button, so the menu's Go to date opens here.
        .popover(isPresented:mode == "agenda" ? $showDatePicker : .constant(false),arrowEdge:.top) { datePicker }
    }
    private var datePicker: some View {
        DatePicker("Calendar date",selection:$configuration.date,displayedComponents:.date).datePickerStyle(.graphical).labelsHidden().padding(12)
    }
    private func returnToToday() {
        configuration.date = .now
        focusRequest += 1
    }
    private func load() async {
        loading = true; defer { loading = false }
        do {
            let value: CalendarSnapshot
            #if DEBUG
            if let previewSnapshot = previewSnapshot ?? environmentSnapshot { value = previewSnapshot(range) }
            else if let previewFixture { value = try await model.eventKit.calendarDragSnapshot(previewFixture,range:range) }
            else { value = ProcessInfo.processInfo.arguments.contains("--sample") ? model.calendarData : try await model.widgetCalendars.load(range) }
            #else
            value = ProcessInfo.processInfo.arguments.contains("--sample") ? model.calendarData : try await model.widgetCalendars.load(range)
            #endif
            try Task.checkCancellation(); snapshot = value; error = nil; updated = .now
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }
    private func navigate(_ direction: Int) {
        // Week arrows scroll the strip by seven days from wherever it rests.
        if mode == "week", let placed = placedLeading, timelineWidth > 0 {
            let leading = CalendarWeekStrip.day(leadingIndex+7*direction,from:stripStart)
            advanceDate(CalendarWeekStrip.index(of:leading,from:placed),leading:leading)
            showWeek(from:leading,animated:true)
            return
        }
        configuration.date = calendar.date(byAdding:mode == "month" ? .month : .day,value:direction * (mode == "week" ? 7 : 1),to:configuration.date)!
    }
    /// Outside date changes, Now and view switches place the timeline; scrolling never refocuses it.
    private func placeTimeline() {
        guard timelineWidth > 0, mode == "day" || mode == "week" else { return }
        let week = mode == "week", visible = week ? visibleColumns : 1
        let leading = week ? CalendarWeekStrip.leading(for:configuration.date,visible:visible) : calendar.startOfDay(for:configuration.date)
        let shown = DateInterval(start:leading,end:CalendarWeekStrip.day(visible,from:leading))
        let focus = focusRequest > 0 && shown.contains(.now) ? max(calendar.dateInterval(of:.hour,for:.now)!.start.addingTimeInterval(-3600),calendar.startOfDay(for:.now)) : CalendarTimelineFocus.hour(on:leading,now:.now,events:events)
        guard week else { timelinePosition.scrollTo(y:CalendarTimelineFocus.offset(focus,hourHeight:hourHeight)); return }
        placedLeading = leading
        showWeek(from:leading,y:CalendarTimelineFocus.offset(focus,hourHeight:hourHeight))
    }
    private func showWeek(from leading: Date, y: Double? = nil, animated: Bool = false) {
        var index = CalendarWeekStrip.index(of:leading,from:stripStart)
        if weekStrip == nil || !CalendarWeekStrip.comfortable(index,visible:visibleColumns) {
            weekStrip = CalendarWeekStrip.start(around:leading); index = CalendarWeekStrip.index(of:leading,from:stripStart)
        } else if animated {
            bandLeading = index
            withAnimation { timelinePosition.scrollTo(x:Double(index)*(weekColumnWidth+8)) }
            return
        }
        leadingIndex = index; bandLeading = index
        let x = Double(index)*(weekColumnWidth+8)
        if let y { timelinePosition.scrollTo(point:CGPoint(x:x,y:y)) } else { timelinePosition.scrollTo(x:x) }
    }
    /// Once scrolling rests, the remembered date moves with the strip so it keeps its place on screen.
    private func settleWeek() {
        guard mode == "week", dragCapture == nil, let placed = placedLeading else { return }
        bandLeading = leadingIndex
        let leading = CalendarWeekStrip.day(leadingIndex,from:stripStart), moved = CalendarWeekStrip.index(of:leading,from:placed)
        if moved != 0 { advanceDate(moved,leading:leading) }
        if !CalendarWeekStrip.comfortable(leadingIndex,visible:visibleColumns) { showWeek(from:leading) }
    }
    private func advanceDate(_ days: Int, leading: Date) {
        let date = calendar.date(byAdding:.day,value:days,to:configuration.date)!
        placedLeading = leading; writtenDate = date; configuration.date = date
    }
    /// Rebuilt whenever scrolling crosses a column, so each day's bounds come from one walk along the strip.
    private func timelineColumns(_ indices: Range<Int>, from start: Date, events: [AgendaEvent]) -> [CalendarTimelineColumn] {
        guard !indices.isEmpty else { return [] }
        let bounds = (indices.lowerBound...indices.upperBound).map { CalendarWeekStrip.day($0,from:start) }
        let nearby = events.filter { $0.start < bounds.last! && $0.end >= bounds[0] }
        return zip(indices,zip(bounds,bounds.dropFirst())).map { index,day in
            let interval = DateInterval(start:day.0,end:day.1)
            return CalendarTimelineColumn(id:index,day:day.0,events:nearby.filter { DateRules.overlaps($0,interval:interval) })
        }
    }
    private func colors(_ events: [AgendaEvent]) -> [String:Color] {
        Dictionary(events.map { ($0.calendarID,color($0)) },uniquingKeysWith:{ first,_ in first })
    }
    private func color(_ event: AgendaEvent) -> Color {
        let source = snapshot.sources.first { $0.id == event.calendarID } ?? (CalendarReminderEvents.isReminder(event) ? model.reminderData.sources.first { $0.id == event.calendarID } : nil)
        return DashboardView(model:model).sourceColor(event.calendarID,explicit:source?.color)
    }
    private func dayEvents(_ date: Date) -> [AgendaEvent] { events.filter { DateRules.overlaps($0,day:date) } }
    private func select(_ event: AgendaEvent) { guard pendingMove == nil else { return }; selectedEvent = CalendarEventSelection(event:event,reminder:reminders[event.id]) }
    private func canDrag(_ event: AgendaEvent) -> Bool {
        !model.writing && !model.assistant.busy && pendingMove == nil && !event.allDay && !CalendarReminderEvents.isReminder(event) && !ProcessInfo.processInfo.arguments.contains("--sample") && snapshot.sources.contains(where:{ $0.id == event.calendarID && $0.writable })
    }
    private func beginDrag(_ event: AgendaEvent) {
        guard dragCapture == nil, canDrag(event) else { return }
        dragCapture = CalendarEventDragCapture(event:event,account:model.inference.activeID,sourceRevision:model.sourceRevision,widgetID:widgetID,date:configuration.date,mode:mode,exclusions:configuration.sourceExclusions)
    }
    private func dragStillValid(_ capture: CalendarEventDragCapture) -> Bool {
        mounted && capture.account == model.inference.activeID && capture.sourceRevision == model.sourceRevision && capture.widgetID == widgetID && capture.date == configuration.date && capture.mode == mode && capture.exclusions == configuration.sourceExclusions
    }
    private func move(_ event: AgendaEvent, to start: Date?) {
        let capture = dragCapture; dragCapture=nil
        guard let capture, capture.event.id == event.id, dragStillValid(capture), canDrag(event), let start, start != event.start else { return }
        var preview=event; preview.start=start; preview.end=start.addingTimeInterval(event.end.timeIntervalSince(event.start))
        pendingMove=preview
        Task { @MainActor in
            defer { pendingMove=nil }
            do {
                try await model.moveCalendarEvent(capture.event,to:start,valid:{ dragStillValid(capture) })
                await load()
            } catch { await load(); moveError=error.localizedDescription }
        }
    }
    private func eventButton(_ event: AgendaEvent) -> some View {
        Button { select(event) } label: {
            HStack(alignment:.top,spacing:7) {
                RoundedRectangle(cornerRadius:2).fill(color(event)).frame(width:3)
                VStack(alignment:.leading,spacing:4) {
                    if !event.allDay { Text(event.start.formatted(date:.omitted,time:.shortened) + " – " + event.end.formatted(date:.omitted,time:.shortened)).font(.caption).foregroundStyle(.secondary) }
                    Text(event.title).font(.callout.weight(.medium)).lineLimit(3)
                    if !event.location.isEmpty { Text(event.location).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    Text(snapshot.sources.first(where:{ $0.id == event.calendarID })?.displayLabel ?? event.sourceLabel).font(.caption2).foregroundStyle(color(event)).lineLimit(1)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.padding(.vertical,5).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    @ViewBuilder private var agendaView: some View {
        GeometryReader { geo in
            let columns = Int((geo.size.width+16)/236)
            if columns > 1 { agendaColumns(columns) } else { agendaList }
        }
    }
    /// Wide tiles: today, then the next days that have events, side by side; a long column scrolls.
    private func agendaColumns(_ count: Int) -> some View {
        let days = (0..<7).map { calendar.date(byAdding:.day,value:$0,to:range.start)! }
        let shown = Array(days.enumerated().filter { $0.offset == 0 || !dayEvents($0.element).isEmpty }.map(\.element).prefix(count))
        return HStack(alignment:.top,spacing:16) {
            ForEach(shown,id:\.self) { day in
                let items = dayEvents(day)
                VStack(alignment:.leading,spacing:8) {
                    Text(day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)).uppercased()).font(.system(size:10.5,weight:.bold)).tracking(1).foregroundStyle(calendar.isDateInToday(day) ? palette[.accent] : Color.secondary).lineLimit(1)
                    ScrollView {
                        VStack(alignment:.leading,spacing:8) {
                            if items.isEmpty { Text("Nothing scheduled").font(.callout).foregroundStyle(.secondary) }
                            ForEach(items.filter(\.allDay)) { eventButton($0) }
                            ForEach(items.filter { !$0.allDay }) { eventButton($0) }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.scrollEdgeFade()
                }.frame(maxWidth:.infinity,alignment:.topLeading)
            }
        }.frame(maxHeight:.infinity,alignment:.top)
    }
    private var agendaList: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:12) {
                ForEach(0..<7,id:\.self) { offset in
                    let day = calendar.date(byAdding:.day,value:offset,to:range.start)!, items = dayEvents(day)
                    // One row per day: a multi-day event repeats under each day with the same ID,
                    // and a lazy stack draws a repeated ID once, leaving blank rows elsewhere.
                    VStack(alignment:.leading,spacing:12) {
                        Text(day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))).font(.subheadline.weight(.semibold))
                        if items.isEmpty { Text("Nothing scheduled").font(.callout).foregroundStyle(.secondary) }
                        ForEach(items.filter(\.allDay)) { eventButton($0) }
                        ForEach(items.filter { !$0.allDay }) { eventButton($0) }
                        Divider()
                    }
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.scrollEdgeFade()
    }
    private var monthView: some View {
        GeometryReader { geo in
            let height = max(64,(geo.size.height-28)/6)
            VStack(spacing:4) {
                HStack { ForEach(0..<7,id:\.self) { i in Text(calendar.veryShortStandaloneWeekdaySymbols[(calendar.firstWeekday-1+i)%7]).font(.caption.weight(.semibold)).frame(maxWidth:.infinity) } }
                ScrollView {
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),count:7),spacing:4) {
                        ForEach(0..<42,id:\.self) { offset in
                            let date = calendar.date(byAdding:.day,value:offset,to:range.start)!, items = dayEvents(date)
                            VStack(alignment:.leading,spacing:4) {
                                Button { configuration.date = date; configuration.calendarMode = "day" } label: {
                                    Text(date.formatted(.dateTime.day())).font(.caption.weight(.semibold)).foregroundStyle(calendar.isDateInToday(date) ? Color.accentColor : Color.primary)
                                }.buttonStyle(.plain).accessibilityLabel("Open " + date.formatted(date:.complete,time:.omitted))
                                ForEach(items.prefix(max(1,Int((height-28)/21)))) { event in Button { select(event) } label: { Text(event.title).font(.caption2).lineLimit(1).frame(maxWidth:.infinity,alignment:.leading).padding(3).background(color(event).opacity(0.12),in:RoundedRectangle(cornerRadius:3)) }.buttonStyle(.plain) }
                                if items.count > max(1,Int((height-28)/21)) { Text("+\(items.count-max(1,Int((height-28)/21))) more").font(.caption2).foregroundStyle(.secondary) }
                                Spacer(minLength:0)
                            }.padding(6).frame(maxWidth:.infinity).frame(height:height).background(Color.primary.opacity(0.025),in:RoundedRectangle(cornerRadius:5))
                                .opacity(calendar.component(.month,from:date) == calendar.component(.month,from:configuration.date) ? 1 : 0.45)
                        }
                    }
                }.scrollEdgeFade()
            }
        }
    }
    private var timelineView: some View {
        GeometryReader { geometry in
            let week = mode == "week", events = self.events, gutter = CalendarTimelineFocus.gutter
            let width = week ? weekColumnWidth : CalendarTimelineFocus.columnWidth(available:max(1,geometry.size.width-gutter),days:1)
            let indices = week ? CalendarWeekStrip.rendered(leading:leadingIndex,visible:visibleColumns) : 0..<1
            let start = week ? stripStart : calendar.startOfDay(for:configuration.date)
            let columns = timelineColumns(indices,from:start,events:events)
            // Like Calendar: the all-day band fits the days on screen when scrolling last rested, grows at
            // once if a day scrolling in needs more rows, and only shrinks back when scrolling stops.
            let lanes = CalendarAllDayRows.lanes(events)
            let rested = week ? DateInterval(start:CalendarWeekStrip.day(bandLeading,from:start),end:CalendarWeekStrip.day(bandLeading+visibleColumns,from:start)) : DateInterval(start:start,end:CalendarWeekStrip.day(1,from:start))
            let passing = DateInterval(start:CalendarWeekStrip.day(leadingIndex,from:start),end:CalendarWeekStrip.day(leadingIndex+visibleColumns+1,from:start))
            let needed = max(CalendarAllDayRows.needed(lanes,events:events,interval:rested),week && (scrolling || leadingIndex != bandLeading) ? CalendarAllDayRows.needed(lanes,events:events,interval:passing) : 0)
            let rows = min(CalendarAllDayRows.most,needed), barRows = CalendarAllDayRows.shown(needed)
            // Measured against the header as it is now, so "Whole day" fits exactly whatever the all-day band holds.
            let header = CalendarDayHeader.labelHeight+8+(rows > 0 ? 6+CalendarAllDayRows.height(rows:rows) : 0)
            let hourHeight = CalendarTimelineFocus.hourHeight(hoursShown:configuration.calendarHoursShown,viewport:geometry.size.height,header:header)
            let inset = Double(indices.lowerBound)*(width+8)
            let today = CalendarWeekStrip.index(of:.now,from:start)
            ScrollView(week ? [.horizontal,.vertical] : .vertical) {
                LazyVStack(alignment:.leading,spacing:0,pinnedViews:[.sectionHeaders]) {
                    Section {
                        HStack(alignment:.top,spacing:0) {
                            CalendarHourGutter(day:week ? calendar.startOfDay(for:.now) : start,hourHeight:hourHeight,showsNow:week ? (leadingIndex-1...leadingIndex+visibleColumns).contains(today) : calendar.isDateInToday(start))
                                .frame(width:gutter).background(CalendarPinnedSurface()).calendarPinnedLeading()
                            HStack(alignment:.top,spacing:8) {
                                ForEach(columns) { column in
                                    let timed = column.events.filter { !$0.allDay }
                                    CalendarDayTimeline(events:timed,day:column.day,colors:colors(timed),movable:Set(timed.filter(canDrag).map(\.id)),ticks:ticks(timed),columnWidth:width,hourHeight:hourHeight,visibleDays:week ? 7 : 1,range:range,widgetID:widgetID,coordinateSpace:timelineSpace,activeDragID:dragCapture?.event.id,select:select,complete:complete,beginDrag:beginDrag,move:move)
                                        .equatable().frame(width:width)
                                        .zIndex(column.events.contains(where:{ $0.id == dragCapture?.event.id }) ? 1 : 0)
                                }
                            }.coordinateSpace(name:timelineSpace).padding(.leading,inset)
                        }.padding(.bottom,CalendarTimelineFocus.gridMargin)
                    } header: {
                        HStack(alignment:.top,spacing:0) {
                            CalendarHeaderCorner(rows:rows).frame(width:gutter).background(CalendarPinnedSurface()).calendarPinnedLeading()
                            HStack(alignment:.top,spacing:8) {
                                ForEach(columns) { column in
                                    let pieces = allDayPieces(column,lanes:lanes,start:start)
                                    CalendarDayHeader(day:column.day,today:calendar.isDateInToday(column.day),pieces:pieces,colors:colors(pieces.map(\.event)),ticks:ticks(pieces.map(\.event)),rows:rows,barRows:barRows,width:width,select:select,complete:complete,showAll:{ configuration.date = column.day; configuration.calendarMode = "agenda" })
                                        .equatable().frame(width:width,alignment:.leading)
                                }
                            }.padding(.leading,inset)
                                // Titles sit in their own layer, at the start of the part of each bar that is on screen,
                                // and glide along as days scroll past, so a long event's name is never off the edge.
                                .overlay(alignment:.topLeading) {
                                    if rows > 0 {
                                        let shown = week ? leadingIndex..<leadingIndex+visibleColumns : 0..<1
                                        CalendarAllDayTitles(titles:allDayTitles(columns,lanes:lanes,barRows:barRows,shown:shown,start:start),colors:colors(events.filter(\.allDay)),width:width)
                                            .animation(motion.animation(.smooth(duration:0.3)),value:leadingIndex)
                                    }
                                }
                        }.padding(.top,2).padding(.bottom,6).frame(maxWidth:.infinity,alignment:.leading)
                            .background(CalendarPinnedSurface())
                            .overlay(alignment:.bottom) { Rectangle().fill(Color.primary.opacity(0.1)).frame(height:1) }
                    }
                }.frame(width:gutter+Double(week ? CalendarWeekStrip.days : 1)*(width+8)-8,alignment:.leading)
                    .animation(motion.animation(.smooth(duration:0.3)),value:rows)
            }
            .scrollPosition($timelinePosition)
            // A sideways scroll comes to rest on a day, never part-way through one.
            .scrollTargetBehavior(CalendarDaySnap(step:week ? width+8 : 0))
            // The day header is pinned at the top, so only the hours below fade.
            .scrollEdgeFade(edges:.bottom)
            // A four-year strip's scroller thumb is a sliver that jumps months; scrolling and the arrows suffice.
            .scrollIndicators(.never,axes:.horizontal)
            .onScrollGeometryChange(for:Int.self) { week ? Int(($0.contentOffset.x/(width+8)).rounded()) : 0 } action: { _,leading in if week { leadingIndex = leading } }
            .onScrollPhaseChange { _,phase in scrolling = phase != .idle; if phase == .idle { settleWeek() } }
            // One even sheet under the grid, the same colour as the pinned header and gutter, so on a glass
            // tile they don't stand out as slabs.
            .background(CalendarPinnedSurface()).clipShape(RoundedRectangle(cornerRadius:10,style:.continuous))
        }
        .onGeometryChange(for:CGSize.self) { $0.size } action: { timelineWidth = $0.width; timelineHeight = $0.height }
        .task(id:"\(mode):\(focusRequest):\(placement):\(timelineWidth > 0):\(configuration.calendarHoursShown ?? 0)") { await Task.yield(); placeTimeline() }
        // For scrolling that reports no phases (a plain mouse wheel): settle once the strip has stopped crossing days.
        .task(id:leadingIndex) { try? await Task.sleep(for:.milliseconds(500)); if !Task.isCancelled, !scrolling { settleWeek() } }
        .onChange(of:configuration.date) { _,date in if date == writtenDate { writtenDate = nil } else { placement += 1 } }
        .onChange(of:timelineWidth) { old,_ in if old > 0, mode == "week", let placedLeading { showWeek(from:placedLeading) } }
    }
    /// A day's share of each all-day event: which row it keeps and whether the bar starts or ends here.
    private func allDayPieces(_ column: CalendarTimelineColumn, lanes: [String:Int], start: Date) -> [CalendarAllDayPiece] {
        let next = CalendarWeekStrip.day(column.id+1,from:start)
        return column.events.filter(\.allDay).map { event in
            CalendarAllDayPiece(event:event,lane:lanes[event.id] ?? 0,starts:event.start >= column.day,ends:event.end <= next)
        }
    }
    /// One title per all-day event near the screen, spanning the days of it that are on screen
    /// (all of its built days when none are), so the name starts where the bar can be seen.
    private func allDayTitles(_ columns: [CalendarTimelineColumn], lanes: [String:Int], barRows: Int, shown: Range<Int>, start: Date) -> [CalendarAllDayTitle] {
        guard let first = columns.first?.id, let last = columns.last?.id else { return [] }
        var seen: Set<String> = [], titles: [CalendarAllDayTitle] = []
        for column in columns {
            for event in column.events where event.allDay && !seen.contains(event.id) {
                seen.insert(event.id)
                guard let lane = lanes[event.id], lane < barRows else { continue }
                let from = max(first,CalendarWeekStrip.index(of:event.start,from:start)), to = min(last,max(from,CalendarWeekStrip.index(of:max(event.start,event.end.addingTimeInterval(-1)),from:start)))
                let visible = max(from,shown.lowerBound)...max(max(from,shown.lowerBound),min(to,shown.upperBound-1))
                let onScreen = from < shown.upperBound && to >= shown.lowerBound
                titles.append(CalendarAllDayTitle(id:event.id,calendarID:event.calendarID,title:event.title,reminder:CalendarReminderEvents.isReminder(event),lane:lane,from:onScreen ? visible.lowerBound : from,to:onScreen ? visible.upperBound : to))
            }
        }
        return titles
    }
}
private struct CalendarEventSelection: Identifiable {
    let id = UUID()
    var event: AgendaEvent
    /// Set when the item clicked is a reminder's stand-in.
    var reminder: TaskItem? = nil
}
/// A reminder's circle: click to complete it, as in the Reminders widget.
private struct CalendarReminderTick: View {
    var state: CalendarTick; var color: Color; var action: ()->Void
    var body: some View {
        Button(action:action) {
            Image(systemName:state == .completing ? "checkmark.circle.fill" : state == .locked ? "lock.circle" : "circle").font(.system(size:12,weight:.medium)).foregroundStyle(color)
                .frame(width:16,height:18).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(state != .open).help(state == .locked ? "This reminder can't be completed here" : "Complete reminder").accessibilityLabel("Complete reminder")
    }
}
private struct CalendarTimelineColumn: Identifiable {
    var id: Int; var day: Date; var events: [AgendaEvent]
}
private struct CalendarEventDragCapture {
    var event: AgendaEvent; var account: String?; var sourceRevision: Int; var widgetID: UUID?
    var date: Date; var mode: String; var exclusions: Set<String>
}
/// One day's grid and timed events. Its action closures are rebuilt with every parent update,
/// so it compares only its data: a sideways scroll that just moves the rendered window then
/// leaves unchanged days alone instead of rebuilding every column each time it crosses one.
private struct CalendarDayTimeline: View, Equatable {
    var events: [AgendaEvent]; var day: Date; var colors: [String:Color]; var movable: Set<String>
    /// Reminders among the events, and whether each can be ticked.
    var ticks: [String:CalendarTick]
    var columnWidth: Double; var hourHeight: Double; var visibleDays: Int; var range: DateInterval
    /// Compared but not shown: the action closures capture it.
    var widgetID: UUID?
    var coordinateSpace: String
    var activeDragID: String?
    var select: (AgendaEvent)->Void
    var complete: (AgendaEvent)->Void
    var beginDrag: (AgendaEvent)->Void
    var move: (AgendaEvent,Date?)->Void
    static func == (a: Self, b: Self) -> Bool {
        a.events == b.events && a.day == b.day && a.colors == b.colors && a.movable == b.movable && a.ticks == b.ticks && a.columnWidth == b.columnWidth && a.hourHeight == b.hourHeight && a.visibleDays == b.visibleDays
            && a.range == b.range && a.widgetID == b.widgetID && a.coordinateSpace == b.coordinateSpace && a.activeDragID == b.activeDragID
    }
    private var interval: DateInterval { Calendar.current.dateInterval(of:.day,for:day)! }
    private func previewStart(_ event: AgendaEvent, _ dx: Double, _ dy: Double) -> Date? {
        CalendarTimelineMove.destination(start:event.start,day:day,dx:dx,dy:dy,columnWidth:columnWidth,visibleDays:visibleDays,range:range,hourHeight:hourHeight)
    }
    var body: some View {
        let interval = self.interval, hours = Int(interval.duration/3600)
        ZStack(alignment:.topLeading) {
            // Saturday and Sunday are a shade apart, as in Calendar; weekdays tint their working hours.
            if Calendar.current.isDateInWeekend(day) { Rectangle().fill(Color.primary.opacity(0.035)).padding(.horizontal,-4) } else {
                let work = CalendarTimelineFocus.workingHours(on:day)
                Rectangle().fill(Color.accentColor.opacity(0.04)).padding(.horizontal,-4).frame(height:work.duration/3600*hourHeight).offset(y:work.start.timeIntervalSince(interval.start)/3600*hourHeight)
            }
            // Lines run through the gaps between days, so the grid reads as one sheet.
            CalendarHourLines(hours:hours,hourHeight:hourHeight).stroke(Color.primary.opacity(0.08),lineWidth:1).padding(.horizontal,-4)
            // The now line sits under the cards; the event under way is opaque, so the line never strikes through its title.
            // Ticks from midnight land on the minute, and the schedule stays the same across updates. Its time is in the gutter.
            TimelineView(.periodic(from:interval.start,by:60)) { context in
                if interval.contains(context.date) && context.date < interval.end {
                    HStack(spacing:0) {
                        Circle().fill(.red).frame(width:7,height:7)
                        Rectangle().fill(.red).frame(height:1.5)
                    }.frame(height:8).offset(y:context.date.timeIntervalSince(interval.start)/3600*hourHeight-4)
                        .accessibilityLabel("Current time " + context.date.formatted(date:.omitted,time:.shortened)).allowsHitTesting(false)
                }
            }
            GeometryReader { geo in
                TimelineView(.periodic(from:interval.start,by:60)) { context in
                let status = CalendarEventStatus.resolver(events.filter { ticks[$0.id] == nil },interval:interval,now:context.date)
                ZStack(alignment:.topLeading) {
                    ForEach(CalendarTimelineLayout.segments(events,interval:interval,hourHeight:hourHeight)) { segment in
                        let height = max(CalendarTimelineFocus.minimumEventHeight,segment.end.timeIntervalSince(segment.start)/3600*hourHeight)
                        CalendarTimedEventCard(event:segment.event,color:colors[segment.event.calendarID] ?? .accentColor,height:height,status:ticks[segment.event.id] == nil ? status(segment.event) : .normal,tick:ticks[segment.event.id],movable:movable.contains(segment.event.id),coordinateSpace:coordinateSpace,select:{ select(segment.event) },complete:{ complete(segment.event) },beginDrag:{ beginDrag(segment.event) },previewStart:{ dx,dy in previewStart(segment.event,dx,dy) },move:{ dx,dy in move(segment.event,previewStart(segment.event,dx,dy)) })
                            .frame(width:max(1,geo.size.width/CGFloat(segment.lanes)-2),height:max(1,height-1))
                            .offset(x:CGFloat(segment.lane)*geo.size.width/CGFloat(segment.lanes),y:segment.start.timeIntervalSince(interval.start)/3600*hourHeight+0.5)
                            .zIndex(segment.id == activeDragID ? 1 : 0)
                    }
                }
                }
            }
        }.frame(height:CGFloat(hours)*hourHeight).contentShape(Rectangle())
    }
}
/// A day's hour lines and its left edge as one shape, rather than a row of views per hour.
private struct CalendarHourLines: Shape {
    var hours: Int; var hourHeight: Double
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for hour in 0..<max(0,hours) {
            let y = (Double(hour)*hourHeight).rounded()+0.5
            path.move(to:CGPoint(x:rect.minX,y:y)); path.addLine(to:CGPoint(x:rect.maxX,y:y))
        }
        path.move(to:CGPoint(x:rect.minX+0.5,y:rect.minY)); path.addLine(to:CGPoint(x:rect.minX+0.5,y:rect.maxY))
        return path
    }
}
/// One column of hour labels for every day, each centred on its line, with the current time in red.
private struct CalendarHourGutter: View {
    var day: Date; var hourHeight: Double; var showsNow: Bool
    var body: some View {
        let interval = Calendar.current.dateInterval(of:.day,for:day)!, hours = Int(interval.duration/3600)
        // "09:00" fits; a twelve-hour clock shows "9 AM" like Calendar.
        let short = interval.start.formatted(.dateTime.hour().minute()).count > 5
        // One tick a minute moves the red time and hides an hour label it would sit on.
        TimelineView(.periodic(from:interval.start,by:60)) { context in
            let now = context.date, elapsed = now.timeIntervalSince(Calendar.current.startOfDay(for:now))
            ZStack(alignment:.topTrailing) {
                ForEach(1..<max(1,hours),id:\.self) { hour in
                    let date = interval.start.addingTimeInterval(Double(hour)*3600)
                    Text(short ? date.formatted(.dateTime.hour()) : date.formatted(.dateTime.hour().minute())).font(.system(size:10.5,weight:.medium).monospacedDigit()).foregroundStyle(.secondary)
                        .lineLimit(1).fixedSize().frame(height:14).offset(y:Double(hour)*hourHeight-7)
                        .opacity(showsNow && abs(elapsed/3600-Double(hour))*hourHeight < 15 ? 0 : 1)
                        .help(date.formatted(date:.omitted,time:.shortened) + " " + (Calendar.current.timeZone.abbreviation(for:date) ?? ""))
                }
                if showsNow {
                    Text(short ? now.formatted(.dateTime.hour().minute()).replacingOccurrences(of:" ",with:"").lowercased().prefix(5).description : now.formatted(.dateTime.hour().minute())).font(.system(size:10,weight:.bold).monospacedDigit()).foregroundStyle(.white)
                        .lineLimit(1).fixedSize().padding(.horizontal,4).frame(height:16).background(.red,in:Capsule()).offset(x:3,y:elapsed/3600*hourHeight-8)
                        .accessibilityHidden(true)
                }
            }.padding(.trailing,7).frame(maxWidth:.infinity,alignment:.topTrailing).frame(height:Double(hours)*hourHeight,alignment:.top)
        }
    }
}
/// The gutter's share of the pinned header: empty beside the day names, "all-day" beside the band.
private struct CalendarHeaderCorner: View {
    var rows: Int
    var body: some View {
        VStack(alignment:.trailing,spacing:6) {
            Color.clear.frame(height:CalendarDayHeader.labelHeight)
            if rows > 0 {
                Text("all-day").font(.system(size:10,weight:.medium)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    .frame(height:CalendarAllDayRows.rowHeight).frame(height:CalendarAllDayRows.height(rows:rows),alignment:.top)
            }
        }.padding(.trailing,7).frame(maxWidth:.infinity,alignment:.trailing)
    }
}
/// The timeline's sheet, and what hides the grid as it scrolls under the pinned header and gutter:
/// the tile's own colour, opaque. A solid tile matches it exactly; on glass it reads as a quiet inset.
private struct CalendarPinnedSurface: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage(WorkspaceStyleKey.surface) private var surface = WorkspaceSurface.glass.rawValue
    var body: some View {
        let dark = scheme == .dark
        if surface == WorkspaceSurface.glass.rawValue && !reduceTransparency { palette[.widget].mix(with:dark ? Color(white:0.1) : .white,by:dark ? 0.45 : 0.35) } else { palette[.widget] }
    }
}
private extension View {
    /// Keeps a view at the scroll view's left edge while the days scroll sideways beneath it. A visual
    /// effect follows the scroll without any state, so it costs no view updates.
    func calendarPinnedLeading() -> some View {
        visualEffect { content,proxy in content.offset(x:max(0,-proxy.frame(in:.scrollView).minX)) }.zIndex(2)
    }
}
private struct CalendarDaySnap: ScrollTargetBehavior {
    var step: Double
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard step > 0 else { return }
        target.rect.origin.x = (target.rect.origin.x/step).rounded()*step
    }
}
private struct CalendarAllDayPiece: Equatable, Identifiable {
    var event: AgendaEvent; var lane: Int
    var starts: Bool; var ends: Bool
    var id: String { event.id }
}
/// Lets a bar reach into the gap beside its day while rows past the band stay hidden.
private struct CalendarBandClip: Shape {
    func path(in rect: CGRect) -> Path { Path(rect.insetBy(dx:-4000,dy:0)) }
}
/// An all-day event's name and the day columns (strip indices) it may run across.
private struct CalendarAllDayTitle: Equatable, Identifiable {
    var id: String; var calendarID: String; var title: String
    /// A reminder's name starts after its circle.
    var reminder: Bool
    var lane: Int; var from: Int; var to: Int
}
/// The names over the all-day bars. Positions are in the strip's own coordinates, so a title
/// keeps its identity and moves smoothly when the days it runs across change.
private struct CalendarAllDayTitles: View, Equatable {
    var titles: [CalendarAllDayTitle]; var colors: [String:Color]; var width: Double
    @Environment(\.workspacePalette) private var palette
    static func == (a: Self, b: Self) -> Bool { a.titles == b.titles && a.colors == b.colors && a.width == b.width }
    var body: some View {
        let step = CalendarAllDayRows.rowHeight+CalendarAllDayRows.spacing
        ZStack(alignment:.topLeading) {
            ForEach(titles) { title in
                Text(title.title).font(.system(size:11,weight:.semibold)).foregroundStyle((colors[title.calendarID] ?? .accentColor).mix(with:palette[.text],by:0.4)).lineLimit(1)
                    .frame(width:max(1,Double(title.to-title.from+1)*(width+8)-8-(title.reminder ? 28 : 16)),height:CalendarAllDayRows.rowHeight,alignment:.leading)
                    .offset(x:Double(title.from)*(width+8)+(title.reminder ? 23 : 10),y:CalendarDayHeader.labelHeight+6+Double(title.lane)*step)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
/// A day's name and its all-day events above the grid; compared by its data, like the grid.
private struct CalendarDayHeader: View, Equatable {
    static let labelHeight = 24.0
    var day: Date; var today: Bool; var pieces: [CalendarAllDayPiece]; var colors: [String:Color]; var ticks: [String:CalendarTick]
    /// Rows in the band (0 when no day on screen has an all-day event) and how many of them hold bars.
    var rows: Int; var barRows: Int
    var width: Double
    var select: (AgendaEvent)->Void
    var complete: (AgendaEvent)->Void
    var showAll: ()->Void
    @Environment(\.workspacePalette) private var palette
    static func == (a: Self, b: Self) -> Bool {
        a.day == b.day && a.today == b.today && a.pieces == b.pieces && a.colors == b.colors && a.ticks == b.ticks && a.rows == b.rows && a.barRows == b.barRows && a.width == b.width
    }
    var body: some View {
        let weekend = Calendar.current.isDateInWeekend(day), first = Calendar.current.component(.day,from:day) == 1
        let step = CalendarAllDayRows.rowHeight+CalendarAllDayRows.spacing
        VStack(spacing:6) {
            HStack(spacing:4) {
                Text(day.formatted(.dateTime.weekday(.abbreviated))).foregroundStyle(today ? AnyShapeStyle(palette[.accent]) : AnyShapeStyle(weekend ? .tertiary : .secondary))
                Text(day.formatted(first ? .dateTime.day().month(.abbreviated) : .dateTime.day())).fontWeight(.semibold).monospacedDigit()
                    .foregroundStyle(today ? AnyShapeStyle(.white) : AnyShapeStyle(weekend ? .secondary : .primary))
                    .padding(.horizontal,today ? 6 : 0).frame(minWidth:today ? 22 : nil,minHeight:22).background { if today { Capsule().fill(palette[.accent]) } }
            }.font(.system(size:13)).lineLimit(1).frame(maxWidth:.infinity).frame(height:Self.labelHeight)
                .accessibilityElement(children:.ignore).accessibilityLabel(day.formatted(date:.complete,time:.omitted))
            if rows > 0 {
                let hidden = pieces.filter { $0.lane >= barRows }.count
                Color.clear.frame(height:CalendarAllDayRows.height(rows:rows)).overlay(alignment:.topLeading) {
                    ZStack(alignment:.topLeading) {
                        ForEach(pieces.filter { $0.lane < barRows }) { piece in
                            // A bar that carries on reaches the middle of the gap, where its neighbour meets it.
                            let lead = piece.starts ? 1.0 : -4, trail = piece.ends ? 1.0 : -4
                            bar(piece).frame(width:max(1,width-lead-trail),height:CalendarAllDayRows.rowHeight).offset(x:lead,y:Double(piece.lane)*step)
                        }
                        if hidden > 0 {
                            Button("+\(hidden) more",action:showAll).font(.system(size:10.5,weight:.medium)).buttonStyle(.plain).foregroundStyle(.secondary)
                                .frame(height:CalendarAllDayRows.rowHeight).offset(x:7,y:Double(barRows)*step)
                        }
                    }
                }.clipShape(CalendarBandClip())
            }
        }
    }
    private func bar(_ piece: CalendarAllDayPiece) -> some View {
        let tint = colors[piece.event.calendarID] ?? .accentColor
        let shape = UnevenRoundedRectangle(topLeadingRadius:piece.starts ? 5 : 0,bottomLeadingRadius:piece.starts ? 5 : 0,bottomTrailingRadius:piece.ends ? 5 : 0,topTrailingRadius:piece.ends ? 5 : 0,style:.continuous)
        let tick = ticks[piece.event.id]
        // A reminder is a quiet grey row with its circle, as in Calendar; an event is a bar in its calendar's colour.
        return ZStack(alignment:.leading) {
            Button { select(piece.event) } label: {
                shape.fill(tick == nil ? AnyShapeStyle(tint.opacity(0.24)) : AnyShapeStyle(Color.primary.opacity(0.07))).contentShape(Rectangle())
            }.buttonStyle(.plain).help(piece.event.title).accessibilityLabel((tick == nil ? "All day, " : "Reminder, ") + piece.event.title)
            if let tick { CalendarReminderTick(state:tick,color:tint) { complete(piece.event) }.padding(.leading,4) }
        }
    }
}

// Measure against the stationary timeline, never the moving card's local bounds.
/// Today's events: finished ones fade, the one under way fills as it runs, and the next is outlined.
enum CalendarEventStatus: Equatable {
    case normal, past, next, current(Double)
    static func resolver(_ events: [AgendaEvent], interval: DateInterval, now: Date) -> (AgendaEvent) -> CalendarEventStatus {
        guard interval.contains(now) else { return { _ in .normal } }
        let timed = events.filter { !$0.allDay }
        let underway = timed.contains { $0.start <= now && now < $0.end }
        let nextID = underway ? nil : timed.filter { $0.start > now && interval.contains($0.start) }.min { $0.start < $1.start }?.id
        return { event in
            if event.allDay { return .normal }
            if event.end <= now { return .past }
            if event.start <= now { return .current(min(1, now.timeIntervalSince(event.start) / max(60, event.end.timeIntervalSince(event.start)))) }
            return event.id == nextID ? .next : .normal
        }
    }
}

private struct CalendarTimedEventCard: View {
    var event: AgendaEvent
    var color: Color
    var height: Double
    var status: CalendarEventStatus = .normal
    /// Set for a reminder: drawn as one row with its circle.
    var tick: CalendarTick? = nil
    @Environment(\.workspacePalette) private var palette
    var movable: Bool
    var coordinateSpace: String
    var select: ()->Void
    var complete: ()->Void = {}
    var beginDrag: ()->Void
    var previewStart: (Double,Double)->Date?
    var move: (Double,Double)->Void
    @GestureState private var translation = CGSize.zero
    private var moving: Bool { translation != .zero }
    private var title: String { event.title + " · " + event.start.formatted(date:.omitted,time:.shortened) }
    private var drag: some Gesture {
        DragGesture(minimumDistance:6,coordinateSpace:.named(coordinateSpace))
            .updating($translation) { value,state,transaction in transaction.disablesAnimations=true; state = value.translation }
            .onChanged { _ in beginDrag() }
            .onEnded { value in move(Double(value.translation.width),Double(value.translation.height)) }
    }
    /// Under half an hour: one line. About an hour: title, then "time · place". Longer: three lines.
    private var card: some View {
        let start = moving ? previewStart(Double(translation.width),Double(translation.height)) ?? event.start : event.start
        let time = start.formatted(date:.omitted,time:.shortened)
        let range = moving ? time : time + " – " + event.end.formatted(date:.omitted,time:.shortened)
        let detail = event.location.isEmpty ? range : range + " · " + event.location
        let current: Double? = { if case .current(let fraction) = status { return fraction }; return nil }()
        let shape = RoundedRectangle(cornerRadius:6,style:.continuous)
        // The calendar's colour, nudged towards the text colour so it reads on its own tint in light and dark.
        let ink = color.mix(with:palette[.text],by:0.4), soft = ink.opacity(0.78)
        return Group {
            if let tick {
                HStack(alignment:.center,spacing:4) {
                    CalendarReminderTick(state:tick,color:color,action:complete)
                    Text(event.title).font(.system(size:12,weight:.semibold)).foregroundStyle(ink).lineLimit(1)
                    Text(time).font(.system(size:10.5,weight:.medium)).foregroundStyle(soft).lineLimit(1).layoutPriority(-1)
                    Spacer(minLength:0)
                }.padding(.leading,-6)
            } else if height < 30 {
                // The title wins in a narrow column; the time only shows when both fit.
                ViewThatFits(in:.horizontal) {
                    HStack(alignment:.firstTextBaseline,spacing:5) {
                        Text(event.title).font(.system(size:12,weight:.semibold)).foregroundStyle(ink).lineLimit(1).fixedSize()
                        Text(time).font(.system(size:10.5,weight:.medium)).foregroundStyle(soft).lineLimit(1).fixedSize()
                        Spacer(minLength:0)
                    }
                    Text(event.title).font(.system(size:12,weight:.semibold)).foregroundStyle(ink).lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
                }.padding(.vertical,3)
            } else {
                VStack(alignment:.leading,spacing:1) {
                    Text(event.title).font(.system(size:12,weight:.semibold)).foregroundStyle(ink).lineLimit(height >= 90 ? 2 : 1)
                    if height >= 72 {
                        Text(range).font(.system(size:10.5,weight:.medium)).foregroundStyle(soft).lineLimit(1)
                        if !event.location.isEmpty { Text(event.location).font(.system(size:10.5)).foregroundStyle(soft).lineLimit(1) }
                    } else {
                        Text(detail).font(.system(size:10.5,weight:.medium)).foregroundStyle(soft).lineLimit(1)
                    }
                    Spacer(minLength:0)
                }.padding(.vertical,4)
            }
        }
        .padding(.leading,10).padding(.trailing,5).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .background {
            ZStack(alignment:.top) {
                if current != nil { palette[.widget] }
                if tick == nil { color.opacity(moving ? 0.34 : 0.22) } else { Color.primary.opacity(0.07) }
                if let current { color.opacity(0.2).frame(height:height*current).frame(maxHeight:.infinity,alignment:.top) }
            }
        }
        .overlay(alignment:.leading) { if tick == nil { Capsule().fill(color).frame(width:3).padding(.vertical,3).padding(.leading,3) } }
        .clipShape(shape)
        .overlay { if moving { shape.stroke(color,lineWidth:1.5) } else if status == .next { shape.strokeBorder(color,lineWidth:1.5) } }
        .opacity(status == .past && !moving ? 0.5 : 1)
        .shadow(color:.black.opacity(current == nil ? 0 : 0.14),radius:6,y:3)
        .contentShape(Rectangle())
    }
    var body: some View {
        Group {
            if movable { card.gesture(drag.exclusively(before:TapGesture().onEnded { _ in select() })) } else { card.onTapGesture(perform:select) }
        }.offset(x:translation.width,y:translation.height).zIndex(moving ? 1 : 0)
            .transaction { $0.animation=nil }
            .help(title + (movable ? " · Drag to move this occurrence; click to edit." : " · Click to edit.")).accessibilityElement(children:.ignore).accessibilityLabel(title)
            .accessibilityAddTraits(.isButton).accessibilityAction(.default) { select() }
    }
}

#if DEBUG
// An isolated live check: only UUID-marked events in its own disposable calendar.
struct CalendarDragPreview: View {
    @Bindable var model: DashboardModel
    @State private var fixture: CalendarDragFixture?
    @State private var configuration = WidgetConfiguration(calendarMode:"day")
    @State private var error: String?
    var body: some View {
        VStack(spacing:8) {
            HStack {
                Text("Disposable Calendar drag check").font(.headline)
                Spacer()
                Button("Undo move") { model.undoLatest() }.disabled(model.latestUndo != "edit" || model.writing)
                Button("Verify native times") { Task { await verify() } }
                Button("Run save-path checks") { Task {
                    do { guard let fixture else { return }; error=try await CalendarDragValidation.run(model,fixture:fixture) }
                    catch { self.error=error.localizedDescription }
                } }.disabled(model.writing)
                Button("Remove fixtures and close") { Task {
                    do { if let fixture { try await model.eventKit.removeCalendarDragFixture(fixture) }; NSApp.terminate(nil) }
                    catch { self.error=error.localizedDescription }
                } }.disabled(model.writing)
            }.padding(.horizontal,16)
            if let error { Text(error).foregroundStyle(.orange) }
            if let fixture { CalendarWidgetView(model:model,configuration:$configuration,previewFixture:fixture) }
            else { ProgressView().task {
                do { fixture=try await model.eventKit.makeCalendarDragFixture(); configuration.date=fixture!.date }
                catch { self.error=error.localizedDescription }
            } }
        }.padding(.vertical,12)
    }
    private func verify() async {
        do {
            guard let fixture else { return }
            let range=DateInterval(start:fixture.date,end:fixture.date.addingTimeInterval(4*86400))
            let value=try await model.eventKit.calendarDragSnapshot(fixture,range:range)
            let data=try JSONEncoder().encode(value)
            try data.write(to:URL(fileURLWithPath:"/tmp/missioncontrol-calendar-drag-fixtures.json"),options:.atomic)
            error="Verified \(value.events.count) disposable occurrences; native times saved in the local diagnostic."
        } catch { self.error=error.localizedDescription }
    }
}
@MainActor private enum CalendarDragValidation {
    static func run(_ model: DashboardModel, fixture: CalendarDragFixture) async throws -> String {
        let range=DateInterval(start:fixture.date,end:fixture.date.addingTimeInterval(4*86400))
        func snapshot() async throws -> CalendarSnapshot { try await model.eventKit.calendarDragSnapshot(fixture,range:range) }
        func at(_ date: Date) async throws -> AgendaEvent {
            let matches=try await snapshot().events.filter{$0.start == date}
            guard matches.count == 1 else { throw IntegrationError.verification }; return matches[0]
        }
        var checks:[String:Bool]=[:]
        func check(_ condition: Bool,_ name: String) throws { checks[name]=condition; guard condition else { throw ActionFailure.message("Failed disposable check: " + name) } }
        let start=fixture.date.addingTimeInterval(9*3600), target=start.addingTimeInterval(5.25*3600)
        let original=try await at(start), details=try await model.eventKit.editSession(.event(original)).item
        let nativeZone=try await model.eventKit.calendarDragTimeZone(fixture,event:original)
        var stale=original; stale.modified = .distantPast
        var staleRefused=false
        do { try await model.moveCalendarEvent(stale,to:target) } catch { staleRefused=true }
        try check(staleRefused,"stale displayed native revision refused")
        try check(try await at(start).id == original.id,"stale revision refusal left native event unchanged")
        var validations=0,refused=false
        do {try await model.moveCalendarEvent(original,to:target,valid:{ validations += 1; return validations < 3 })} catch {refused=true}
        try check(refused && validations == 3,"controls changed immediately before save refused")
        try check(try await at(start).id == original.id,"refused move left native time unchanged")
        try await model.moveCalendarEvent(original,to:target)
        let moved=try await at(target), saved=try await model.eventKit.editSession(.event(moved)).item
        try check(saved.start == target && saved.end.timeIntervalSince(saved.start) == details.end.timeIntervalSince(details.start),"direct move saved start and preserved duration")
        try check(saved.title == details.title && saved.notes == details.notes && saved.location == details.location && saved.timeZoneID == details.timeZoneID && saved.alarms == details.alarms && saved.availability == details.availability,"notes location timezone alerts and availability preserved")
        try check(try await model.eventKit.calendarDragTimeZone(fixture,event:moved) == nativeZone,"native floating or explicit timezone representation preserved")
        _=try await model.undoAssistantAppleChange()
        try check(try await at(start).end == original.end,"direct move Undo restored original native time")
        let repeatedStart=fixture.date.addingTimeInterval(11*3600), repeatedTarget=repeatedStart.addingTimeInterval(2.25*3600)
        let repeated=try await at(repeatedStart)
        try await model.moveCalendarEvent(repeated,to:repeatedTarget)
        try check(try await at(repeatedTarget).end.timeIntervalSince(repeatedTarget) == 3600,"repeating occurrence moved directly")
        let later=try await snapshot().events.filter{$0.start >= fixture.date.addingTimeInterval(86400)}
        try check(later.count == 2 && later.allSatisfy{Calendar.current.component(.hour,from:$0.start) == 11},"later occurrences retained original time")
        _=try await model.undoAssistantAppleChange()
        try check(try await at(repeatedStart).end.timeIntervalSince(repeatedStart) == 3600,"repeating occurrence Undo restored selected time")
        let final=try await snapshot()
        try check(final.events.count == 5,"Undo did not duplicate repeating occurrences")
        let report:[String:Any]=["completed":Date.now.ISO8601Format(),"passed":checks.values.filter{$0}.count,"total":checks.count,"checks":checks,"scope":"Isolated UUID-marked native Calendar fixtures; production direct move and Undo, no AI or personal source reads."]
        try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:EvaluationOutput.url("/tmp/missioncontrol-calendar-drag-evaluation.json"),options:.atomic)
        return "PASS \(checks.count)/\(checks.count) native Calendar move checks."
    }
}
#endif

private struct CalendarPreviewSnapshotKey: EnvironmentKey { static let defaultValue: ((DateInterval) -> CalendarSnapshot)? = nil }
extension EnvironmentValues {
    /// Fictional events for DEBUG previews of the whole dashboard; nil in normal use.
    var calendarPreviewSnapshot: ((DateInterval) -> CalendarSnapshot)? { get { self[CalendarPreviewSnapshotKey.self] } set { self[CalendarPreviewSnapshotKey.self] = newValue } }
}
