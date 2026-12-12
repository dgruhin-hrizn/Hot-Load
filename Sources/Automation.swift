import Foundation
import AppKit
import IOKit.ps

enum Preset:String,CaseIterable,Codable {
    case balanced = "Balanced", interactive = "Interactive AI", rendering = "Rendering"
    case quiet = "Quiet", full = "Maximum throughput", custom = "Saved priorities"
    func apply(to original:Policy, favorite:String?, saved:Policy?) -> Policy {
        var value = original
        value.mode = .auto
        value.autopilot = nil
        switch self {
        case .balanced:
            value.balance()
            value.balance(cpu:true)
        case .interactive,.rendering:
            guard let favorite, value.apps.contains(where:{$0.id == favorite}) else { return original }
            value.set(favorite,75)
            value.set(favorite,75,cpu:true)
        case .quiet:
            value.mode = original.mode == .off ? .auto : original.mode
            value.autopilot = original.autopilot
            value.thermal = ThermalPolicy(profile:.quiet)
        case .full:
            value.mode = .off
        case .custom:
            guard let saved, saved.valid, Set(saved.apps.map(\.id)) == Set(value.apps.map(\.id)) else { return original }
            value.mode = saved.mode
            value.thermal = saved.thermal
            value.memoryGuard = saved.memoryGuard
            value.relativeGoal = saved.relativeGoal
            value.autopilot = saved.autopilot
            for i in value.apps.indices {
                guard let app = saved.apps.first(where:{$0.id == value.apps[i].id}) else { continue }
                value.apps[i].kind = app.kind
                value.apps[i].weight = app.weight
                value.apps[i].cpuWeight = app.cpuWeight
                value.apps[i].gpuMax = app.gpuMax
                value.apps[i].cpuMax = app.cpuMax
                value.apps[i].goal = app.goal
                value.apps[i].protect = app.protect
            }
        }
        return value.valid ? value : original
    }
}

enum Trigger:String,CaseIterable,Codable {
    case active = "Workload busy", open = "Mac app open", schedule = "Time of day", battery = "On battery", plugged = "External power"
}

struct Rule:Identifiable,Codable,Equatable {
    var id = UUID()
    var enabled = true
    var trigger = Trigger.active
    var workload = ""
    var start = 9
    var end = 17
    var preset = Preset.balanced
    var favorite:String?
    var saved:Policy?
    func matches(_ p:Policy, busy:Set<String>, bundles:Set<String>,hour:Int,onBattery:Bool?) -> Bool {
        guard enabled else { return false }
        if preset == .interactive || preset == .rendering {
            guard p.apps.contains(where:{$0.id == favorite}) else { return false }
        }
        if preset == .custom {
            guard let saved, saved.valid, Set(p.apps.map(\.id)) == Set(saved.apps.map(\.id)) else { return false }
        }
        switch trigger {
        case .active: return busy.contains(workload)
        case .open: return p.apps.contains { $0.id == workload && bundles.contains($0.bundleID ?? "") }
        case .battery: return onBattery == true
        case .plugged: return onBattery == false
        case .schedule: return start < end ? (start..<end).contains(hour) : start != end && (hour >= start || hour < end)
        }
    }
}

struct Automation {
    var rules = [Rule]()
    var current:Rule?
    var lastCheck = Date.distantPast
    mutating func resolve(_ p:Policy, snapshot:Snapshot, now:Date) -> Policy {
        if rules.isEmpty || p.mode == .off { current = nil; return p }
        if now.timeIntervalSince(lastCheck) >= 1 || now < lastCheck {
            lastCheck = now
            let busy = Set(snapshot.targets.keys).union(snapshot.cpuTargets.keys)
            let bundles = rules.contains(where:{$0.trigger == .open}) ? Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) : []
            var battery:Bool?
            if rules.contains(where:{$0.trigger == .battery || $0.trigger == .plugged}),
               let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
               let power = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() {
                battery = (power as String) == kIOPSBatteryPowerValue
            }
            let hour = Calendar.current.component(.hour,from:now)
            current = rules.first { $0.matches(p,busy:busy,bundles:bundles,hour:hour,onBattery:battery) }
        }
        guard let current else { return p }
        return current.preset.apply(to:p,favorite:current.favorite,saved:current.saved)
    }
}
