import Foundation

/// Local display names stay out of the numeric trace and the export.
struct ActivityTimeline {
    struct Lane: Hashable {
        let id:String
        let cpu:Bool
        var resource:String { cpu ? "CPU" : "GPU" }
    }
    struct Decision: Equatable {
        let percent:Int
        let observing:Bool
        let reason:String
        var label:String { "\(percent)% " + (observing ? "reserved" : "target") + " · " + reason }
    }
    struct Event: Identifiable {
        let id:Int
        let time:Date
        let lane:Lane?
        let decision:Decision?
        let prior:Int?
        var label:String {
            guard lane != nil else { return "Sampling resumed after a gap" }
            guard let decision else { return "Activity ended" }
            if let prior, prior != decision.percent { return "\(prior)% → " + decision.label }
            return decision.label
        }
    }
    // Graph samples are slower than scheduler ticks. Never attribute a wait
    // from before this change or from a later, identical limit to this event.
    func sampleTime(for event:Event) -> Date? {
        guard let position = events.firstIndex(where:{ $0.id == event.id && $0.time == event.time }),
              let frame = frames.first(where:{ $0.time >= event.time }),
              frame.time.timeIntervalSince(event.time) <= 2 else { return nil }
        for next in events.dropFirst(position + 1) {
            if next.time > frame.time { break }
            if next.lane == nil || next.lane == event.lane { return nil }
        }
        if let lane = event.lane, frame.decisions[lane] != event.decision { return nil }
        return frame.time
    }

    struct Step {
        let seconds:Double
        let estimated:Bool
    }
    struct Frame {
        let time:Date
        let cpu:Int?
        let gpu:Int?
        let temperature:Double?
        let fans:[Int]
        let decisions:[Lane:Decision]
        let waits:[Lane:Double]
        let rates:[String:Double]
        let references:[String:Double]
        let steps:[String:Step]
        let gap:Bool
        let omittedEarlierReadings:Bool
    }
    private(set) var frames = [Frame]()
    private(set) var events = [Event]()
    private(set) var names = [String:String]()
    private(set) var truncated:Date?
    private var previous = [Lane:Decision]()
    private var lastTick:Date?
    private var started:Date?
    private var gpuWindowStart:Date?
    private var interrupted = false
    private var serial = 0
    mutating func interrupt() { interrupted = true }
    mutating func clear() { self = Self() }

    // Called on scheduler ticks. Keep sub-second changes even between graph samples.
    mutating func observe(_ snap:Snapshot, policy:Policy, at time:Date) {
        if let lastTick, time < lastTick { clear() }
        let gap = interrupted || lastTick.map { time.timeIntervalSince($0) > 2 } == true
        if started == nil { started = time }
        lastTick = time
        var current = [Lane:Decision]()
        for app in policy.apps {
            let id = app.id
            for cpu in [true,false] {
                let targets = cpu ? snap.cpuTargets : snap.targets
                guard let target = targets[id] else { continue }
                names[id] = app.name
                let watching = !cpu && !snap.clients.contains(id)
                let pilot = (cpu ? snap.pilotCPU : snap.pilotGPU)?[id]
                var reasons = [String]()
                if snap.mode == .off { reasons.append("Scheduling off") }
                else {
                    if !cpu && snap.cooling?.reduced.contains(id) == true { reasons.append("Thermal pacing") }
                    if !cpu && snap.memoryLimited?.contains(id) == true { reasons.append("Memory pressure") }
                    if !watching && target < 100 && target == app.ceiling(cpu) { reasons.append("App maximum") }
                    if !cpu && !watching && app.protect == true { reasons.append("Protected") }
                    // Never copy arbitrary adapter strings into exported reasons.
                    if let pilot, ["Autopilot burst","Autopilot interactive","Autopilot background"].contains(pilot) {
                        reasons.append(pilot)
                    } else if targets.count > 1 {
                        reasons.append(!cpu && snap.mode == .adaptive ? "Adaptive sharing" : "Shared priority")
                    } else if reasons.isEmpty { reasons.append("Solo") }
                }
                current[Lane(id:id,cpu:cpu)] = Decision(percent:watching ? snap.allocations[id] ?? target : target,
                    observing:watching,reason:reasons.joined(separator:" · "))
            }
        }
        if gap {
            gpuWindowStart = time
            previous.removeAll()
            append(time,nil,nil)
        }
        if current != previous {
            for key in Set(current.keys).union(previous.keys).sorted(by: Self.ordered) where current[key] != previous[key] {
                if !key.cpu { gpuWindowStart = time }
                append(time,key,current[key])
            }
            previous = current
        }
        interrupted = false
        let cutoff = time.addingTimeInterval(-900)
        if let first = events.first, first.time < cutoff {
            events.removeFirst(events.prefix { $0.time < cutoff }.count)
        }
        if let truncated, truncated < cutoff { self.truncated = nil }
    }
    static func ordered(_ a:Lane,_ b:Lane) -> Bool { a.id == b.id ? a.cpu && !b.cpu : a.id < b.id }
    private mutating func append(_ time:Date,_ lane:Lane?,_ decision:Decision?) {
        serial += 1
        events.append(Event(id:serial,time:time,lane:lane,decision:decision,prior:lane.flatMap { previous[$0]?.percent }))
        if events.count > 4096 {
            truncated = events[511].time
            events.removeFirst(512)
        }
    }
    // Performance batches points for roughly a second. Only associate readings
    // with a graph frame if the same GPU schedule was in effect throughout.
    mutating func sample(_ snap:Snapshot, cpu:Int?, readings:[SessionPoint], at time:Date) {
        var chart = snap
        chart.rates = [:]
        var references = [String:Double]()
        var steps = [String:Step]()
        var omitted = false
        for point in readings where point.time >= (started ?? time) && point.time <= time {
            if let boundary = gpuWindowStart, point.time < boundary {
                omitted = true
                continue
            }
            if point.metric == "tok/s" {
                chart.rates[point.app] = point.value
                references[point.app] = point.soloReference
            } else {
                steps[point.app] = Step(seconds:point.value,estimated:point.metric == "s/it")
            }
        }
        chart.references = references
        sample(chart,cpu:cpu,steps:steps,at:time,omitted:omitted)
    }

    mutating func sample(_ snap:Snapshot, cpu:Int?, steps:[String:Step], at time:Date, omitted:Bool = false) {
        let hardware = snap.cooling?.hardware
        var waits = [Lane:Double]()
        for (lane,d) in previous where !d.observing && d.percent < 100 && snap.mode != .off {
            if let ms = (lane.cpu ? snap.cpuPauseMS : snap.gpuPauseMS)?[lane.id], ms.isFinite && ms > 0 {
                waits[lane] = ms
            }
        }
        let gap = frames.last.map { last in time.timeIntervalSince(last.time) > 2 ||
            events.reversed().prefix(while: { event in event.time > last.time }).contains(where: { $0.lane == nil }) } ?? false
        frames.append(Frame(time:time,cpu:cpu,gpu:snap.load,temperature:hardware?.average,fans:hardware?.fans ?? [],
            decisions:previous,waits:waits,rates:snap.rates.filter { $0.value.isFinite && $0.value > 0 },
            references:(snap.references ?? [:]).filter { $0.value.isFinite && $0.value > 0 },
            steps:steps.filter { $0.value.seconds.isFinite && $0.value.seconds > 0 },gap:gap,omittedEarlierReadings:omitted))
        let cutoff = time.addingTimeInterval(-900)
        let expired = frames.prefix { $0.time < cutoff }.count
        frames.removeFirst(max(expired,frames.count-901))
        if !names.isEmpty && (gap || expired > 0 && names.count > previous.count) {
            var used = Set(events.compactMap { $0.lane?.id })
            for frame in frames { used.formUnion(frame.decisions.keys.map(\.id)) }
            names = names.filter { used.contains($0.key) }
        }
    }

    /// Relative times, numbered workers and controlled labels only. No stored file until Save.
    var export:String {
        guard let start = frames.first?.time else { return "" }
        var numbers = [String:Int]()
        func worker(_ id:String)->String {
            if numbers[id] == nil { numbers[id] = numbers.count + 1 }
            return "Worker \(numbers[id]!)"
        }
        func when(_ time:Date)->String { String(format:"+%.3f s",time.timeIntervalSince(start)) }
        func value<T>(_ x:T?)->String { x.map { String(describing:$0) } ?? "—" }
        var lines = ["Hot Load · Activity · up to 15 minutes", "Recent waits can repeat for two seconds. Targets are not measured utilization."]
        if truncated != nil { lines.append("Event limit reached. Earlier changes omitted.") }
        for f in frames {
            let rpm = f.fans.map(String.init).joined(separator:"/")
            lines.append("\(when(f.time)) · CPU \(value(f.cpu))% · GPU \(value(f.gpu))% · GPU average \(value(f.temperature)) °C · \(rpm.isEmpty ? "—" : rpm) RPM" + (f.gap ? " · gap before sample" : ""))
            if f.omittedEarlierReadings { lines.append("Earlier performance readings omitted after a GPU change or sampling gap.") }
            for key in f.decisions.keys.sorted(by:Self.ordered) {
                var text = "\(worker(key.id)) · \(key.resource) · " + f.decisions[key]!.label
                if let wait = f.waits[key] { text += " · \(wait) ms recent pause" }
                lines.append(text)
            }
            for id in f.rates.keys.sorted() {
                var text = "\(worker(id)) · \(f.rates[id]!) tok/s"
                if let reference = f.references[id] { text += " · \(reference) solo tok/s" }
                lines.append(text)
            }
            for id in f.steps.keys.sorted() {
                let step = f.steps[id]!
                lines.append("\(worker(id)) · \(step.seconds) " + (step.estimated ? "s/it estimate" : "s/step"))
            }
        }
        lines.append("Scheduling changes")
        for event in events where event.time >= start {
            let name = event.lane.map { worker($0.id) + " · " + $0.resource + " · " } ?? ""
            lines.append(when(event.time) + " · " + name + event.label)
        }
        return lines.joined(separator:"\n")
    }
}
