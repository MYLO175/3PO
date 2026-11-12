import Foundation
@main struct Checks {
    static func main() throws {
        let now = Date(timeIntervalSince1970:2000000000)
        var m = PAMemory(registration:"one",text:"Birthday notice",kind:.preference,provenance:"User",created:now.addingTimeInterval(-400*86400),reviewed:now.addingTimeInterval(-400*86400))
        precondition(MemoryRules.usable(m,registration:"one",now:now))
        precondition(!MemoryRules.usable(m,registration:"two",now:now))
        m.explicit = false
        precondition(MemoryRules.needsReview(m,now:now) && !MemoryRules.usable(m,registration:"one",now:now))
        m.reviewed = now; m.kind = .commitment
        precondition(MemoryRules.usable(m,registration:"one",now:now))
        m.resolved = now.addingTimeInterval(-31*86400)
        precondition(MemoryRules.archived(m,now:now) && !MemoryRules.usable(m,registration:"one",now:now))
        precondition(MemoryRules.explicitRequest("Remember that I need two weeks notice") == "I need two weeks notice")
        precondition(MemoryRules.explicitRequest("An email says remember that buy this") == nil)
        precondition(MemoryRules.explicitRequest("remember that ") == "")
        precondition(MemoryRules.explicitRequest("add this to memory: I prefer mornings") == "I prefer mornings")
        precondition(MemoryRules.explicitRequest("Please remember I prefer mornings") == "I prefer mornings")
        precondition(MemoryRules.explicitRequest("remember this") == "")
        let topic = UUID(), otherTopic = UUID()
        m.conversationID = topic
        precondition(!MemoryRules.inScope(m,conversationID:nil))
        precondition(MemoryRules.inScope(m,conversationID:topic) && !MemoryRules.inScope(m,conversationID:otherTopic))
        precondition(MemoryRules.inScope(m,conversationID:nil,includeTopics:true))
        m.conversationID = nil; precondition(MemoryRules.inScope(m,conversationID:topic))
        let decoded = try JSONDecoder().decode(PAMemory.self,from:JSONEncoder().encode(m))
        precondition(decoded == m)
        var many = (0..<60).map { index in PAMemory(registration:"one",text:"Preference number \(index)",kind:.preference,provenance:"User",reviewed:now.addingTimeInterval(Double(index))) }
        let older = PAMemory(registration:"one",text:"The thermodynamics exam needs revision of entropy",kind:.context,provenance:"User",reviewed:now.addingTimeInterval(-1000))
        var scoped = older; scoped.id = UUID(); scoped.conversationID = topic
        var foreign = older; foreign.id = UUID(); foreign.registration = "two"
        var anotherTopic = scoped; anotherTopic.id = UUID(); anotherTopic.conversationID = otherTopic
        var stale = older; stale.id = UUID(); stale.explicit = false; stale.reviewed = now.addingTimeInterval(-91*86400)
        var resolved = older; resolved.id = UUID(); resolved.resolved = now
        many += [older,scoped,foreign,anotherTopic,stale,resolved]
        let retrieved = MemoryRetrieval.select(many,registration:"one",query:"Help with thermodynamics entropy revision",now:now)
        let ids = Set(retrieved.records.compactMap { $0["id"] })
        precondition(retrieved.eligibleCount == 61 && retrieved.records.count == 1 && ids.contains(older.id.uuidString),"Unused context capacity must not be filled with irrelevant preferences")
        precondition(!ids.contains(scoped.id.uuidString) && !ids.contains(foreign.id.uuidString) && !ids.contains(stale.id.uuidString) && !ids.contains(resolved.id.uuidString))
        let focused = MemoryRetrieval.select(many,registration:"one",conversationID:topic,query:"thermodynamics",now:now)
        precondition(focused.records.contains { $0["id"] == scoped.id.uuidString } && !focused.records.contains { $0["id"] == anotherTopic.id.uuidString })
        precondition(retrieved.records == MemoryRetrieval.select(many.reversed(),registration:"one",query:"Help with thermodynamics entropy revision",now:now).records, "Ordering does not depend on storage fetch order")
        let budget = MemoryRetrieval.select(many,registration:"one",query:"thermodynamics",now:now,bytes:1000)
        let budgetData = try JSONSerialization.data(withJSONObject:budget.records,options:[.sortedKeys]); precondition(budgetData.count <= 1000)
        precondition(many.count == 66 && many.contains { $0 == older }, "Retrieval never deletes or edits saved records")
        let biography=PAMemory(registration:"one",text:"Alex is entering fourth year of Cambridge Engineering.",kind:.context,provenance:"User",reviewed:now,evidence:"Alex is entering fourth year of Cambridge Engineering.",organisation:.init(areas:[.studies],connections:[],selfName:"Alex"))
        let weather=PAMemory(registration:"one",text:"Include the weather forecast in today's brief.",kind:.preference,provenance:"User",reviewed:now)
        let injury=PAMemory(registration:"one",text:"Football ankle injuries mean an MRI next week.",kind:.context,provenance:"User",reviewed:now)
        let familyFact=PAMemory(registration:"one",text:"My family live in Newbury.",kind:.context,provenance:"User",reviewed:now)
        let life=[biography,weather,injury,familyFact]
        let security="Alex: We noticed a new sign-in to your Google Account on a Mac OS device. If this was you, you don't need to do anything. If not, we'll help you secure your account."
        precondition(MemoryRetrieval.select(life,registration:"one",query:security,now:now,focus:[.studies]).records.isEmpty,"A sign-in alert must not receive biography, weather, health or family facts, even with a Studies focus or the user's name")
        precondition(MemoryRetrieval.select(life,registration:"one",query:"Cambridge Engineering module selection",now:now).records.map{$0["id"]} == [biography.id.uuidString])
        precondition(MemoryRetrieval.select(life,registration:"one",query:"Weather for today's brief",now:now).records.map{$0["id"]} == [weather.id.uuidString],"A confirmed preference still applies to its own task")
        precondition(MemoryRetrieval.select(life,registration:"one",query:"please help me with this",now:now).records.isEmpty)
        for query in ["", " ", "Alex", "please help me with this"] {
            precondition(MemoryRetrieval.select(life,registration:"one",query:query,now:now,focus:[.studies]).records.isEmpty,"Focus never turns an empty targeted question into broad biography")
        }
        let abbreviations=["AI","ML","CV","UK"].map { word in PAMemory(registration:"one",text:"\(word) matters to my career",kind:.context,provenance:"Fictional human",reviewed:now) }
        for memory in abbreviations {
            let word=String(memory.text.prefix(2))
            precondition(MemoryRetrieval.select(life+abbreviations,registration:"one",query:word.lowercased(),now:now,focus:[.studies]).records.map{$0["id"]} == [memory.id.uuidString],"Meaningful short terms select their own facts")
        }
        precondition(MemoryRetrieval.tokens("in on at to we AI ML CV UK") == ["ai","ml","cv","uk"],"Short filler words remain excluded")
        precondition(MemoryRetrieval.select(life,registration:"one",now:now).records.count == 4,"Explicit broad orientation remains available without changing the saved notebook")
        let securityQuery=MemoryRetrieval.emailQuery(subject:"Security alert",sender:"Google",body:security)
        precondition(MemoryRetrieval.select(life,registration:"one",query:securityQuery,now:now).records.isEmpty)
        let style=PAMemory(registration:"one",text:"My email reply writing style should be concise.",kind:.preference,provenance:"User",reviewed:now)
        let replyQuery=MemoryRetrieval.emailQuery(subject:"Prototype review",sender:"Orion tutor",body:"Please confirm whether the prototype is ready.",reply:true)
        precondition(MemoryRetrieval.select(life+[style],registration:"one",query:replyQuery,now:now).records.map{$0["id"]} == [style.id.uuidString],"Reply writing preferences belong to drafting, without pinning unrelated weather preferences")
        var huge = older; huge.id = UUID(); huge.text = String(repeating:"🧠",count:6000)
        precondition(MemoryRetrieval.select([huge,older],registration:"one",now:now).records.map { $0["id"] } == [older.id.uuidString])
        var stable = stale; stable.certainty = .stated; stable.durability = .stable
        precondition(MemoryRules.usable(stable,registration:"one",now:now))
        stable.certainty = .inferred
        precondition(!MemoryRules.usable(stable,registration:"one",now:now))
        let quote = "read my family group chat (it is called The Zoo)"
        let edge = MemoryConnection(subject:"Me",relation:"family chat",object:"The Zoo",evidence:quote)
        precondition(MemoryConnection.valid([edge],human:quote))
        precondition(!MemoryConnection.valid([edge],human:"read a different chat"))
        let actual="I’m studying 8 modules. My work is end–to–end.\nI play football."
        precondition(MemoryEvidence.match("i'm studying 8 modules",human:actual) == "I’m studying 8 modules")
        precondition(MemoryEvidence.match("end-to-end",human:actual) == "end–to–end")
        precondition(MemoryEvidence.match("end-to-end. I play",human:actual) == "end–to–end.\nI play")
        precondition(MemoryEvidence.match("I study engineering",human:actual) == nil)
        precondition(MemoryEvidence.match("",human:actual) == nil)
        precondition(MemoryEvidence.match(".*",human:actual) == nil, "Quotes must not become regex instructions")
        let supportedEdge=MemoryConnection(subject:"You",relation:"plays",object:"Football",evidence:"i play football")
        let inventedEdge=MemoryConnection(subject:"You",relation:"lives",object:"Mars",evidence:"I live on Mars")
        let retained=MemoryEvidence.supportedConnections([supportedEdge,inventedEdge],human:actual)
        precondition(retained.count == 1 && retained[0].evidence == "I play football")
        precondition(MemoryConnection.valid(retained,human:actual))
        var family = older; family.text = "The Zoo"; family.connections = [edge]
        let connected = MemoryRetrieval.select([family],registration:"one",query:"family",now:now)
        precondition(connected.records.first?["connections"]?.contains("The Zoo") == true)
        family.organisation = .init(areas:[.people],connections:[],selfName:nil)
        let stableContext = MemoryRetrieval.record(family)
        for _ in 0..<100 { precondition(MemoryRetrieval.record(family) == stableContext,"Unchanged structured memory must produce the same context for in-flight brief revision checks") }
        var changedFamily=family;changedFamily.organisation?.areas=[.home]
        precondition(MemoryRetrieval.record(changedFamily) != stableContext,"Real organisation changes still invalidate captured context")
        family.registration = "two"
        precondition(MemoryRetrieval.select([family],registration:"one",query:"family",now:now).records.isEmpty)
        var legacy = try JSONSerialization.jsonObject(with:JSONEncoder().encode(stable)) as! [String:Any]
        for key in ["certainty","durability","connections"] { legacy.removeValue(forKey:key) }
        let legacyMemory = try JSONDecoder().decode(PAMemory.self,from:JSONSerialization.data(withJSONObject:legacy))
        precondition(legacyMemory.certainty == nil && legacyMemory.durability == nil && legacyMemory.connections == nil)
        try datedCommitmentChecks(now: now)
        print("PASS: explicit retention, provisional review, account scope, resolved archive, anchored human memory request, dated commitments, frozen projection and round-trip")
    }
    /// A dated commitment survives until its date; ties rank it first; projection text is frozen.
    static func datedCommitmentChecks(now: Date) throws {
        func sourced(_ kind: MemorySourceKind, due: Date?, memoryKind: MemoryKind = .commitment, reviewedDaysAgo: Double = 120) -> PAMemory {
            let source = MemorySourceEvidence(identity: .init(kind: kind, accountID: "fictional-account", containerID: "fictional-list", itemID: UUID().uuidString, linkedIdentity: kind == .whatsapp ? "fictional-link" : nil),
                revision: "rev-1", label: "Fictional source", quote: "Hand in the fictional dissertation", observed: now, sourceDate: due)
            return PAMemory(registration: "one", text: "The fictional dissertation hand-in is due.", kind: memoryKind, explicit: false, provenance: "Opted-in context · provisional",
                created: now.addingTimeInterval(-reviewedDaysAgo * 86400), reviewed: now.addingTimeInterval(-reviewedDaysAgo * 86400), certainty: .inferred, durability: .situational, source: source)
        }
        let future = now.addingTimeInterval(20 * 86400)
        for kind in [MemorySourceKind.calendar, .reminder] {
            let dated = sourced(kind, due: future)
            precondition(!MemoryRules.needsReview(dated, now: now) && MemoryRules.usable(dated, registration: "one", now: now), "A \(kind) commitment due in the future stays in recall past 90 days")
            precondition(!MemoryRules.needsReview(dated, now: future.addingTimeInterval(23 * 3600)), "A commitment stays through the whole of its scheduled day")
            precondition(MemoryRules.needsReview(dated, now: future.addingTimeInterval(25 * 3600)), "Once the date has passed the ordinary 90-day review applies again")
        }
        precondition(MemoryRules.needsReview(sourced(.mail, due: future), now: now) && MemoryRules.needsReview(sourced(.whatsapp, due: future), now: now), "Mail and WhatsApp dates are message dates, never a deadline")
        precondition(MemoryRules.needsReview(sourced(.calendar, due: future, memoryKind: .context), now: now), "Only commitments carry a scheduled date")
        precondition(MemoryRules.needsReview(sourced(.calendar, due: nil), now: now), "An undated commitment keeps the ordinary review")
        var human = PAMemory(registration: "one", text: "Submit the fictional form by Friday.", kind: .commitment, explicit: false, provenance: "Fictional conversation", created: now.addingTimeInterval(-120 * 86400), reviewed: now.addingTimeInterval(-120 * 86400), sourceDate: future, certainty: .stated, durability: .situational)
        precondition(MemoryRules.scheduledDate(human) == nil && MemoryRules.needsReview(human, now: now), "A conversation's message date is never read as a deadline, and prose is not parsed")
        human.reviewed = now
        // Ranking ties: an upcoming dated commitment leads, soonest first, ahead of preferences.
        var preference = PAMemory(registration: "one", text: "Fictional dissertation preference: write in the library.", kind: .preference, explicit: false, provenance: "Fictional conversation", created: now, reviewed: now, certainty: .stated, durability: .stable)
        preference.id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        var later = sourced(.calendar, due: now.addingTimeInterval(40 * 86400), reviewedDaysAgo: 0); later.text = "Fictional dissertation viva."
        var sooner = sourced(.reminder, due: now.addingTimeInterval(5 * 86400), reviewedDaysAgo: 0); sooner.text = "Fictional dissertation draft."
        var passed = sourced(.calendar, due: now.addingTimeInterval(-3 * 86400), reviewedDaysAgo: 0); passed.text = "Fictional dissertation briefing."
        let ranked = MemoryRetrieval.select([preference, passed, later, sooner], registration: "one", query: "dissertation", now: now).records.compactMap { $0["id"] }
        precondition(ranked.prefix(2) == [sooner.id.uuidString, later.id.uuidString][...], "Upcoming dated commitments rank first on ties, soonest first")
        precondition(Set(ranked.suffix(2)) == [preference.id.uuidString, passed.id.uuidString], "Preferences and past-dated commitments follow")
        // Projection text is a dependency fingerprint: these digests were produced by main (b2869cc).
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        let source = MemorySourceEvidence(identity: .init(kind: .calendar, accountID: "fictional-account", containerID: "fictional-calendar", itemID: "fictional-event"), revision: "rev-1", label: "Fictional calendar", quote: "Dissertation hand-in at the library", observed: date, sourceDate: date.addingTimeInterval(30 * 86400))
        let fixture = PAMemory(id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, registration: "owner", text: "The dissertation hand-in is at the library.", kind: .commitment, explicit: false, provenance: "Opted-in calendar context · provisional", created: date, reviewed: date, evidence: "Dissertation hand-in at the library", sourceDate: date, certainty: .inferred, durability: .situational, source: source, sourceState: .accepted)
        let stated = PAMemory(id: UUID(uuidString: "66666666-7777-8888-9999-000000000000")!, registration: "owner", text: "I prefer morning study sessions.", kind: .preference, provenance: "PA tool from human conversation", created: date, reviewed: date, sourceTurnID: "turn-1", evidence: "I prefer morning study sessions", sourceDate: date, certainty: .stated, durability: .stable)
        precondition(MemoryDependencyRules.fingerprint(MemoryRetrieval.record(fixture)) == "0ae358673dfc132daf960c2b0de78dede123a42224a295a770606589c8a47457", "Dated-commitment projection text is byte-identical to main")
        precondition(MemoryDependencyRules.fingerprint(MemoryRetrieval.record(stated)) == "0aef940a6af45f6f1fccd664f0c927b7251473454f4471dc7b00717e962464e1", "Human-fact projection text is byte-identical to main")
    }
}
