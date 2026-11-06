import Foundation

/// Fictional workspace: placement must not depend on a source repeating a project title.
enum ReviewProjectContextChecks {
    static func run() throws {
        let applications=ReviewProjectContext.Space(id:UUID(),parentID:nil,title:"Job Applications",notes:"",status:"active",due:nil)
        let degree=ReviewProjectContext.Space(id:UUID(),parentID:nil,title:"Northwind Engineering",notes:"",status:"active",due:nil)
        let thesis=ReviewProjectContext.Space(id:UUID(),parentID:degree.id,title:"Robotics Thesis",notes:"",status:"planned",due:"2027-06-01",about:"Avery's thesis on warehouse robot navigation, supervised by Dr Rivera.")
        let garden=ReviewProjectContext.Space(id:UUID(),parentID:nil,title:"Garden",notes:"Raised beds and irrigation",status:"planned",due:nil)
        let spaces=[applications,degree,thesis,garden]
        let children=[
            ReviewProjectContext.Child(parentID:applications.id,title:"Fabrikam",notes:"Coding test due 17th Nov",done:false),
            ReviewProjectContext.Child(parentID:applications.id,title:"Apply to Contoso",notes:"",done:true),
            ReviewProjectContext.Child(parentID:thesis.id,title:"Submit interim report",notes:"",done:false)]

        precondition(ReviewProjectContext.terms("Applications APPLICATION classes").isSuperset(of:["application","classe"]),"Plurals meet their singular; words lower-cased")
        precondition(ReviewProjectContext.terms("the project task re: fw").isEmpty,"Filler and generic workspace words never match")

        let employer=ReviewProjectContext.relevant(spaces,children:children,query:"Re: Coding test deadline extension Early Careers @Fabrikam <careers@fabrikam.example> Sure, we can do this.",pinned:[])
        precondition(employer.first == applications.id,"A child task naming the employer finds its parent project when the subject never says 'Job Applications'")
        precondition(!employer.contains(garden.id),"Unrelated projects stay out of the detailed rows")

        let talk=ReviewProjectContext.relevant(spaces,children:children,query:"Final instructions: Northwind presentations. Bring your slides on a USB stick. Warehouse navigation group.",pinned:[])
        precondition(talk.first == thesis.id,"A purpose description matches before the parent title: the most specific project leads")
        precondition(talk.contains(degree.id))

        let pinned=ReviewProjectContext.relevant(spaces,children:children,query:"nothing in common",pinned:[garden.id])
        precondition(pinned == [garden.id],"Pinned context-page and earlier-proposal projects stay supplied without a word match")
        precondition(ReviewProjectContext.relevant(spaces,children:children,query:"Fabrikam",pinned:[],limit:0).isEmpty)

        let byID=Dictionary(uniqueKeysWithValues:spaces.map{($0.id,$0)})
        precondition(ReviewProjectContext.path(thesis,spaces:byID) == ["Northwind Engineering","Robotics Thesis"])
        var cycleA=ReviewProjectContext.Space(id:UUID(),parentID:nil,title:"A",notes:"",status:"active",due:nil)
        let cycleB=ReviewProjectContext.Space(id:UUID(),parentID:cycleA.id,title:"B",notes:"",status:"active",due:nil)
        cycleA.parentID=cycleB.id
        precondition(ReviewProjectContext.path(cycleA,spaces:[cycleA.id:cycleA,cycleB.id:cycleB]).count == 2,"Malformed cycles terminate")

        let map=ReviewProjectContext.directory(spaces,children:children,relevant:employer)
        precondition(map.count == 4,"Every current project is mapped, not only matched ones")
        precondition(map.compactMap{$0["path"] as? String} == ["Garden","Job Applications","Northwind Engineering","Northwind Engineering › Robotics Thesis"],"Rows read in path order")
        let thesisRow=map.first{$0["id"] as? String == thesis.id.uuidString}
        precondition((thesisRow?["about"] as? String)?.hasPrefix("Avery's thesis") == true && thesisRow?["due"] as? String == "2027-06-01" && thesisRow?["openTasks"] as? Int == 1)
        precondition(map.first{$0["id"] as? String == applications.id.uuidString}?["openTasks"] as? Int == 1,"Done tasks are not counted as open")
        precondition(map.first{$0["id"] as? String == garden.id.uuidString}?["about"] as? String == "Raised beds and irrigation","Notes stand in for a missing purpose")
        precondition(map.first{$0["id"] as? String == degree.id.uuidString}?["about"] as? String == "Not described")

        let many=(0..<400).map{ReviewProjectContext.Space(id:UUID(),parentID:nil,title:"Fictional project \($0)",notes:String(repeating:"Background. ",count:20),status:"active",due:nil)}
        let bounded=ReviewProjectContext.directory(many+[applications],children:children,relevant:[applications.id],maximumBytes:6000)
        let boundedBytes=try JSONSerialization.data(withJSONObject:bounded).count
        precondition(boundedBytes <= 6000 && bounded.count < 401,"The map stays inside its byte budget")
        precondition(bounded.contains{$0["id"] as? String == applications.id.uuidString},"Relevant projects claim the budget before the rest")
        print("Review project context checks passed")
    }
}
