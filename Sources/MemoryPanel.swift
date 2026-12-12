import SwiftUI
import AppKit
import Charts

struct MemoryPanel:View {
    @ObservedObject var model:Controller

    private func bytes(_ size:UInt64?) -> String {
        guard let size else { return "—" }
        return ByteCountFormatter.string(fromByteCount:Int64(clamping:size),countStyle:.memory)
    }

    var body:some View {
        if let reading = model.memorySamples.last {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text("Unified memory").font(.headline)
                    Spacer()
                    Text(reading.level.rawValue + " pressure").foregroundColor(reading.level == .normal ? mint : .orange)
                }
                HStack(spacing:24) {
                    Text("\(bytes(reading.used)) of \(bytes(reading.total))").font(.title2.bold())
                        .help("Estimated internal, wired and compressed pages less purgeable memory.")
                    Text("Swap used  \(bytes(reading.swap))")
                    if let first = model.memorySamples.first?.swapOut, let last = reading.swapOut, last >= first {
                        Text("Swapped out  \(bytes(last-first))").help("Since the first visible sample.")
                    }
                }.monospacedDigit()
                Chart(model.memorySamples) { point in
                    if let used = point.used {
                        LineMark(x:.value("Time",point.id),y:.value("Used %",Double(used)*100/Double(point.total)))
                            .foregroundStyle(mint)
                    }
                }.chartYScale(domain:0...100).frame(height:90)
                if !model.processReadings.isEmpty {
                    Divider()
                    Grid(alignment:.leading,horizontalSpacing:26,verticalSpacing:7) {
                        GridRow {
                            Text("Watched process")
                            Text("Footprint")
                            Text("CPU use")
                            Text("Est. CPU power")
                        }.font(.headline)
                        ForEach(model.processReadings) { sample in
                            GridRow {
                                Text(sample.name).lineLimit(1)
                                Text(bytes(sample.footprint))
                                Text(sample.percent.map { String(format:"%.1f%%",$0) } ?? "—")
                                Text(sample.watts.map { String(format:"%.3f W",$0) } ?? "—")
                            }.monospacedDigit()
                        }
                    }
                    Text("A full CPU core reads 100%. Power uses macOS process energy estimates over the last sample interval. GPU, separate helper processes and wall power are excluded. A dash means the counter is unavailable or warming up.")
                        .font(.callout).foregroundColor(muted).fixedSize(horizontal:false,vertical:true)
                } else {
                    Text("Include a running Mac app in Applications to see its memory footprint, CPU use and estimated CPU power.").font(.callout).foregroundColor(muted)
                }
                Toggle("Limit background GPU work during sustained memory pressure",isOn:Binding(
                    get:{model.policy.memoryGuard == true},set:{ enabled in model.update { $0.memoryGuard = enabled } }))
                Text("After five seconds of elevated or critical pressure, connected GPU workers are capped at 70% or 35%. Protected workers stay exempt. This slows new work and does not unload models.")
                    .font(.callout).foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
            }.surface()
        }
    }
}

extension Controller {
    func sampleMemory() {
        if let last = memorySamples.last, (0..<4.9).contains(Date().timeIntervalSince(last.id)) { return }
        let reading = MemoryReading()
        memorySamples.removeAll { reading.id.timeIntervalSince($0.id) > 900 }
        memorySamples.append(reading)
        guard dashboardPage == .performance, dashboardVisible else { processReadings = []; return }
        let watched = Set(policy.apps.compactMap(\.bundleID))
        let previous = processReadings
        processReadings = NSWorkspace.shared.runningApplications.compactMap { app -> ProcessSample? in
            guard let bundle = app.bundleIdentifier, watched.contains(bundle),
                  var sample = ProcessSample.read(app.processIdentifier,name:app.localizedName ?? bundle) else { return nil }
            sample.compare(previous.first { $0.id == sample.id })
            return sample
        }.sorted { ($0.name,$0.id) < ($1.name,$1.id) }
    }
}
