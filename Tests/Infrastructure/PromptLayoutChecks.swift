import Foundation

@main struct PromptLayoutChecks {
    static func main() throws {
        // Fictional Suggestions input: guidance first, messages last, same bytes for equal input.
        let input:[String:Any]=["emails":[["id":"mail_0","subject":"Fictional seminar moved"]],"localDay":"2026-11-12","reviewPolicy":["guide":"Fictional guide"],"events":[["id":"event_0","title":"Fictional seminar"]],"preferences":"Fictional preferences","zebraUnlisted":1,"alphaUnlisted":2,"earlierProposals":[],"timezone":"Europe/London"]
        let keys=PromptLayout.orderedKeys(Array(input.keys),first:PromptLayout.suggestionsFirst,last:PromptLayout.suggestionsLast)
        precondition(keys == ["reviewPolicy","preferences","timezone","events","alphaUnlisted","zebraUnlisted","earlierProposals","emails","localDay"],"Stable sections first in their fixed order, unlisted ones alphabetically, per-run ones last")
        let first=try PromptLayout.orderedJSON(input,first:PromptLayout.suggestionsFirst,last:PromptLayout.suggestionsLast)
        for _ in 0..<20 {
            let again=try PromptLayout.orderedJSON(input,first:PromptLayout.suggestionsFirst,last:PromptLayout.suggestionsLast)
            precondition(again == first,"Equal input gives equal bytes")
        }
        let decoded=try JSONSerialization.jsonObject(with:first) as! [String:Any]
        precondition(NSDictionary(dictionary:decoded).isEqual(to:input),"Ordering changes no content")
        var nextHour=input;nextHour["emails"]=[["id":"mail_0","subject":"Fictional form due Friday"]];nextHour["localDay"]="2026-11-13"
        let second=try PromptLayout.orderedJSON(nextHour,first:PromptLayout.suggestionsFirst,last:PromptLayout.suggestionsLast)
        let shared=zip(first,second).prefix{$0 == $1}.count
        let text=String(decoding:first,as:UTF8.self)
        precondition(shared >= text.range(of:"\"earlierProposals\"")!.lowerBound.utf16Offset(in:text),"A new message leaves everything before the per-run sections byte-identical")
        let sorted=try JSONSerialization.data(withJSONObject:input,options:[.sortedKeys]),sortedNext=try JSONSerialization.data(withJSONObject:nextHour,options:[.sortedKeys])
        precondition(shared > zip(sorted,sortedNext).prefix{$0 == $1}.count,"The fixed order shares a longer prefix than alphabetical keys")
        // Brief: the clock is last, so a later minute changes only the tail.
        let brief:[String:Any]=["now":"2026-11-12T12:00:00+00:00","greeting":"Good afternoon.","dayPeriod":"afternoon","localDay":"2026-11-12","calendar":[["id":"calendar_0","title":"Fictional seminar"]],"paMemory":["Fictional fact"],"emailSummaries":[["id":"mail_0"]],"reviewPolicy":["guide":"Fictional guide"]]
        let briefKeys=PromptLayout.orderedKeys(Array(brief.keys),first:PromptLayout.briefFirst,last:PromptLayout.briefLast)
        precondition(briefKeys == ["reviewPolicy","paMemory","calendar","emailSummaries","localDay","dayPeriod","greeting","now"])
        var later=brief;later["now"]="2026-11-12T12:07:00+00:00"
        let a=try PromptLayout.orderedJSON(brief,first:PromptLayout.briefFirst,last:PromptLayout.briefLast),b=try PromptLayout.orderedJSON(later,first:PromptLayout.briefFirst,last:PromptLayout.briefLast)
        precondition(zip(a,b).prefix{$0 == $1}.count > a.count-40,"A later minute changes only the end of the brief input")
        precondition(Set(PromptLayout.suggestionsFirst).isDisjoint(with:PromptLayout.suggestionsLast) && Set(PromptLayout.briefFirst).isDisjoint(with:PromptLayout.briefLast))
        let sizes=PromptLayout.sizes(input)
        precondition(sizes.keys.sorted() == input.keys.sorted() && sizes["preferences"] == "\"Fictional preferences\"".utf8.count,"Sizes are byte counts per section, no content")
        print("PASS prompt layout: fixed stable-first order, equal bytes for equal input, unchanged content, longer shared prefix than alphabetical keys, clock last in the brief, metadata-only sizes; fictional data.")
    }
}
