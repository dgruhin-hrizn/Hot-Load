import SwiftUI

struct SharingPicker:View {
    @ObservedObject var model:Controller
    var body:some View {
        Picker("Saved mode",selection:Binding(get:{model.policy.style},set:{ style in model.update { $0.style = style } })) {
            ForEach(SharingStyle.allCases,id:\.self) { style in Text(style.rawValue).tag(style).help(style.summary) }
        }.help(model.policy.style.summary)
    }
}

struct NextStep:View {
    @ObservedObject var model:Controller
    private var snap:Snapshot { model.snap }
    private var advice:(String,String,String,DashboardPage) {
        if snap.mode == .off {
            return ("Monitoring only","Choose Priorities for a fixed split during competition, Autopilot for short interactive bursts, or Adaptive for a measured token goal.","Preview Autopilot",.automation)
        }
        if snap.memoryLimited?.isEmpty == false || snap.cooling?.reduced.isEmpty == false {
            let heat = snap.cooling?.reduced.isEmpty == false
            return (heat ? "Heat is limiting work" : "Memory pressure is limiting work",
                    "Raising an app’s priority won’t remove this limit. Review current pressure and your safety settings before changing the split.",
                    heat ? "Review cooling" : "Check pressure",heat ? .cooling : .performance)
        }
        for app in model.policy.apps {
            if case .below(let goal) = snap.learning?[app.id], let rate = snap.rates[app.id] {
                return ("Generation below goal","\(app.name) is at \(rate.formatted()) tok/s against a learned goal of \(goal) tok/s. Three recent readings were low while jobs overlapped. Check for pauses and competing work.","Review performance",.performance)
            }
        }
        let limits = WorkerLimit.current(snap)
        if !limits.isEmpty {
            if let first = limits.first(where:{ !$0.confirmed }) {
                let name = model.policy.apps.first(where:{ $0.id == first.id })?.name ?? first.id
                let confirmed = limits.filter(\.confirmed).count
                let title = confirmed == 0 ? "Waiting for pacing evidence" : "\(confirmed) of \(limits.count) limits confirmed"
                return (title,"\(name) has a \(first.target)% \(first.resource) target with no recent pause reported. Short jobs may finish before reporting. Check the adapter while work continues.","Review adapters",.diagnostics)
            }
            return ("Pacing confirmed","Every connected worker with a reduced target reported a recent wait. Compare throughput and background progress for the same model and workload.","Compare performance",.performance)
        }
        if !snap.targets.isEmpty && snap.clients.isEmpty {
            return ("Demand detected","An observer can reserve time for a request. A cooperating background adapter must actually yield. Connect the job you want to slow down.","Find adapters",.applications)
        }
        if snap.targets.isEmpty && snap.cpuTargets.isEmpty {
            return ("Start with two jobs","Connect a background worker in Applications, then start an interactive request. The live target shows the requested limit. A measured pause confirms that the worker yielded.","See a sample split",.automation)
        }
        return ("No pacing needed","Workers can run freely within their limits. Simulate another job to see how reservations change without starting it.","Preview competition",.automation)
    }
    var body:some View {
        let item = advice
        HStack(spacing:16) {
            Image(systemName:"lightbulb").foregroundColor(mint).font(.title2)
            VStack(alignment:.leading,spacing:5) {
                Text(item.0).font(.headline)
                Text(item.1).foregroundColor(muted).fixedSize(horizontal:false,vertical:true)
            }
            Spacer()
            Button(item.2) {
                if item.3 == .automation { model.previewCompetition = true }
                model.dashboardPage = item.3
            }.fixedSize()
        }.surface()
    }
}
