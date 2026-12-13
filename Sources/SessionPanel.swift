import SwiftUI
import Charts
import AppKit

struct SessionPoint: Identifiable {
    let id = UUID()
    let time: Date
    let app: String
    let value: Double
    let metric: String
    var competing = false
}

struct SharingChange: Identifiable {
    let id = UUID()
    let time: Date
    let shared: Bool
}

extension Controller {
    func recordSession(_ state: Snapshot, at now:Date) {
        let cutoff = now.addingTimeInterval(-900)
        measurements.removeAll { $0.time < cutoff }
        transitions.removeAll { $0.time < cutoff }
        let shared = state.mode != .off && state.targets.count > 1
        if shared != wasSharing {
            if shared || wasSharing != nil { transitions.append(.init(time:now,shared:shared)) }
            wasSharing = shared
        }
        renderLog.poll(now:now)
        if !state.clients.contains("comfyui") || renderLog.acknowledgement == nil { acknowledged = nil; lastAck = renderLog.acknowledgement?.0 }
        else if let change = renderLog.acknowledgement, change.0 > (lastAck ?? .distantPast) {
            acknowledged = change.1; lastAck = change.0
        }
        func append(_ id:String, _ value:Double, _ metric:String) {
            measurements.append(.init(time:now,app:id,value:value,metric:metric,competing:state.targets.count > 1))
        }
        for (id,rate) in state.rates { append(id,rate,"tok/s") }
        for (id,seconds) in state.stepSeconds ?? [:] {
            if let stamp = state.stepTimestamps?[id], stamp != lastStepStamps[id] {
                append(id,seconds,"s/step")
                lastStepStamps[id] = stamp
            }
        }
        if policy.apps.contains(where:{ $0.id == "comfyui" }), state.stepSeconds?["comfyui"] == nil,
           let (time,seconds) = renderLog.step, time > (lastLogStep ?? .distantPast) {
            if let exact = renderLog.completedStep, exact.0 == time {
                append("comfyui",exact.1,"s/step")
            } else {
                append("comfyui",seconds,"s/it")
            }
            lastLogStep = time
        }
    }

    func connection(_ app:Workload,cpu:Bool) -> String {
        let target = (cpu ? snap.cpuTargets : snap.targets)[app.id]
        let connected = cpu ? target != nil : snap.clients.contains(app.id)
        if connected {
            if let ms = (cpu ? snap.cpuPauseMS : snap.gpuPauseMS)?[app.id] {
                return String(format:"Pause measured · %.1f ms",ms)
            }
            if !cpu && app.id == "comfyui", let acknowledged, acknowledged == target, acknowledged < 100 {
                return "Adapter acknowledged \(acknowledged)%"
            }
            return target == 100 ? "Connected · full speed" : "Connected · pause unconfirmed"
        }
        if !cpu && target != nil { return "Watching only" }
        if app.includedBundle != nil && snap.includedApps?.values.contains(app.id) != true { return "Closed · watching for launch" }
        if cpu { return "Waiting for CPU worker" }
        if snap.status[app.id] == "Adapter ready" { return "Connected · idle" }
        if snap.includedApps?.values.contains(app.id) == true { return "Open · waiting for GPU worker" }
        if snap.detected.contains(app.id) { return snap.status[app.id] == "Idle · observed" ? "Server online · idle" : "Server online · activity unknown" }
        return snap.status[app.id] ?? "Waiting for adapter"
    }

    func chooseRenderLog() {
        let panel = NSOpenPanel()
        panel.message = "Choose the ComfyUI server log. Hot Load reads new progress and pacing messages locally."
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let path = panel.url?.path else { return }
        setRenderLog(path)
    }
    func setRenderLog(_ path:String) {
        renderLog = RenderLog(); renderLog.path = path
        UserDefaults.standard.set(path,forKey:"renderLog")
        lastAck = nil; lastLogStep = nil; acknowledged = nil
        renderLog.poll(now:Date()); objectWillChange.send()
    }
}

struct SessionPanel: View {
    @ObservedObject var model:Controller
    var desktop = false
    var summary = false
    private var expanded: Bool { desktop || (!summary && model.historyExpanded) }
    private func average(_ points:[SessionPoint]) -> String {
        guard !points.isEmpty else { return "—" }
        let mean = points.reduce(0.0) { $0 + $1.value } / Double(points.count)
        return String(format:"%.1f  ·  %d samples",mean,points.count)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(expanded ? "Performance · 15 min" : "Latest measurements").font(.headline)
                Spacer()
                if !desktop && !model.measurements.isEmpty {
                    Button(expanded ? "Show latest" : "View charts") {
                        if summary { model.dashboardPage = .performance } else { model.historyExpanded.toggle() }
                    }
                        .buttonStyle(.plain).foregroundColor(mint)
                }
            }
            if desktop {
                ForEach(model.policy.apps) { app in
                    if let state = model.snap.learning?[app.id], let baseline = model.snap.references?[app.id],
                       let current = model.snap.rates[app.id], baseline > 0 {
                        VStack(alignment:.leading,spacing:6) {
                            HStack {
                                Text(app.name).bold()
                                Spacer()
                                Text("\((current/baseline).formatted(.percent.precision(.fractionLength(0)))) of solo speed")
                                    .font(.headline).monospacedDigit()
                            }
                            Text("\(current.formatted()) tok/s now · \(baseline.formatted()) tok/s solo · " + state.message)
                                .monospacedDigit()
                            if case .below = state {
                                Text("Three fresh readings fell more than 8% below goal during overlap. Check the pacing timeline before adjusting priorities.").foregroundColor(.orange)
                                Button("Open diagnostics") { model.dashboardPage = .diagnostics }
                            }
                        }.surface()
                    }
                }
            }
            if desktop && !model.measurements.isEmpty {
                Text("Samples by workload · last 15 minutes").font(.headline)
                Text("Averages include every observed sample for this app. Model changes and render stages can affect rates.").foregroundColor(.secondary)
                Grid(alignment:.leading,horizontalSpacing:28,verticalSpacing:6) {
                    GridRow {
                        Text("Workload"); Text("Metric"); Text("Alone"); Text("Concurrent")
                    }.foregroundColor(.secondary)
                    ForEach(model.policy.apps) { app in
                        ForEach(["tok/s","s/step","s/it"],id:\.self) { unit in
                            let samples = model.measurements.filter { $0.app == app.id && $0.metric == unit }
                            if !samples.isEmpty {
                                GridRow {
                                    Text(app.name); Text(unit)
                                    Text(average(samples.filter { !$0.competing }))
                                    Text(average(samples.filter { $0.competing }))
                                }.monospacedDigit()
                            }
                        }
                    }
                }.surface()
            }
            if !expanded {
                ForEach(["tok/s","s/step","s/it"],id:\.self) { metric in
                    if let point = model.measurements.last(where:{ $0.metric == metric }) {
                        HStack {
                            Text(model.policy.apps.first { $0.id == point.app }?.name ?? point.app).lineLimit(1)
                            if metric == "s/it" { Text("Estimate").foregroundColor(muted) }
                            Spacer()
                            Text("\(point.value.formatted(.number.precision(.fractionLength(1)))) \(metric)").monospacedDigit().bold()
                            Text(point.time,style:.time).font(.caption).foregroundColor(muted)
                        }.help(metric == "tok/s" ? "Latest output speed. More tokens per second means faster generation." : "Latest render interval. Fewer seconds means faster rendering.")
                    }
                }
            } else {
            ForEach(["tok/s","s/step","s/it"],id:\.self) { metric in
                let points = model.measurements.filter { $0.metric == metric }
                if !points.isEmpty {
                    Text(metric == "tok/s" ? "Generation · tokens/sec" : metric == "s/step" ? "Render · seconds/step" : "Progress estimate · seconds/iteration").font(.subheadline)
                    let end = model.lastPoint
                    Chart {
                        ForEach(points) { p in
                            PointMark(x:.value("Time",p.time),y:.value(metric,p.value))
                                .foregroundStyle(palette[model.policy.apps.firstIndex(where:{ $0.id == p.app }) ?? 0])
                                .symbolSize(8)
                        }
                        ForEach(model.transitions) { change in
                            RuleMark(x:.value("Sharing change",change.time))
                                .lineStyle(StrokeStyle(lineWidth:1,dash:[2,3]))
                                .foregroundStyle(change.shared ? Color.mint : Color.secondary)
                        }
                    }.chartXScale(domain:end.addingTimeInterval(-900)...end)
                        .chartXAxis {
                            AxisMarks(values:.stride(by:.minute,count:5)) { _ in
                                AxisGridLine(); AxisValueLabel(format:.dateTime.hour().minute())
                            }
                        }.chartLegend(.hidden).frame(height:desktop ? 155 : 58)
                    let latest = Dictionary(grouping:points,by:\.app).compactMapValues(\.last)
                    ForEach(latest.keys.sorted(),id:\.self) { id in
                        if let p = latest[id] {
                            Text("\(model.policy.apps.first { $0.id == id }?.name ?? id) · \(p.value.formatted(.number.precision(.fractionLength(1)))) \(metric) · \(p.time.formatted(date:.omitted,time:.standard))")
                                .font(.caption).monospacedDigit().foregroundColor(palette[model.policy.apps.firstIndex(where:{ $0.id == id }) ?? 0])
                        }
                    }
                }
            }
            }
            if model.measurements.isEmpty {
                Text("Rates appear when a model reports tokens or a renderer finishes a step.").font(.callout).foregroundColor(muted).fixedSize(horizontal:false,vertical:true)
                if model.policy.apps.contains(where:{$0.id == "comfyui"}) {
                    if model.renderLog.path.isEmpty {
                        Button("Connect ComfyUI progress log…") { model.chooseRenderLog() }
                    } else { Text("Listening for new ComfyUI progress").font(.callout).foregroundColor(mint) }
                }
            }
            if expanded, let change = model.transitions.last {
                Text("GPU sharing \(change.shared ? "started" : "ended") at \(change.time.formatted(date:.omitted,time:.standard)) · dashed markers on charts")
                    .font(.caption).foregroundColor(muted)
            }
            if let (time,pause) = model.renderLog.lastPause {
                Text("Last completed ComfyUI prompt · \(pause.formatted()) s paused · \(time.formatted(date:.omitted,time:.standard))").font(.caption)
            }
        }
    }
}
