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
                ForEach(model.resident.keys.sorted(),id:\.self) { name in
                    HStack { Text(name); Spacer(); Text(bytes(model.resident[name]) + " resident") }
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
        let reading = MemoryReading()
        if let last = memorySamples.last, reading.id.timeIntervalSince(last.id) < 4.9 { return }
        memorySamples.removeAll { reading.id.timeIntervalSince($0.id) > 900 }
        memorySamples.append(reading)
        guard dashboardPage == .performance else { return }
        let watched = Set(policy.apps.compactMap(\.bundleID))
        var values = [String:UInt64]()
        for app in NSWorkspace.shared.runningApplications {
            guard let bundle = app.bundleIdentifier, watched.contains(bundle),
                  let value = MemoryReading.resident(app.processIdentifier) else { continue }
            values[app.localizedName ?? bundle,default:0] += value
        }
        resident = values
    }
}
