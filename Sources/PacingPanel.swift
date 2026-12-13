import SwiftUI
import UniformTypeIdentifiers

private extension PacingCheck.Evidence {
    var tint: Color {
        switch self {
        case .paused: return mint
        case .pending: return .orange
        case .free: return palette[0]
        case .observed: return Color(red:0.75,green:0.62,blue:1)
        case .idle: return .gray
        case .gap: return .pink
        }
    }
}

private final class CheckControls: ObservableObject {
    @Published var hover: Int?
    @Published var expanded = false
}

struct PacingPanel: View {
    @ObservedObject var model: Controller
    private var check: PacingCheck { model.pacingCheck }
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Label("Pacing check",systemImage:"waveform.path.ecg").font(.title3.bold())
                Spacer()
                if check.running {
                    ProgressView(value:check.progress).frame(width:125)
                    Text("\((check.slots-check.frames.count+3)/4)s left").monospacedDigit()
                    Button("Stop") { model.pacingCheck.stop() }.help("Keep the samples collected so far.")
                } else {
                    if !check.frames.isEmpty {
                        Button("Clear") { model.pacingCheck = PacingCheck() }.help("Discard these results from memory.")
                        Button("Export…",action:save).help("Save a text timeline with worker numbers instead of app names.")
                    }
                    Picker("Duration",selection:$model.checkSeconds) {
                        ForEach([15,30,60],id:\.self) { Text("\($0) sec").tag($0) }
                    }.labelsHidden().frame(width:92).accessibilityLabel("Check duration")
                    Button(check.frames.isEmpty ? "Run diagnostics" : "Run again") {
                        model.pacingCheck.begin(seconds:model.checkSeconds)
                    }.buttonStyle(.borderedProminent).help("Observe real workers without changing priorities or starting jobs. A new check replaces the last one.")
                }
            }
            if check.frames.isEmpty && !check.running {
                Text("Start while jobs overlap. Let one finish while the other keeps working to see whether its target returns to 100% or a saved maximum. This check only observes activity and keeps results in memory.").foregroundColor(muted)
            } else {
                results(check.rows)
            }
        }.surface()
    }

    @ViewBuilder private func results(_ rows:[PacingCheck.Row]) -> some View {
        if check.gaps > 0 {
            Label("\(check.gaps) samples unavailable. Gaps are shown in pink.",systemImage:"exclamationmark.triangle").foregroundColor(.pink)
        }
        if rows.isEmpty {
            if check.running {
                Text("Listening for activity… Start a job while the check runs.").foregroundColor(muted)
            } else if check.gaps == check.frames.count {
                Text("No scheduler samples received. Try again while your Mac is awake.")
            } else {
                HStack {
                    Text("No active workers detected. Check the adapter, then run again during a job.")
                    Spacer()
                    Button("View applications") { model.dashboardPage = .applications }
                }
            }
        } else {
            if !check.running {
                let periods = rows.flatMap(\.periods)
                let missing = periods.filter { !$0.confirmed }.count
                if missing > 0 {
                    Label(missing == 1 ? "One limited period had no reported pause. Expand the details to review it." :
                        "\(missing) limited periods had no reported pause. Expand the details to review them.",
                        systemImage:"exclamationmark.circle").foregroundColor(.orange)
                } else if !periods.isEmpty {
                    Label("Every limited period included a reported pause.",systemImage:"checkmark.circle.fill").foregroundColor(mint)
                } else if let reason = check.noLimit {
                    Label(reason.rawValue,systemImage:"info.circle").foregroundColor(muted)
                        .fixedSize(horizontal:false,vertical:true)
                }
            }
            HStack(spacing:14) {
                ForEach(PacingCheck.Evidence.allCases,id:\.self) { state in
                    HStack(spacing:5) {
                        Circle().fill(state.tint).frame(width:8,height:8)
                        Text(state.rawValue)
                    }
                }
                Spacer()
                Text("\(check.frames.count) samples").monospacedDigit()
            }.font(.caption).foregroundColor(muted)
            ForEach(rows) { row in
                Divider()
                PacingRow(row:row,slots:check.running ? check.slots : check.frames.count,finished:!check.running)
            }
            Text("Hover to inspect a sample. A wait can appear for two seconds. Short jobs may finish before reporting. Gaps split the timeline into separate periods.").font(.caption).foregroundColor(muted)
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Hot Load Pacing.txt"
        panel.message = "Includes targets and wait timings. Workloads are numbered. No names, IDs or calendar times."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try check.anonymousText.write(to:url,atomically:true,encoding:.utf8) }
        catch { model.message = error.localizedDescription }
    }
}

private struct PacingRow: View {
    let row: PacingCheck.Row
    let slots: Int
    let finished: Bool
    @StateObject private var controls = CheckControls()
    private var hover: Int? { controls.hover }
    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Text(row.id.resource).font(.caption.bold()).foregroundColor(muted)
                    .padding(.horizontal,6).padding(.vertical,2).background(.white.opacity(0.09),in:Capsule())
                Text(row.name).bold().lineLimit(1).help(row.name)
                Spacer()
                Text(row.last.detail).foregroundColor(row.last.evidence.tint).monospacedDigit().lineLimit(1).help(row.last.detail)
            }
            GeometryReader { geo in
                let step = geo.size.width / CGFloat(max(1,slots))
                Canvas { context,size in
                    for (index,s) in row.samples.enumerated() {
                        let rect = CGRect(x:CGFloat(index)*step,y:0,width:step+0.5,height:size.height)
                        context.fill(Path(rect),with:.color(s.evidence.tint))
                    }
                    if let hover {
                        context.fill(Path(CGRect(x:CGFloat(hover)*step,y:0,width:2,height:size.height)),with:.color(.white))
                    }
                }.background(.white.opacity(0.07)).clipShape(RoundedRectangle(cornerRadius:4))
                    .contentShape(Rectangle()).onContinuousHover { phase in
                        if case .active(let point) = phase, step > 0 {
                            let index = Int(point.x/step)
                            controls.hover = row.samples.indices.contains(index) ? index : nil
                        } else { controls.hover = nil }
                    }
            }.frame(height:14)
            HStack {
                sampleDetail
                Spacer()
                if finished && !row.periods.isEmpty {
                    let periods = row.periods
                    let missing = periods.filter { !$0.confirmed }.count
                    Button {
                        controls.expanded.toggle()
                    } label: {
                        HStack(spacing:5) {
                            Text(missing > 0 ? "\(missing) unconfirmed" : "Period details")
                            Image(systemName:controls.expanded ? "chevron.up" : "chevron.down")
                        }.foregroundColor(missing > 0 ? .orange : mint)
                    }.buttonStyle(.plain).help("Show the start, end and lowest target for each continuous limit. Times are relative to the start of this check.")
                }
            }
            if finished, let summary = row.recoverySummary {
                Label(summary,systemImage:"arrow.right.circle")
                    .font(.callout.monospacedDigit())
                    .foregroundColor(row.recoveries.last?.outcome == .limited ? .orange : muted)
                    .fixedSize(horizontal:false,vertical:true)
                    .help("Compares the last shared target with the first solo target. Actual throughput can vary. Times are relative to the start of the check.")
            }
            if finished && controls.expanded {
                if row.recoveries.count > 1 {
                    Text("Earlier transitions").font(.caption.bold()).foregroundColor(muted)
                    ForEach(row.recoveries.dropLast()) { transition in
                        Text(transition.label).font(.callout.monospacedDigit())
                    }
                }
                ForEach(row.periods) { period in
                    HStack {
                        Text(period.label).monospacedDigit()
                        Spacer()
                        Label(period.confirmed ? "Pause reported" : "Unconfirmed",
                              systemImage:period.confirmed ? "checkmark.circle" : "questionmark.circle")
                            .foregroundColor(period.confirmed ? mint : .orange)
                    }.font(.callout).padding(.horizontal,10).padding(.vertical,6)
                        .background(.white.opacity(0.04),in:RoundedRectangle(cornerRadius:6))
                }
            }
        }
    }
    @ViewBuilder private var sampleDetail: some View {
        if let hover, row.samples.indices.contains(hover) {
            Text(String(format:"+%.2fs · ",Double(hover)/4)+row.samples[hover].detail).font(.caption.monospacedDigit())
        } else {
            Text(row.summary).font(.caption).foregroundColor(muted)
        }
    }
}
