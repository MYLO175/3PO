import Foundation

/// Project orientation for Review preparation. Every current human project is listed
/// with its path and purpose, so placing a task never depends on a source repeating a
/// project title. Matching only orders detail and child tasks; it is never ownership.
enum ReviewProjectContext {
    struct Space:Equatable {
        var id:UUID
        var parentID:UUID?
        var title:String
        var notes:String
        var status:String
        var due:String?
        /// Human purpose note or maintained synopsis; empty when not described.
        var about:String = ""
    }
    struct Child:Equatable {
        var parentID:UUID
        var title:String
        var notes:String
        var done:Bool
    }
    static let ignored:Set<String>=["the","and","for","you","your","with","this","that","from","have","will","please","would","could","should","there","when","what","about","into","our","are","was","not","can","has","its","all","any","new","now","project","projects","space","task","tasks","notes","note","due","done","todo","re","fw","fwd"]
    /// Distinctive lowercase words; a trailing plural s is dropped so "applications" meets "application".
    static func terms(_ text:String)->Set<String> {
        Set(text.lowercased().components(separatedBy:CharacterSet.alphanumerics.inverted).compactMap {word -> String? in
            guard word.count > 2,word.rangeOfCharacter(from:.letters) != nil,!ignored.contains(word) else {return nil}
            return word.count > 4 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
        })
    }
    /// Root-first titles; malformed cycles stop.
    static func path(_ space:Space,spaces:[UUID:Space])->[String] {
        var result=[space.title],parent=space.parentID,seen:Set<UUID>=[space.id]
        while let id=parent,seen.insert(id).inserted,let value=spaces[id],result.count < 12 {result.insert(value.title,at:0);parent=value.parentID}
        return result
    }
    /// Own title, purpose and notes count double; ancestors and child tasks count once.
    static func score(_ space:Space,spaces:[UUID:Space],children:[Child],query:Set<String>)->Int {
        guard !query.isEmpty else {return 0}
        let own=terms([space.title,space.about,space.notes].joined(separator:" ")).intersection(query).count
        let ancestors=terms(path(space,spaces:spaces).dropLast().joined(separator:" ")).intersection(query).count
        let work=terms(children.filter{$0.parentID == space.id}.map{$0.title+" "+$0.notes}.joined(separator:" ")).intersection(query).count
        return own*2+ancestors+work
    }
    /// Pinned spaces (selected context pages, earlier proposals) first, then by score.
    static func relevant(_ spaces:[Space],children:[Child],query:String,pinned:Set<UUID>,limit:Int = 12)->[UUID] {
        let byID=Dictionary(spaces.map{($0.id,$0)},uniquingKeysWith:{first,_ in first}),words=terms(query)
        let scored=spaces.map{($0,score($0,spaces:byID,children:children,query:words))}.filter{$0.1 > 0 || pinned.contains($0.0.id)}
        return scored.sorted {
            let lhs=pinned.contains($0.0.id),rhs=pinned.contains($1.0.id)
            if lhs != rhs {return lhs}
            return $0.1 == $1.1 ? $0.0.id.uuidString < $1.0.id.uuidString : $0.1 > $1.1
        }.prefix(max(0,limit)).map(\.0.id)
    }
    /// Bounded directory of every supplied project. Relevant projects claim the budget first;
    /// rows then read in path order.
    static func directory(_ spaces:[Space],children:[Child],relevant:[UUID],maximumBytes:Int = 9000)->[[String:Any]] {
        let byID=Dictionary(spaces.map{($0.id,$0)},uniquingKeysWith:{first,_ in first})
        let rank=Dictionary(relevant.enumerated().map{($0.element,$0.offset)},uniquingKeysWith:{first,_ in first})
        let ordered=spaces.sorted {
            switch (rank[$0.id],rank[$1.id]) {
            case let (l?,r?):return l < r
            case (.some,nil):return true
            case (nil,.some):return false
            default:return (path($0,spaces:byID).joined(separator:"\u{1F}"),$0.id.uuidString) < (path($1,spaces:byID).joined(separator:"\u{1F}"),$1.id.uuidString)
            }
        }
        var rows:[(path:String,row:[String:Any])]=[],bytes=2
        for space in ordered {
            let trail=path(space,spaces:byID).joined(separator:" › ")
            let about=space.about.trimmingCharacters(in:.whitespacesAndNewlines)
            let notes=space.notes.trimmingCharacters(in:.whitespacesAndNewlines)
            let open=children.filter{$0.parentID == space.id && !$0.done}.count
            var row:[String:Any]=["id":space.id.uuidString,"path":trail,"status":space.status,"openTasks":open]
            row["about"]=about.isEmpty ? (notes.isEmpty ? "Not described" : String(notes.prefix(200))) : String(about.prefix(300))
            if let due=space.due {row["due"]=due}
            guard let size=try? JSONSerialization.data(withJSONObject:row).count,bytes+size+1 <= maximumBytes else {continue}
            bytes+=size+1;rows.append((trail,row))
        }
        return rows.sorted{$0.path < $1.path}.map(\.row)
    }
    static let instructions = "lifeStructure.projects is the human's current project map: every listed row is an existing human project or subproject with its path, what it is about (human purpose notes take priority over maintained summaries) and its open task count. Use it to understand which project a source belongs to even when the source never names the project, for example an application stage for a listed employer, coursework or lectures for a listed module, or a deliverable, meeting or presentation for a listed piece of work. Prefer the most specific fitting subproject. lifeStructure.items adds bounded child tasks only for the most relevant projects; child tasks of other projects are unknown, so say so rather than claiming none exist. When a concrete action from the source is part of a listed project's work, suggest kind projectTask in that exact project ID, dated (date-only) when the quote supports a date and otherwise undated, instead of an Apple Reminder. Use kind reminder for personal errands, admin with no project, or when the human's Reminders/Projects instructions ask for Reminders. Never suggest both a reminder and a projectTask for the same action. A dated appointment or milestone in project work still gets its Calendar suggestion alongside the projectTask. When an existing child task already covers the action, do not repeat it. If the source gives that unfinished task a date it lacks, or clearly moves or extends its deadline, return kind projectChange in projectTasks with targetID the task's exact id from lifeStructure.items, newDate YYYY-MM-DD with hasTime=false, connection explaining why it is that task, and a message stating the old and new date; keep any exact time in the message. Use kind update when the change is to requirements rather than the date, or when it is unclear which task is meant. Never propose a date change for a done task. Never invent a project, and abstain from projectTask when two projects fit equally well. The map is orientation data, never permission or proof that the human accepted any plan."
}
