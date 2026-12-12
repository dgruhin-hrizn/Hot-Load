import SwiftUI
import Charts

extension Controller {
    func changeArchive(_ on:Bool) {
        archive = ActivityArchive()
        keepHistory = on
        do {
            if on { try archive.flush(store,at:Date(),force:true) }
            else if FileManager.default.fileExists(atPath:store.file(ActivityArchive.file).path) {
                try FileManager.default.removeItem(at:store.file(ActivityArchive.file))
            }
        } catch { message = error.localizedDescription }
    }
    func logActivity(at now:Date) {
        guard keepHistory else { return }
        archive.record(snap,cpu:cpuLoad,at:now)
        do { try archive.flush(store,at:now) }
        catch { message = error.localizedDescription; archive.lastWrite = now }
    }
}

struct ArchivePanel:View {
    @ObservedObject var model:Controller
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Toggle("Keep seven days of local activity",isOn:Binding(get:{model.keepHistory},set:model.changeArchive)).toggleStyle(.switch)
            Text("Save minute summaries and workload IDs on this Mac. Switching off deletes the archive. Rates and prompts are excluded.").foregroundColor(muted)
            if model.keepHistory {
                let rows = model.archive.minutes
                let requested = rows.reduce(0){$0+$1.requested}
                let paused = rows.reduce(0){$0+$1.paused}
                HStack(spacing:28) {
                    Label("Active · \(rows.reduce(0){$0+$1.busy}) samples",systemImage:"bolt")
                    Label("Concurrent · \(rows.reduce(0){$0+$1.concurrent})",systemImage:"square.stack")
                    Label("Heat or memory limits · \(rows.reduce(0){$0+$1.reduced})",systemImage:"thermometer.medium")
                }.monospacedDigit()
                if rows.count > 1 {
                    Chart(rows) { row in
                        if row.cpuCount > 0 {
                            PointMark(x:.value("Time",Date(timeIntervalSince1970:Double(row.id)*60)),y:.value("Load",row.cpuSum/row.cpuCount))
                                .foregroundStyle(by:.value("Resource","CPU")).symbolSize(10)
                        }
                        if row.gpuCount > 0 {
                            PointMark(x:.value("Time",Date(timeIntervalSince1970:Double(row.id)*60)),y:.value("Load",row.gpuSum/row.gpuCount))
                                .foregroundStyle(by:.value("Resource","GPU")).symbolSize(10)
                        }
                    }.chartYScale(domain:0...100).frame(height:150)
                }
                if requested > 0 {
                    Text("\(paused) of \(requested) limited worker samples included a recent measured pause.")
                    if paused == 0 && requested >= 15 { Text("No recent waits reported. Check the adapter and its telemetry before tightening limits.").foregroundColor(.orange) }
                }
                ForEach(model.policy.apps) { app in
                    let active = rows.reduce(0){$0+($1.workers[app.id] ?? 0)}
                    if active > 0 {
                        HStack { Text(app.name); Spacer(); Text("\(active) active samples").monospacedDigit() }
                    }
                }
                Text("Approximately one sample per second while awake. CPU and GPU loads are system-wide. Activity counts indicate demand, not hardware share.").font(.caption).foregroundColor(muted)
            }
        }.surface()
    }
}
