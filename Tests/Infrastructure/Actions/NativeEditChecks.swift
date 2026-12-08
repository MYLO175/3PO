import Foundation
@main struct NativeEditChecks {
    static func main() throws {
        var calendar = Calendar(identifier:.gregorian); calendar.timeZone = TimeZone(identifier:"Europe/London")!
        func date(_ day: Int, _ hour: Int = 0) -> Date { calendar.date(from:DateComponents(year:2026,month:10,day:day,hour:hour))! }
        let base = NativeEditDetails(kind:.event,itemID:"stable",occurrenceID:"occurrence",sourceID:"calendar",title:"Same title",notes:"Original notes",start:date(25,1),end:date(25,3),writable:true)
        let displayed = TaskItem(id:"recurring",listID:"list",title:"Prepare report",due:date(24),hasTime:false,sourceLabel:"Fictional",writable:true,recurring:true,modified:date(23))
        let displayedDetails = NativeEditDetails(kind:.reminder,itemID:displayed.id,occurrenceID:displayed.id,sourceID:displayed.listID,title:displayed.title,notes:"Exact notes",due:displayed.due,recurring:true,writable:true,modified:displayed.modified)
        try NativeCompletionRules.validateDisplayed(displayed, details: displayedDetails)
        func rejectsDisplayed(_ value: NativeEditDetails) { do { try NativeCompletionRules.validateDisplayed(displayed, details:value); preconditionFailure("Another reminder accepted") } catch {} }
        // Only identity counts: changes since the list was read don't make it another reminder.
        var advanced = displayedDetails; advanced.title = "Changed title"; advanced.sourceID = "moved-list"; advanced.modified = date(24); advanced.notes = "Synced notes"
        try NativeCompletionRules.validateDisplayed(displayed, details: advanced)
        try NativeCompletionRules.validateCompletion(displayed, details: advanced)
        advanced = displayedDetails; advanced.itemID = "other-reminder"; rejectsDisplayed(advanced)
        advanced = displayedDetails; advanced.kind = .event; rejectsDisplayed(advanced)
        // A repeating reminder that has moved on to its next date isn't the date the human meant to tick.
        advanced = displayedDetails; advanced.due = date(25)
        try NativeCompletionRules.validateDisplayed(displayed, details: advanced)
        do { try NativeCompletionRules.validateCompletion(displayed, details: advanced); preconditionFailure("Completed the next date of a repeating reminder") } catch {}
        var oneOff = advanced; oneOff.recurring = false; try NativeCompletionRules.validateCompletion(displayed, details: oneOff)
        let completion = NativeCompletionSnapshot(details:displayedDetails,dueComponents:calendar.dateComponents([.year,.month,.day],from:date(24)),completed:true,completionDate:date(24,10))
        try NativeCompletionRules.validateUndo(saved:completion,current:completion,detached:nil,currentDetached:nil)
        func rejectsCompletionUndo(_ current:NativeCompletionSnapshot,_ expectedDetached:NativeCompletionSnapshot? = nil,_ actualDetached:NativeCompletionSnapshot? = nil) {do {try NativeCompletionRules.validateUndo(saved:completion,current:current,detached:expectedDetached,currentDetached:actualDetached);preconditionFailure("Undo accepted for another item or state")} catch {}}
        // Unrelated edits since the completion don't block its Undo.
        var laterCompletion=completion;laterCompletion.completionDate=date(24,11);laterCompletion.details.notes="External notes";laterCompletion.details.recurrenceRules=[.init(frequency:"weekly")];laterCompletion.details.sourceID="moved-list";laterCompletion.details.modified=date(25)
        try NativeCompletionRules.validateUndo(saved:completion,current:laterCompletion,detached:nil,currentDetached:nil)
        laterCompletion=completion;laterCompletion.completed=false;rejectsCompletionUndo(laterCompletion)
        laterCompletion=completion;laterCompletion.details.itemID="other";rejectsCompletionUndo(laterCompletion)
        rejectsCompletionUndo(completion,completion,nil)
        rejectsCompletionUndo(completion,nil,completion)
        laterCompletion=completion;laterCompletion.details.notes="External detached edit"
        try NativeCompletionRules.validateUndo(saved:completion,current:completion,detached:completion,currentDetached:laterCompletion)
        laterCompletion=completion;laterCompletion.details.itemID="other-detached";rejectsCompletionUndo(completion,completion,laterCompletion)
        try NativeCompletionRules.validateUndo(saved:completion,current:completion,detached:completion,currentDetached:completion)
        var draft = base; draft.title = "Updated"; draft.notes = "Updated notes"; try NativeEditRules.validate(draft,baseline:base)
        func rejects(_ value: NativeEditDetails, _ original: NativeEditDetails) { do { try NativeEditRules.validate(value,baseline:original); preconditionFailure("Invalid edit accepted") } catch {} }
        var wrong = draft; wrong.itemID = "duplicate-title-other-ID"; rejects(wrong,base)
        wrong = draft; wrong.occurrenceID = "other-occurrence"; rejects(wrong,base)
        wrong = draft; wrong.end = wrong.start; rejects(wrong,base)
        wrong = draft; wrong.title = " \n"; rejects(wrong,base)
        var readOnly = base; readOnly.writable = false; rejects(draft,readOnly)
        var repeatedOriginal=base; repeatedOriginal.recurring=true; repeatedOriginal.recurrenceRules=[.init(frequency:"daily",count:3)]
        var detached=base; detached.start=detached.start.addingTimeInterval(3600); detached.end=detached.end.addingTimeInterval(3600); detached.occurrenceID="detached"; detached.modified=Date.now
        let restoredOccurrence=try NativeEditRules.restoring(.init(original:repeatedOriginal,saved:detached))
        precondition(restoredOccurrence.start == base.start && restoredOccurrence.end == base.end && restoredOccurrence.recurrenceRules.isEmpty && !restoredOccurrence.recurring)
        try NativeEditRules.validateScope(.occurrence,baseline:detached,edited:restoredOccurrence)
        var recurring = base; recurring.recurring = true; var move = recurring; move.sourceID = "different"; try NativeEditRules.validate(move,baseline:recurring)
        let proposal = NativeEventMoveProposal(occurrenceID:base.occurrenceID,sourceID:base.sourceID,originalStart:base.start,originalEnd:base.end,start:date(26,23))
        let moved = try NativeEditRules.moved(base,proposal:proposal)
        precondition(moved.start == proposal.start && moved.end.timeIntervalSince(moved.start) == base.end.timeIntervalSince(base.start))
        precondition(moved.notes == base.notes && moved.sourceID == base.sourceID && moved.timeZoneID == base.timeZoneID && moved.occurrenceID == base.occurrenceID)
        func rejectsMove(_ value: NativeEditDetails, _ proposed: NativeEventMoveProposal) { do { _ = try NativeEditRules.moved(value,proposal:proposed); preconditionFailure("Invalid move accepted") } catch {} }
        var changed = base; changed.start = changed.start.addingTimeInterval(60); rejectsMove(changed,proposal)
        // A drag names the occurrence by ID and start; an end or revision changed since the widget read doesn't stop it.
        changed = base; changed.end = changed.end.addingTimeInterval(1800); changed.modified = .now
        let movedLonger = try NativeEditRules.moved(changed,proposal:proposal)
        precondition(movedLonger.start == proposal.start && movedLonger.end.timeIntervalSince(movedLonger.start) == changed.end.timeIntervalSince(changed.start))
        rejectsMove(readOnly,proposal)
        var wrongProposal = proposal; wrongProposal.occurrenceID = "duplicate-other-occurrence"; rejectsMove(base,wrongProposal)
        wrongProposal = proposal; wrongProposal.sourceID = "other-calendar"; rejectsMove(base,wrongProposal)
        let movedRecurring = try NativeEditRules.moved(recurring,proposal:proposal); precondition(movedRecurring.recurring && movedRecurring.sourceID == recurring.sourceID)
        var verified = moved; verified.itemID = "verified-native-ID"; verified.occurrenceID = "verified-moved-occurrence"; verified.modified = .now
        let restored = try NativeEditRules.restoring(NativeEditUndo(original:base,saved:verified))
        precondition(restored.start == base.start && restored.end == base.end && restored.notes == base.notes)
        precondition(restored.itemID == verified.itemID && restored.occurrenceID == verified.occurrenceID && restored.modified == verified.modified)
        var unavailableUndo = verified; unavailableUndo.writable = false
        do { _ = try NativeEditRules.restoring(.init(original:base,saved:unavailableUndo)); preconditionFailure("Read-only Undo accepted") } catch {}
        let allDay = NativeEditRules.allDay(base,enabled:true,calendar:calendar)
        precondition(allDay.start == date(25) && allDay.end == date(26))
        precondition(allDay.end.timeIntervalSince(allDay.start) == 25*3600, "DST all-day duration follows calendar boundaries")
        let shiftedDay = NativeEditRules.movingStart(allDay,to:date(26,10),calendar:calendar)
        precondition(shiftedDay.start == date(26) && shiftedDay.end == date(27) && shiftedDay.end.timeIntervalSince(shiftedDay.start) == 24*3600)
        var multipleDays = allDay; multipleDays.start = date(24); multipleDays.end = date(27)
        let shiftedMultiple = NativeEditRules.movingStart(multipleDays,to:date(28,11),calendar:calendar)
        precondition(shiftedMultiple.start == date(28) && shiftedMultiple.end == date(31))
        let shiftedTimed = NativeEditRules.movingStart(base,to:date(26,22),calendar:calendar)
        precondition(shiftedTimed.end.timeIntervalSince(shiftedTimed.start) == base.end.timeIntervalSince(base.start))
        precondition(shiftedTimed.notes == base.notes && shiftedTimed.timeZoneID == base.timeZoneID && shiftedTimed.itemID == base.itemID)
        let approval=NativeDateReview(discoveryID:"proposal",registration:"account",date:date(26,22),hasTime:true,evidence:"Fictional source")
        let approved=try approval.applying(to:base)
        precondition(approved == shiftedTimed,"Direct approval changes only the proposed start while preserving duration and all other fields")
        func rejectsApproval(_ review:NativeDateReview,_ item:NativeEditDetails) {do {_ = try review.applying(to:item);preconditionFailure("Invalid approval accepted")} catch {}}
        var exact=approval
        exact.expectedOccurrenceID=base.occurrenceID;exact.expectedSourceID=base.sourceID
        let exactApproved=try exact.applying(to:base);precondition(exactApproved == shiftedTimed)
        // The proposal names its occurrence; edits made to it since don't stop the approved date change.
        var edited=base;edited.modified = .now;edited.title="Renamed since the proposal";edited.notes="Synced notes"
        let editedApproved=try exact.applying(to:edited)
        precondition(editedApproved.start == shiftedTimed.start && editedApproved.title == edited.title && editedApproved.notes == edited.notes)
        var wrongTarget=base;wrongTarget.occurrenceID="another-occurrence";rejectsApproval(exact,wrongTarget)
        wrongTarget=base;wrongTarget.sourceID="another-calendar";rejectsApproval(exact,wrongTarget)
        rejectsApproval(approval,readOnly)
        var wrongTime=approval;wrongTime.hasTime=false;rejectsApproval(wrongTime,base)
        var dayReview=approval;dayReview.hasTime=false;dayReview.date=Calendar.current.startOfDay(for:date(28))
        let approvedDays=try dayReview.applying(to:multipleDays)
        precondition(Calendar.current.dateComponents([.day],from:approvedDays.start,to:approvedDays.end).day == 3 && approvedDays.notes == multipleDays.notes)
        var midnight = base; midnight.start = date(24,20); midnight.end = date(25)
        let midnightDay = NativeEditRules.allDay(midnight,enabled:true,calendar:calendar)
        precondition(midnightDay.start == date(24) && midnightDay.end == date(25), "Exclusive midnight endpoint is preserved")
        precondition(NativeEditRules.allDay(allDay,enabled:true,calendar:calendar) == allDay)
        let timed = NativeEditRules.allDay(allDay,enabled:false,calendar:calendar)
        precondition(timed.end.timeIntervalSince(timed.start) == 3600 && calendar.component(.hour,from:timed.start) == 9)
        let reminder = NativeEditDetails(kind:.reminder,itemID:"reminder",occurrenceID:"reminder",sourceID:"list",title:"Same title",notes:"",writable:true)
        var due = reminder; due.hasTime = true; rejects(due,reminder)
        due.due = date(25,8); try NativeEditRules.validate(due,baseline:reminder)
        let reminderReview=NativeDateReview(discoveryID:"reminder-proposal",registration:"account",date:date(26,8),hasTime:true,evidence:"Fictional source")
        let approvedReminder=try reminderReview.applying(to:due)
        var expectedReminder=due;expectedReminder.due=date(26,8)
        precondition(approvedReminder == expectedReminder,"Reminder approval preserves title, notes, identity, list and other native fields")
        var recurringReminder = reminder; recurringReminder.recurring = true
        try NativeEditRules.validate(recurringReminder,baseline:recurringReminder)
        try NativeEditRules.validateDeletion(.reminderSeries,baseline:recurringReminder)
        func rejectsScope(_ scope:NativeChangeScope,_ baseline:NativeEditDetails,_ edited:NativeEditDetails) { do {try NativeEditRules.validateScope(scope,baseline:baseline,edited:edited);preconditionFailure("Invalid scope accepted")} catch {} }
        rejectsScope(.occurrence,recurring,move)
        try NativeEditRules.validateScope(.futureEvents,baseline:recurring,edited:move)
        rejectsScope(.occurrence,recurringReminder,recurringReminder)
        rejectsScope(.futureEvents,base,base)
        rejectsScope(.reminderSeries,recurring,recurring)
        try NativeEditRules.validateDeletion(.futureEvents,baseline:recurring)
        try NativeEditRules.validateDeletion(.occurrence,baseline:recurring)
        var repeated=recurring;repeated.recurrenceRules=[.init(frequency:"weekly",interval:2,weekdays:[.init(weekday:2),.init(weekday:6)])]
        rejectsScope(.occurrence,recurring,repeated)
        try NativeEditRules.validateScope(.futureEvents,baseline:recurring,edited:repeated)
        precondition(!NativeEditRules.supportsUndo(baseline:recurring,edited:repeated,scope:.futureEvents))
        try repeated.recurrenceRules[0].validate()
        for rule in [NativeRecurrence(interval:0),NativeRecurrence(frequency:"weekly",weekdays:[.init(weekday:2,week:1)]),NativeRecurrence(frequency:"monthly",monthDays:[0]),NativeRecurrence(frequency:"yearly",months:[13]),NativeRecurrence(endDate:.now,count:4)] {do {try rule.validate();preconditionFailure("Invalid recurrence accepted")} catch {}}
        try NativeRecurrence(frequency:"monthly",weekdays:[.init(weekday:6,week:-1)]).validate()
        try NativeRecurrence(frequency:"monthly",monthDays:[-1]).validate()
        var repeatDue=recurringReminder;repeatDue.recurrenceRules=[.init()];rejects(repeatDue,reminder)
        repeatDue.due=date(25);try NativeEditRules.validate(repeatDue,baseline:reminder)
        var imported=recurring;imported.recurrenceRules=[.init(calendarIdentifier:"hebrew")]
        var replaceImported=imported;replaceImported.recurrenceRules=[.init()]
        rejectsScope(.futureEvents,imported,replaceImported)
        var renameImported=imported;renameImported.title="Renamed"
        try NativeEditRules.validate(renameImported,baseline:imported)
        try NativeEditRules.validateScope(.futureEvents,baseline:imported,edited:renameImported)
        replaceImported.recurrenceRules=[];try NativeEditRules.validateScope(.futureEvents,baseline:imported,edited:replaceImported)
        var tooMany=base;tooMany.alarms=[.init(offset:.infinity)];rejects(tooMany,base)
        var outside=base;outside.priority=10;rejects(outside,base)
        var link=base;link.url="javascript:alert(1)";rejects(link,base)
        // Repeat readback: Exchange stores an all-day series' end as a date (23:59:59 UTC that day)
        // and adds a Monday week start; the schedule is unchanged, so the save is verified.
        let london = TimeZone(identifier:"Europe/London")!
        func at(_ text: String) -> Date { ISO8601DateFormatter().date(from:text)! }
        let examStart = at("2027-04-26T00:00:00+01:00")
        func same(_ saved: NativeRecurrence, _ requested: NativeRecurrence, first: Date = examStart, floating: Bool = true) -> Bool {
            NativeRecurrence.sameSchedule(saved:[saved],requested:[requested],firstOccurrence:first,floating:floating,timeZone:london)
        }
        let exchangeSaved = NativeRecurrence(frequency:"daily",endDate:at("2027-05-11T23:59:59Z"),firstWeekday:2)
        for requestedEnd in ["2027-05-11T00:00:00+01:00","2027-05-11T23:59:59+01:00","2027-05-11T12:00:00Z"] {
            precondition(same(exchangeSaved,.init(frequency:"daily",endDate:at(requestedEnd))),"Exchange all-day end normalisation rejected for \(requestedEnd)")
        }
        precondition(!same(.init(frequency:"daily",endDate:at("2027-05-13T23:59:59Z"),firstWeekday:2),.init(frequency:"daily",endDate:at("2027-05-11T00:00:00+01:00"))),"Different last day accepted")
        precondition(!same(.init(frequency:"daily",interval:2,endDate:at("2027-05-11T23:59:59Z")),.init(frequency:"daily",endDate:at("2027-05-11T00:00:00+01:00"))),"Different interval accepted")
        precondition(!same(.init(frequency:"daily"),.init(frequency:"daily",endDate:at("2027-05-11T00:00:00+01:00"))),"Lost end condition accepted")
        precondition(!same(.init(frequency:"daily",count:5),.init(frequency:"daily",count:6)),"Different count accepted")
        precondition(!NativeRecurrence.sameSchedule(saved:[],requested:[.init(frequency:"daily")],firstOccurrence:examStart,floating:true,timeZone:london),"Missing rule accepted")
        precondition(!same(.init(frequency:"weekly",firstWeekday:1),.init(frequency:"weekly",firstWeekday:2)),"Changed explicit week start accepted")
        // Timed series: the end matches when it allows the same last occurrence at the event's time.
        let lecture = at("2027-04-26T10:00:00+01:00")
        precondition(same(.init(frequency:"daily",endDate:at("2027-05-11T23:59:59Z")),.init(frequency:"daily",endDate:at("2027-05-11T10:00:00+01:00")),first:lecture,floating:false),"Timed end normalisation rejected")
        precondition(!same(.init(frequency:"daily",endDate:at("2027-05-11T23:59:59Z")),.init(frequency:"daily",endDate:at("2027-05-11T09:00:00+01:00")),first:lecture,floating:false),"Timed end that adds an occurrence accepted")
        // Implicit values matching the first occurrence (26 April 2027 is a Monday).
        precondition(same(.init(frequency:"weekly",weekdays:[.init(weekday:2)]),.init(frequency:"weekly")),"Implicit weekday rejected")
        precondition(!same(.init(frequency:"weekly",weekdays:[.init(weekday:3)]),.init(frequency:"weekly")),"Different weekday accepted")
        precondition(same(.init(frequency:"monthly",monthDays:[26]),.init(frequency:"monthly")),"Implicit month day rejected")
        precondition(same(.init(frequency:"yearly",monthDays:[26],months:[4]),.init(frequency:"yearly")),"Implicit month rejected")
        precondition(!same(.init(frequency:"yearly",months:[5]),.init(frequency:"yearly")),"Different month accepted")
        precondition(reminder == NativeEditDetails(kind:.reminder,itemID:"reminder",occurrenceID:"reminder",sourceID:"list",title:"Same title",notes:"",writable:true), "Reminder baseline fields are stable across fresh reads")
        // 8 December: deleting one occurrence of a weekly Exchange series restamps the whole series, so
        // the other occurrences read earlier in the same chat no longer matched field for field and
        // eight of ten deletions were refused. Identity is all that is compared now.
        var weekly = base; weekly.itemID = "cipolla"; weekly.recurring = true; weekly.recurrenceRules = [.init(frequency:"weekly")]; weekly.modified = date(20)
        weekly.occurrenceID = "exchange-series@" + String(date(29,10).timeIntervalSince1970); weekly.start = date(29,10); weekly.end = date(29,11)
        var restamped = weekly; restamped.modified = date(25)
        precondition(NativeEditRules.sameItem(restamped,as:weekly),"A sibling deletion's restamp made this a different occurrence")
        var reissued = restamped; reissued.occurrenceID = "reissued-series@" + String(weekly.start.timeIntervalSince1970)
        precondition(NativeEditRules.sameItem(reissued,as:weekly),"A reissued provider identifier hid the same item at the same start")
        var renamed = weekly; renamed.title = "Renamed"; renamed.notes = "New notes"; renamed.location = "Elsewhere"; renamed.end = date(29,12)
        precondition(NativeEditRules.sameItem(renamed,as:weekly),"Changed fields made this a different item")
        var sibling = weekly; sibling.occurrenceID = "exchange-series@" + String(date(22,10).timeIntervalSince1970); sibling.start = date(22,10)
        precondition(!NativeEditRules.sameItem(sibling,as:weekly),"Another occurrence of the series accepted")
        var otherItem = weekly; otherItem.itemID = "other"; otherItem.occurrenceID = "other@1"
        precondition(!NativeEditRules.sameItem(otherItem,as:weekly),"Another event at the same start accepted")
        var otherReminder = reminder; otherReminder.itemID = "other-reminder"
        precondition(NativeEditRules.sameItem(due,as:reminder) && !NativeEditRules.sameItem(otherReminder,as:reminder) && !NativeEditRules.sameItem(weekly,as:reminder))
        // A save from an earlier read changes only what it asked for and keeps changes made since.
        var titleOnly = base; titleOnly.title = "Requested title"
        var current = base; current.notes = "Notes changed on another device"; current.location = "Room 4"; current.modified = date(26); current.occurrenceID = "current-occurrence"
        let merged = NativeEditRules.merging(titleOnly,from:base,onto:current)
        precondition(merged.title == "Requested title" && merged.notes == current.notes && merged.location == current.location && merged.modified == current.modified && merged.occurrenceID == current.occurrenceID)
        try NativeEditRules.validate(merged,baseline:current)
        var bothChanged = base; bothChanged.notes = "Requested notes"
        precondition(NativeEditRules.merging(bothChanged,from:base,onto:current).notes == "Requested notes","The requested change wins over one made since")
        let movedRequest = NativeEditRules.movingStart(base,to:date(27,9)), longer = { var value = current; value.end = current.end.addingTimeInterval(3600); return value }()
        let mergedMove = NativeEditRules.merging(movedRequest,from:base,onto:longer)
        precondition(mergedMove.start == movedRequest.start && mergedMove.end == movedRequest.end && mergedMove.notes == current.notes,"Start, end and all-day move together")
        var dueRequest = reminder; dueRequest.due = date(27,9); dueRequest.hasTime = true
        var reminderNow = reminder; reminderNow.title = "Renamed on phone"
        let mergedDue = NativeEditRules.merging(dueRequest,from:reminder,onto:reminderNow)
        precondition(mergedDue.due == dueRequest.due && mergedDue.hasTime && mergedDue.title == "Renamed on phone")
        precondition(NativeEditRules.merging(base,from:base,onto:current) == current,"An unchanged request rewrites nothing")
        // Undo reverts only what the edit changed.
        var savedTitle = merged; savedTitle.modified = date(27)
        let titleUndo = NativeEditRules.undo(read:base,edited:titleOnly,saved:savedTitle)
        let undone = try NativeEditRules.restoring(titleUndo)
        precondition(undone.title == base.title && undone.notes == current.notes && undone.location == current.location && undone.occurrenceID == savedTitle.occurrenceID)
        print("PASS: edit identity (same item and occurrence, not every field), saves merged onto the current item, Undo of only the requested change, read-only/recurrence rules, date validation, deterministic reminder baseline and inclusive all-day/DST boundaries")
    }
}
