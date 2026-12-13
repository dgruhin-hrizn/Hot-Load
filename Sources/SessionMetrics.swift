import Foundation
import Darwin

struct SessionPoint: Identifiable {
    let id = UUID()
    let time: Date
    let app: String
    let value: Double
    let metric: String
    var competing = false
    var soloReference:Double?
}

/// Normalize each concurrent reading before aggregating. The app can switch
/// models between samples, so dividing two workload-wide means is misleading.
struct OverlapSpeed {
    let total:Int
    let matched:Int
    let median:Double?

    init?(_ points:[SessionPoint], app:String) {
        let readings = points.filter {
            $0.app == app && $0.competing && $0.metric == "tok/s" && $0.value.isFinite && $0.value > 0
        }
        guard !readings.isEmpty else { return nil }
        let ratios = readings.compactMap { point -> Double? in
            guard let reference = point.soloReference, reference.isFinite, reference > 0 else { return nil }
            let ratio = point.value / reference
            return ratio.isFinite ? ratio : nil
        }.sorted()
        total = readings.count
        matched = ratios.count
        let middle = ratios.count / 2
        if ratios.isEmpty { median = nil }
        else if ratios.count.isMultiple(of:2) { median = ratios[middle-1]/2 + ratios[middle]/2 }
        else { median = ratios[middle] }
    }
}

/// The scheduler can see one report on many ticks, including across a change
/// in competition. Retain the original observation time and peer state.
struct SessionSamples {
    private struct Key:Hashable {
        let app:String
        let metric:String
    }
    private var stamps = [Key:Double]()
    private var pending = [Key:SessionPoint]()
    private var lastTick:Date?

    mutating func observe(_ state:Snapshot, rateStamps:[String:Double], at now:Date) {
        if let lastTick, now < lastTick || now.timeIntervalSince(lastTick) > 3 {
            stamps.removeAll()
            pending.removeAll()
        }
        lastTick = now
        // No producer sample remains eligible beyond the three-second step TTL.
        stamps = stamps.filter { now.timeIntervalSince1970 - $0.value <= 3 }
        for (id,rate) in state.rates {
            record(id,"tok/s",rate,rateStamps[id],now,state.targets.count > 1,reference:state.references?[id])
        }
        for (id,seconds) in state.stepSeconds ?? [:] {
            record(id,"s/step",seconds,state.stepTimestamps?[id],now,state.targets.count > 1)
        }
    }

    private mutating func record(_ app:String,_ metric:String,_ value:Double,_ stamp:Double?,_ now:Date,_ competing:Bool, reference:Double? = nil) {
        let key = Key(app:app,metric:metric)
        guard let stamp, stamp.isFinite, (0...3).contains(now.timeIntervalSince1970-stamp),
              stamp > (stamps[key] ?? -.infinity),
              value.isFinite, value > 0 else { return }
        stamps[key] = stamp
        pending[key] = SessionPoint(time:now,app:app,value:value,metric:metric,competing:competing,soloReference:reference)
    }

    mutating func take() -> [SessionPoint] {
        defer { pending.removeAll(keepingCapacity:true) }
        return pending.values.sorted { $0.time < $1.time }
    }
}

/// Incremental, read-only input for an existing ComfyUI process. Start at EOF.
struct RenderLog {
    var path: String = ""
    private var inode: UInt64?
    private var offset: off_t = 0
    private var fragment = Data()
    private var previousProgress: (index:Int,total:Int,elapsed:Int)?
    private static let progress = try! NSRegularExpression(pattern: #"[0-9]+%\|[^\r\n]*?\|\s*([0-9]+)/([0-9]+)\s*\[([0-9:]+)<[^\]]*,\s*([0-9]+(?:\.[0-9]+)?)(s/it|it/s)\]"#)
    enum ProgressReading: Equatable {
        case measured(Double), estimate(Double)
    }
    private(set) var step: ProgressReading?
    private(set) var acknowledgedTarget:Int?
    private var activeTarget:Int?
    private var markerStart:off_t?
    private var fragmentStart:off_t = 0
    private var lastTick:Date?

    // A percentage can recur in a different prompt or after a short release
    // between log polls. Never reuse a line that began before this target.
    mutating func observeTarget(_ snapshot:Snapshot?, at now:Date) {
        guard !path.isEmpty else { return }
        let gap = lastTick.map { !(0...2).contains(now.timeIntervalSince($0)) } ?? false
        lastTick = now
        let next = snapshot.flatMap { state -> Int? in
            guard state.mode != .off, state.clients.contains("comfyui"),
                  let target = state.targets["comfyui"], (1..<100).contains(target) else { return nil }
            return target
        }
        guard next != activeTarget || gap else { return }
        acknowledgedTarget = nil
        activeTarget = next
        markerStart = nil
        guard next != nil else { return }
        var info = stat()
        if lstat(path,&info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_ino == inode {
            markerStart = info.st_size
        }
    }

    private mutating func invalidateLog() {
        acknowledgedTarget = nil
        markerStart = nil
        inode = nil
        fragment.removeAll()
        previousProgress = nil
        step = nil
        lastPause = nil
    }
    private(set) var lastPause: (Date,Double)?
    mutating func poll(now: Date) {
        // Only this poll's newest update can supplement the native adapter.
        // Never replay a suppressed log reading after the adapter falls idle.
        step = nil
        guard !path.isEmpty else { return }
        let fd = open(path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { invalidateLog(); return }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG else { invalidateLog(); return }
        if inode != info.st_ino || info.st_size < offset || info.st_size - offset > 65536 {
            invalidateLog()
            inode = info.st_ino
            offset = info.st_size
            if activeTarget != nil { markerStart = offset }
            return
        }
        // If the target changed while the path was unavailable, restart
        // acknowledgement tracking at EOF without dropping progress lines.
        if activeTarget != nil && markerStart == nil { markerStart = info.st_size }
        guard info.st_size > offset else { return }
        var bytes = [UInt8](repeating:0,count:Int(info.st_size-offset))
        let n = pread(fd,&bytes,bytes.count,offset)
        guard n > 0 else { invalidateLog(); return }
        for byte in bytes.prefix(n) {
            if byte == 10 || byte == 13 {
                if !fragment.isEmpty { parse(String(decoding:fragment,as:UTF8.self),now:now); fragment.removeAll() }
            } else if fragment.count < 8192 {
                if fragment.isEmpty { fragmentStart = offset }
                fragment.append(byte)
            }
            offset += 1
        }
    }
    private mutating func parse(_ line:String, now:Date) {
        if let marker = line.range(of:"[oMLX Pacing] target=") {
            let value = Int(line[marker.upperBound...].prefix(while:{ $0.isNumber }))
            acknowledgedTarget = markerStart.map { fragmentStart >= $0 } == true && value == activeTarget ? value : nil
        }
        if line.contains("[oMLX Pacing]"), line.contains("s added pause"),
           let seconds = line.components(separatedBy:" bursts, ").last?.components(separatedBy:"s added pause").first.flatMap(Double.init) {
            lastPause = (now,seconds); acknowledgedTarget = nil
            previousProgress = nil
        }
        let text = line as NSString
        guard let m = Self.progress.firstMatch(in:line,range:NSRange(location:0,length:text.length)) else { return }
        let last = previousProgress
        previousProgress = nil
        guard let index = Int(text.substring(with:m.range(at:1))),
              let total = Int(text.substring(with:m.range(at:2))), index > 0, index <= total,
              let rate = Double(text.substring(with:m.range(at:4))), rate.isFinite, rate > 0 else { return }
        let fields = text.substring(with:m.range(at:3)).split(separator:":",omittingEmptySubsequences:false)
        let elapsed = fields.compactMap { Int($0) }
        guard fields.count == elapsed.count, (2...3).contains(elapsed.count),
              (0...9999).contains(elapsed[0]), elapsed.dropFirst().allSatisfy({ (0...59).contains($0) }) else { return }
        let seconds = elapsed.reduce(0) { $0 * 60 + $1 }
        if let last, last.total == total, last.index == index - 1, seconds > last.elapsed {
            step = .measured(Double(seconds-last.elapsed))
        } else {
            let estimate = text.substring(with:m.range(at:5)) == "it/s" ? 1/rate : rate
            guard estimate.isFinite && estimate > 0 else { return }
            step = .estimate(estimate)
        }
        previousProgress = (index,total,seconds)
    }
}

extension Snapshot {
    func reason(_ app:Workload, policy:Policy, cpu:Bool) -> String {
        let budgets = cpu ? cpuTargets : targets
        guard let target = budgets[app.id] else { return "Idle" }
        if mode == .off { return "Scheduling off" }
        let others = policy.apps.filter { $0.id != app.id && budgets[$0.id] != nil }.map(\.name)
        var parts = [String]()
        if let reason = (cpu ? pilotCPU : pilotGPU)?[app.id] { parts.append(reason) }
        if !cpu && memoryLimited?.contains(app.id) == true { parts.append("Memory pressure") }
        if !cpu && cooling?.reduced.contains(app.id) == true {
            parts.append("\(cooling?.reason ?? "Thermal limit") · thermal scale \(cooling?.scale ?? 100)%")
        }
        let beforeThermal = !cpu && app.protect == true ? app.ceiling(false) : (cpu ? target : allocations[app.id] ?? target)
        if app.ceiling(cpu) < 100 && beforeThermal == app.ceiling(cpu) { parts.append("Maximum \(app.ceiling(cpu))%") }
        if !cpu && app.protect == true { parts.append("Protected") }
        else if !others.isEmpty {
            parts.append("Sharing with " + others.joined(separator:", "))
            if !cpu && mode == .adaptive && allocations != policy.targets(Set(budgets.keys)) { parts.append("Token goal adjustment") }
        }
        return parts.isEmpty ? "Only active worker" : parts.joined(separator:" · ")
    }
}
