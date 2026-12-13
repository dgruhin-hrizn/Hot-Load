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
    struct Sample {
        let evidence: Evidence
        var target: Int?
        var reason = ""
        var pause: Double?
        var startsPeriod = false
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
                let sample: Sample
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
                frame[key] = sample
            }
        }
        frames.append(frame)
    }

    // Include only fixed labels, numeric evidence and capture-relative positions.
    var anonymousText: String {
        var lines = ["Hot Load · Pacing check", "\(frames.count) samples at 4 Hz · \(gaps) unavailable",
                     "Recent waits can appear for two seconds. Samples do not count distinct pauses."]
        var numbers = [String:Int]()
        for row in rows {
            if numbers[row.id.id] == nil { numbers[row.id.id] = numbers.count+1 }
            lines.append("\nWorker \(numbers[row.id.id]!) · \(row.id.resource) · \(row.summary)")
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
