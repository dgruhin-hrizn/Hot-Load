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
    @Published var seconds = 15
    @Published var hover: Int?
}

struct PacingPanel: View {
    @ObservedObject var model: Controller
    @StateObject private var controls = CheckControls()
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
                    Picker("Duration",selection:$controls.seconds) {
                        ForEach([15,30,60],id:\.self) { Text("\($0) sec").tag($0) }
                    }.labelsHidden().frame(width:92).accessibilityLabel("Check duration")
                    Button(check.frames.isEmpty ? "Run diagnostics" : "Run again") {
                        model.pacingCheck.begin(seconds:controls.seconds)
                    }.buttonStyle(.borderedProminent).help("Observe real workers without changing priorities or starting jobs. A new check replaces the last one.")
                }
            }
            if check.frames.isEmpty && !check.running {
                Text("Run this while jobs overlap to see which apps actually pause. The check only observes activity and keeps results in memory.").foregroundColor(muted)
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
                let unconfirmed = rows.filter { !$0.limited.isEmpty && !$0.samples.contains { $0.evidence == .paused } }
                if let first = unconfirmed.first {
                    Label("No pause reported for " + first.name + " · " + first.id.resource + ". Check the adapter during sustained work.",systemImage:"exclamationmark.circle").foregroundColor(.orange)
                } else if rows.contains(where:{ !$0.limited.isEmpty }) {
                    Label("Every limited worker reported a pause during this check.", systemImage:"checkmark.circle.fill").foregroundColor(mint)
                } else {
                    Label("No pacing limit was requested. Try running two jobs together with sharing enabled.",systemImage:"info.circle").foregroundColor(muted)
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
                PacingRow(row:row,slots:check.running ? check.slots : check.frames.count)
            }
            Text("Hover over a timeline to inspect a sample. A recent pause can appear for two seconds. Unconfirmed means the worker had a limit but reported no recent wait.").font(.caption).foregroundColor(muted)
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
            if let hover, row.samples.indices.contains(hover) {
                Text(String(format:"+%.2fs · ",Double(hover)/4)+row.samples[hover].detail).font(.caption.monospacedDigit())
            } else {
                Text(row.summary).font(.caption).foregroundColor(muted)
            }
        }
    }
}
