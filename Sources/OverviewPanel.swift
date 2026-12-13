import SwiftUI

extension View {
    func surface(_ color:Color = .white) -> some View {
        padding(13).frame(maxWidth:.infinity,alignment:.leading)
            .background(color.opacity(0.055),in:RoundedRectangle(cornerRadius:13))
            .overlay(RoundedRectangle(cornerRadius:13).stroke(color.opacity(0.10)))
    }
}

extension Controller {
    func budgetLabel(_ app:Workload,cpu:Bool) -> String {
        let id = app.id
        if !cpu && !snap.clients.contains(id), let demand = snap.targets[id] {
            if snap.mode == .off { return "Watching" }
            return "\(snap.allocations[id] ?? demand)% reserved"
        }
        guard let target = (cpu ? snap.cpuTargets : snap.targets)[id] else { return "Idle" }
        return target == 100 ? "Full speed" : "\(target)% target"
    }

    func explanation(_ app:Workload,cpu:Bool) -> String {
        if snap.mode == .off { return "Sharing and limits are off." }
        if !cpu && !snap.clients.contains(app.id) {
            return "Watching only. Other apps can yield to this one."
        }
        let effective = automation.current.map { $0.preset.apply(to:policy,favorite:$0.favorite,saved:$0.saved) } ?? policy
        return snap.reason(effective.apps.first(where:{ $0.id == app.id }) ?? app,policy:effective,cpu:cpu)
    }
}

struct OverviewPanel: View {
    @ObservedObject var model:Controller
    var desktop = false
    private func applications() {
        if desktop { model.dashboardPage = .applications }
        else { model.mainTab = .workloads }
    }
    private var snap:Snapshot { model.snap }

    private var headline:String {
        if snap.mode == .off { return "Monitoring only" }
        if snap.targets.isEmpty && snap.cpuTargets.isEmpty { return "Waiting for work" }
        if snap.clients.isEmpty && snap.cpuTargets.isEmpty { return "Watching activity" }
        if snap.cooling?.reduced.isEmpty == false { return "Reducing GPU load for heat" }
        if snap.targets.count > 1 && !snap.clients.isEmpty && snap.cpuTargets.count > 1 { return "Sharing CPU and GPU time" }
        if snap.cpuTargets.count > 1 { return "Sharing CPU time" }
        if snap.targets.count > 1 && !snap.clients.isEmpty { return "Sharing GPU time" }
        if snap.cpuTargets.values.contains(where:{$0 < 100}) || snap.clients.contains(where:{(snap.targets[$0] ?? 100) < 100}) { return "App limits active" }
        return "Running at full speed"
    }

    var body:some View {
        let hw = snap.cooling?.hardware ?? HardwareSample()
        VStack(alignment:.leading,spacing:12) {
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Text(headline).font(.system(size:18,weight:.semibold))
                    Spacer()
                    Button("Edit priorities") { applications() }
                        .buttonStyle(.plain).foregroundColor(mint).font(.callout)
                }
                if let rule = model.automation.current {
                    Button("Active rule · " + rule.preset.rawValue) { model.dashboardPage = .automation; model.openDashboard?() }
                } else if snap.mode == .off {
                    Button("Use saved priorities") { model.update { $0.style = .automatic } }
                        .help("Restore saved priorities, limits and thermal pacing.")
                }
                if snap.targets.isEmpty && snap.cpuTargets.isEmpty {
                    Text(snap.mode == .off ? "Turn sharing on to use your saved priorities." : "Start a job in a connected app. When two jobs need the same resource, Hot Load uses your priorities.")
                        .fixedSize(horizontal:false,vertical:true).foregroundColor(muted)
                    Button("Check connections") { model.cpuPage = false; applications() }
                        .buttonStyle(.bordered)
                    ForEach(model.policy.apps) { app in
                        HStack {
                            Text(app.name).lineLimit(1)
                            Spacer()
                            Text(model.connection(app,cpu:false)).foregroundColor(muted).lineLimit(1)
                        }.font(.callout)
                    }
                }
                ForEach([false,true],id:\.self) { cpu in
                    ForEach(model.policy.apps) { app in
                        if (cpu ? snap.cpuTargets : snap.targets)[app.id] != nil {
                            Divider()
                            Button {
                                model.cpuPage = cpu
                                applications()
                                model.focusApp = app.id
                            } label: {
                                VStack(alignment:.leading,spacing:4) {
                                    HStack {
                                        Text(app.name).fontWeight(.semibold).lineLimit(1)
                                        Text(cpu ? "CPU" : "GPU").font(.caption).foregroundColor(muted)
                                        Spacer()
                                        if let evidence = WorkerEvidence(snap,id:app.id,cpu:cpu) {
                                            switch evidence {
                                            case .paused:
                                                Image(systemName:"pause.circle.fill").foregroundColor(mint)
                                                    .accessibilityLabel(evidence.summary).help(evidence.summary)
                                            case .pending:
                                                Image(systemName:"hourglass").foregroundColor(.orange)
                                                    .accessibilityLabel(evidence.summary).help(evidence.summary)
                                            default: EmptyView()
                                            }
                                        }
                                        Text(model.budgetLabel(app,cpu:cpu)).foregroundColor(mint).monospacedDigit()
                                        Image(systemName:"chevron.right").font(.caption).foregroundColor(muted)
                                    }
                                    Text(model.explanation(app,cpu:cpu)).font(.callout).foregroundColor(muted)
                                        .fixedSize(horizontal:false,vertical:true)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).help("Open this app’s \(cpu ? "CPU" : "GPU") priority.")
                        }
                    }
                }
            }.surface(mint)

            HStack(spacing:14) {
                load("CPU load",model.cpuLoad ?? model.cpuHistory.last,model.cpuHistory)
                Divider().frame(height:48)
                load("GPU load",snap.load,model.history)
            }.surface().help("System-wide utilization over the last minute, including other apps.")
            Button { if desktop { model.dashboardPage = .cooling } else { model.mainTab = .fans } } label: {
                HStack {
                    Image(systemName:"thermometer.medium").foregroundColor(mint)
                    Text(degrees(hw.average))
                    Spacer()
                    Image(systemName:"fanblades").foregroundColor(mint)
                    Text(hw.fans.isEmpty ? "RPM unavailable" : hw.fans.map(String.init).joined(separator:" / ") + " RPM")
                    Spacer()
                    Text("Fans").foregroundColor(mint)
                    Image(systemName:"chevron.right").font(.caption)
                }.monospacedDigit().contentShape(Rectangle())
            }.buttonStyle(.plain).help("Average GPU temperature and measured fan speeds. Click to manage cooling.")
            Divider()
            SessionPanel(model:model,summary:desktop)
        }.font(.system(size:13)).padding(.horizontal,2)
    }

    private func load(_ label:String,_ value:Int?,_ history:[Int]) -> some View {
        HStack {
            VStack(alignment:.leading,spacing:3) {
                Text(label).font(.caption).foregroundColor(muted)
                Text(value.map { "\($0)%" } ?? "—").font(.title2).monospacedDigit()
            }.frame(width:65,alignment:.leading)
            Sparkline(values:history).frame(height:32)
        }.frame(maxWidth:.infinity)
    }
}
