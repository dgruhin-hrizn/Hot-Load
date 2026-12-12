import SwiftUI

struct PilotPanel:View {
    @ObservedObject var model:Controller
    @StateObject private var selection = PilotSelection()
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Toggle("Autopilot",isOn:Binding(get:{model.policy.autopilot == true && model.policy.mode == .auto},set:{ flag in
                model.update { $0.style = flag ? .pilot : .automatic }
            })).font(.headline).toggleStyle(.switch)
            Text("Favor interactive requests and frontmost apps during competition. Give them a two-second burst, then reserve at least 70% where possible. Keep interactive GPU workers at full speed within explicit caps and safety limits.").foregroundColor(muted)
            if model.automation.current != nil { Text("A temporary rule currently overrides your saved settings.").foregroundColor(.orange) }
            DisclosureGroup("Simulate Autopilot",isExpanded:$model.previewCompetition) {
                VStack(alignment:.leading,spacing:10) {
                    Text("Select jobs to preview steady Autopilot reservations after the burst. This preview uses saved caps and roles. Live requests, foreground changes, safety limits and temporary rules are excluded.").foregroundColor(muted)
                    Picker("Resource",selection:$selection.cpu) {
                        Text("GPU").tag(false)
                        Text("CPU").tag(true)
                    }.pickerStyle(.segmented).frame(width:220)
                    let plan = previewPlan()
                    ForEach(model.policy.apps) { app in
                        HStack {
                            Toggle(app.name,isOn:Binding(get:{!selection.excluded.contains(app.id)},set:{ on in
                                if on { selection.excluded.remove(app.id) } else { selection.excluded.insert(app.id) }
                            }))
                            Spacer()
                            if let share = plan.shares[app.id] {
                                let open = !selection.cpu && (plan.favored.contains(app.id) || app.protect == true)
                                Text("\(share)% reserved · \(open ? app.ceiling(false) : share)% target")
                                    .monospacedDigit().foregroundColor(mint)
                            }
                        }
                    }
                }.padding(.top,8)
            }
            Text("Choose a role in Applications using each row’s menu. The preview has no effect on active jobs.").font(.callout).foregroundColor(muted)
        }.surface()
    }
    func previewPlan()->FlightPlan {
        var p = model.policy
        p.mode = .auto
        p.autopilot = true
        var pilot = Autopilot()
        let ids = Set(p.apps.map(\.id)).subtracting(selection.excluded)
        _ = pilot.plan(p,active:ids,cpu:selection.cpu,requests:[],front:nil,now:0)
        return pilot.plan(p,active:ids,cpu:selection.cpu,requests:[],front:nil,now:3)
    }
}

final class PilotSelection:ObservableObject {
    @Published var excluded = Set<String>()
    @Published var cpu = false
}
