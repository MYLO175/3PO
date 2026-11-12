import Foundation

/// Deterministic prompt JSON for background jobs (12 November). The object and its keys are
/// unchanged; only their order is fixed: content that rarely changes first, then the rest
/// alphabetically, then what changes every run. Providers that reuse a matching prompt
/// prefix can then reuse it, and equal inputs always produce equal bytes.
enum PromptLayout {
    static func orderedKeys(_ keys:[String],first:[String],last:[String] = [])->[String] {
        let present=Set(keys)
        let head=first.filter{present.contains($0) && !last.contains($0)}
        let tail=last.filter(present.contains)
        let named=Set(head).union(tail)
        return head+keys.filter{!named.contains($0)}.sorted()+tail
    }
    static func orderedJSON(_ input:[String:Any],first:[String],last:[String] = []) throws -> Data {
        var data=Data("{".utf8)
        for (index,key) in orderedKeys(Array(input.keys),first:first,last:last).enumerated() {
            if index > 0 {data.append(Data(",".utf8))}
            data.append(try JSONSerialization.data(withJSONObject:key,options:[.fragmentsAllowed]))
            data.append(Data(":".utf8))
            data.append(try JSONSerialization.data(withJSONObject:input[key]!,options:[.sortedKeys,.fragmentsAllowed]))
        }
        data.append(Data("}".utf8))
        return data
    }
    /// Bytes per top-level key, largest first: metadata for sizing a prompt, never content.
    static func sizes(_ input:[String:Any])->[String:Int] {
        input.mapValues{(try? JSONSerialization.data(withJSONObject:$0,options:[.fragmentsAllowed]))?.count ?? 0}
    }
    /// Suggestions: guidance and slow-moving records first; messages and cards after.
    static let suggestionsFirst=["reviewPolicy","calendarPurposes","featureInstructions","preferences","timezone","retirementTargetNote","completionCoverage","lifeStructure","paMemory","reminderCoverage","reminders","calendarCoverage","events","completedReminders","retirementTargets"]
    static let suggestionsLast=["earlierProposals","deliveredSuggestions","completionEmails","whatsapp","emails","localDay"]
    /// Brief: guidance, projects and memory first; the clock last.
    static let briefFirst=["reviewPolicy","timezone","workspace","paMemory","contextPages","contextPageSourceID","commitmentReports","reminderCoverage","reminders","calendarCoverage","calendar","localWeather"]
    static let briefLast=["earlierBrief","reviewQuestions","reviewInbox","localDay","dayPeriod","greeting","now"]
}
