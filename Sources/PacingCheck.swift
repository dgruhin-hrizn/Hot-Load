import Foundation

/// A single in-memory trace from successful coordinator ticks. Missing ticks are gaps.
struct PacingCheck {
    enum Evidence: String, CaseIterable {
        case paused = "Pause reported", pending = "Unconfirmed", observed = "Demand only"
        case free = "Unrestricted", idle = "Idle", gap = "No data"
    }
    struct Key: Hashable {
        let id: String
        let cpu: Bool
        var resource: String { cpu ? "CPU" : "GPU" }
    }
    struct Recovery: Identifiable {
        enum Outcome: String {
            case full = "Full target restored"
            case maximum = "At app maximum"
            case thermal = "Thermal pacing active"
            case memory = "Memory pressure active"
            case both = "Thermal and memory limits active"
            case limited = "Still limited · review priorities"
        }
        let id: Int
        let shared: Int
        let solo: Int
        let outcome: Outcome
        var label: String {
            String(format:"%.2f s",Double(id)/4) + " · \(shared)% shared → \(solo)% solo · " + outcome.rawValue
        }
    }
    struct Sample {
        let evidence: Evidence
        var target: Int?
        var reason = ""
        var pause: Double?
        var schedulingOff = false
        var startsPeriod = false
        var sharedLimit = false
        var recovery: Recovery?
        var detail: String {
            var parts = [evidence.rawValue]
            if let target { parts.append("\(target)% " + (evidence == .observed ? "reservation" : "target")) }
            if let pause { parts.append(String(format:"%.2f ms recent wait",pause)) }
            if !reason.isEmpty { parts.append(reason) }
            return parts.joined(separator:" · ")
        }
    }
    struct Period: Identifiable {
        let id: Int
        var end: Int
        var lowest: Int
        var confirmed: Bool
        var label: String {
            let time = String(format:"%.2f–%.2f s",Double(id)/4,Double(end)/4)
            return "\(time) · lowest target \(lowest)%"
        }
    }
    struct Row: Identifiable {
        let id: Key
        let name: String
        let samples: [Sample]
        var last: Sample { samples.last ?? Sample(evidence:.idle) }
        var recoveries: [Recovery] { samples.compactMap(\.recovery) }
        var recoverySummary: String? {
            guard let latest = recoveries.last else {
                return samples.contains(where: \.sharedLimit) ?
                    "No continuous transition to solo work captured. Keep this worker busy after the other job ends." : nil
            }
            if samples.suffix(from:latest.id+1).contains(where: \.sharedLimit) {
                return "Earlier transition · " + latest.label + ". No solo sample confirmed after the latest overlap."
            }
            return "Latest transition · " + latest.label
        }
        var limited: [Sample] { samples.filter { $0.evidence == .paused || $0.evidence == .pending } }
        var periods: [Period] {
            var result = [Period]()
            for (i,s) in samples.enumerated() {
                guard let target = s.target, s.evidence == .paused || s.evidence == .pending else { continue }
                if !s.startsPeriod, let last = result.last, last.end == i {
                    result[result.count-1] = Period(id:last.id,end:i+1,lowest:min(last.lowest,target),
                                                    confirmed:last.confirmed || s.evidence == .paused)
                } else {
                    result.append(Period(id:i,end:i+1,lowest:target,confirmed:s.evidence == .paused))
                }
            }
            return result
        }
        var summary: String {
            let limits = limited
            if let minimum = limits.compactMap(\.target).min() {
                let count = limits.filter { $0.evidence == .paused }.count
                return "Lowest target \(minimum)% · \(count) of \(limits.count) limited samples showed a recent pause"
            }
            if samples.contains(where: { $0.evidence == .observed }) {
                return "Demand can make peers yield. This signal alone cannot slow the app."
            }
            return "No limit requested during this check."
        }
    }

    private(set) var running = false
    private(set) var slots = 0
    private(set) var frames = [[Key:Sample]?]()
    private var names = [String:String]()
    private var order = [Key]()
    private var start = Date.distantPast
    private var continuous = Set<Key>()
    private var sharedTargets = [Key:Int]()
    var progress: Double { Double(frames.count) / Double(max(1,slots)) }
    var gaps: Int { frames.filter { $0 == nil }.count }
    var rows: [Row] {
        order.map { key in
            Row(id:key,name:names[key.id] ?? key.id,samples:frames.map { frame in
                guard let frame else { return Sample(evidence:.gap) }
                return frame[key] ?? Sample(evidence:.idle)
            })
        }
    }

    mutating func begin(seconds:Int, now:Date = Date()) {
        self = PacingCheck()
        slots = min(60,max(1,seconds))*4
        start = now
        running = true
    }
    mutating func stop() { running = false }

    mutating func record(_ snap:Snapshot?, policy:Policy, now:Date = Date()) {
        guard running else { return }
        let elapsed = now.timeIntervalSince(start)
        guard elapsed >= 0 else { stop(); return }
        let index = Int(min(Double(slots),elapsed*4))
        // Only compare adjacent samples from the same uninterrupted worker.
        // A brief disconnect between display samples also breaks continuity.
        sharedTargets = sharedTargets.filter { key,_ in
            guard let snap, snap.mode != .off, index <= frames.count else { return false }
            return key.cpu ? snap.cpuTargets[key.id] != nil :
                snap.clients.contains(key.id) && snap.targets[key.id] != nil
        }
        // Ticks arrive twice as often as displayed samples. Notice a brief
        // release between samples so two independent limits never merge.
        continuous = continuous.filter { key in
            guard let snap, snap.mode != .off else { return false }
            if !key.cpu && !snap.clients.contains(key.id) { return false }
            return ((key.cpu ? snap.cpuTargets : snap.targets)[key.id] ?? 100) < 100
        }
        guard index >= frames.count else { return }
        while frames.count < index { frames.append(nil) }
        if index == slots { stop(); return }

        guard let snap else { frames.append(nil); return }
        var frame = [Key:Sample]()
        for app in policy.apps {
            for cpu in [false,true] {
                let targets = cpu ? snap.cpuTargets : snap.targets
                guard let target = targets[app.id] else { continue }
                let key = Key(id:app.id,cpu:cpu)
                if !order.contains(key) {
                    order.append(key)
                    names[app.id] = app.name
                }
                var sample: Sample
                if !cpu && !snap.clients.contains(app.id) {
                    sample = Sample(evidence:.observed,target:snap.allocations[app.id] ?? target)
                } else if snap.mode == .off || target == 100 {
                    sample = Sample(evidence:.free,target:100,reason:snap.mode == .off ? "Scheduling off" : "")
                } else {
                    var reasons = [String]()
                    if !cpu && snap.cooling?.reduced.contains(app.id) == true { reasons.append("Thermal pacing") }
                    if !cpu && snap.memoryLimited?.contains(app.id) == true { reasons.append("Memory pressure") }
                    if let pilot = (cpu ? snap.pilotCPU : snap.pilotGPU)?[app.id] { reasons.append(pilot) }
                    if app.ceiling(cpu) == target { reasons.append("App maximum") }
                    if reasons.isEmpty { reasons.append(targets.count > 1 ? "Shared priority" : "Solo limit") }
                    let wait = (cpu ? snap.cpuPauseMS : snap.gpuPauseMS)?[app.id]
                    let pause = wait.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                    sample = Sample(evidence:pause == nil ? .pending : .paused,target:target,
                                    reason:reasons.joined(separator:" · "),pause:pause,
                                    startsPeriod:continuous.insert(key).inserted)
                }
                let prior = sharedTargets.removeValue(forKey:key)
                if targets.count > 1 && (sample.evidence == .paused || sample.evidence == .pending) {
                    sample.sharedLimit = true
                    sharedTargets[key] = target
                } else if targets.count == 1, let prior {
                    let heat = !cpu && snap.cooling?.reduced.contains(app.id) == true
                    let memory = !cpu && snap.memoryLimited?.contains(app.id) == true
                    let outcome: Recovery.Outcome
                    if target == 100 { outcome = .full }
                    else if heat && memory { outcome = .both }
                    else if heat { outcome = .thermal }
                    else if memory { outcome = .memory }
                    else if target == app.ceiling(cpu) { outcome = .maximum }
                    else { outcome = .limited }
                    sample.recovery = Recovery(id:index,shared:prior,solo:target,outcome:outcome)
                }
                sample.schedulingOff = snap.mode == .off
                frame[key] = sample
            }
        }
        frames.append(frame)
    }

    enum NoLimit: String {
        case off = "Scheduling was off during activity. Choose Priorities, Autopilot or Adaptive and run the check again."
        case demand = "Only demand signals appeared with scheduling on. Start a worker with a pacing adapter alongside the requesting app."
        case separate = "CPU and GPU activity overlapped on different resources. Run two jobs that share the same resource."
        case solo = "No worker shared a resource during the check. Keep a worker running while you start a second job on the same resource."
        case unrestricted = "Jobs shared a resource but workers stayed at 100%. Check app protection and Autopilot."
    }

    // Use the captured mode, never the current settings. Demand can compete
    // with a worker, but two demand signals alone cannot demonstrate pacing.
    var noLimit: NoLimit? {
        var activity = false, enabled = false, worker = false, separate = false, shared = false
        for case let frame? in frames where !frame.isEmpty {
            activity = true
            guard frame.values.first?.schedulingOff == false else { continue }
            enabled = true
            for (key,sample) in frame where sample.evidence != .observed {
                guard sample.evidence == .free else { return nil }
                worker = true
                if frame.count > 1 { separate = true }
                if frame.keys.contains(where: { $0.cpu == key.cpu && $0 != key }) { shared = true }
            }
        }
        guard activity else { return nil }
        if !enabled { return .off }
        if !worker { return .demand }
        if shared { return .unrestricted }
        return separate ? .separate : .solo
    }

    // Include only fixed labels, numeric evidence and capture-relative positions.
    var anonymousText: String {
        var lines = ["Hot Load · Pacing check", "\(frames.count) samples at 4 Hz · \(gaps) unavailable",
                     "Recent waits can appear for two seconds. Samples do not count distinct pauses."]
        if let noLimit { lines.append(noLimit.rawValue) }
        var numbers = [String:Int]()
        for row in rows {
            if numbers[row.id.id] == nil { numbers[row.id.id] = numbers.count+1 }
            lines.append("\nWorker \(numbers[row.id.id]!) · \(row.id.resource) · \(row.summary)")
            for transition in row.recoveries { lines.append(transition.label) }
            for period in row.periods {
                lines.append(period.label + (period.confirmed ? " · Pause reported" : " · Unconfirmed"))
            }
            for (index,s) in row.samples.enumerated() {
                var line = String(format:"%.2fs · ",Double(index)/4) + s.evidence.rawValue
                if let p = s.target { line += " · \(p)%" }
                if let ms = s.pause { line += String(format:" · %.2f ms",ms) }
                lines.append(line)
            }
        }
        return lines.joined(separator:"\n")
    }
}
