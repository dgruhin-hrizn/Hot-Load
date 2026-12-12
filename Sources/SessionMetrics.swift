import Foundation
import Darwin

/// Incremental, read-only input for an existing ComfyUI process. Start at EOF.
struct RenderLog {
    var path: String = ""
    private var inode: UInt64?
    private var offset: off_t = 0
    private var fragment = Data()
    private var previousProgress: (index:Int,total:Int,elapsed:Int)?
    private static let progress = try! NSRegularExpression(pattern: #"[0-9]+%\|[^\r\n]*?\|\s*([0-9]+)/([0-9]+)\s*\[([0-9:]+)<[^\]]*,\s*([0-9]+(?:\.[0-9]+)?)(s/it|it/s)\]"#)
    private(set) var step: (Date,Double)?
    private(set) var completedStep: (Date,Double)?
    private(set) var acknowledgement: (Date,Int)?
    private(set) var lastPause: (Date,Double)?
    mutating func poll(now: Date) {
        guard !path.isEmpty else { return }
        let fd = open(path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG else { return }
        if inode != info.st_ino || info.st_size < offset {
            inode = info.st_ino; offset = info.st_size; fragment.removeAll()
            previousProgress = nil; completedStep = nil; step = nil; acknowledgement = nil; lastPause = nil
            return
        }
        guard info.st_size > offset else { return }
        if info.st_size - offset > 65536 {
            offset = info.st_size; fragment.removeAll(); previousProgress = nil; completedStep = nil; step = nil; acknowledgement = nil
            return
        }
        var bytes = [UInt8](repeating:0,count:Int(info.st_size-offset))
        let n = pread(fd,&bytes,bytes.count,offset)
        guard n > 0 else { return }
        offset += off_t(n)
        for byte in bytes.prefix(n) {
            if byte == 10 || byte == 13 {
                if !fragment.isEmpty { parse(String(decoding:fragment,as:UTF8.self),now:now); fragment.removeAll() }
            } else if fragment.count < 8192 { fragment.append(byte) }
        }
    }
    private mutating func parse(_ line:String, now:Date) {
        if let marker = line.range(of:"[oMLX Pacing] target=") {
            if let value = Int(line[marker.upperBound...].prefix(while:{ $0.isNumber })) { acknowledgement = (now,value) }
        }
        if line.contains("[oMLX Pacing]"), line.contains("s added pause"),
           let seconds = line.components(separatedBy:" bursts, ").last?.components(separatedBy:"s added pause").first.flatMap(Double.init) {
            lastPause = (now,seconds); acknowledgement = nil
        }
        let text = line as NSString
        guard let m = Self.progress.firstMatch(in:line,range:NSRange(location:0,length:text.length)),
              let index = Int(text.substring(with:m.range(at:1))),
              let total = Int(text.substring(with:m.range(at:2))),
              let rate = Double(text.substring(with:m.range(at:4))), rate > 0 else { return }
        let elapsed = text.substring(with:m.range(at:3)).split(separator:":").compactMap { Int($0) }
        guard elapsed.count == 2 || elapsed.count == 3, elapsed.allSatisfy({ (0...9999).contains($0) }) else { return }
        let seconds = elapsed.reduce(0) { $0 * 60 + $1 }
        if let last = previousProgress, last.total == total, last.index + 1 == index, seconds > last.elapsed {
            completedStep = (now,Double(seconds-last.elapsed))
        }
        previousProgress = (index,total,seconds)
        step = (now,text.substring(with:m.range(at:5)) == "it/s" ? 1/rate : rate)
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
