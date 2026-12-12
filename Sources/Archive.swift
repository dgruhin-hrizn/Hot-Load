import Foundation

struct ActivityMinute:Codable,Identifiable {
    var id:Int
    var ticks = 0
    var busy = 0
    var concurrent = 0
    var reduced = 0
    var paused = 0
    var requested = 0
    var gpuSum = 0
    var gpuCount = 0
    var cpuSum = 0
    var cpuCount = 0
    var workers = [String:Int]()
}

struct ActivityArchive {
    var minutes = [ActivityMinute]()
    var lastWrite = Date.distantPast
    var lastTick = Date.distantPast
    static let file = "activity-v1.json"
    static func bucket(_ now:Date)->Int { Int(now.timeIntervalSince1970/60) }
    mutating func prune(_ now:Date) {
        let current = Self.bucket(now)
        minutes.removeAll { $0.id <= current-10080 || $0.id > current }
    }
    mutating func record(_ snap:Snapshot, cpu:Int?, at now:Date) {
        guard now < lastTick || now.timeIntervalSince(lastTick) >= 0.9 else { return }
        lastTick = now
        let current = Self.bucket(now)
        if minutes.last?.id != current {
            prune(now)
            minutes.append(ActivityMinute(id:current))
        }
        let i = minutes.count-1
        minutes[i].ticks += 1
        let active = Set(snap.targets.keys).union(snap.cpuTargets.keys)
        if !active.isEmpty { minutes[i].busy += 1 }
        for id in active { minutes[i].workers[id,default:0] += 1 }
        if snap.targets.count > 1 || snap.cpuTargets.count > 1 { minutes[i].concurrent += 1 }
        if snap.cooling?.reduced.isEmpty == false || snap.memoryLimited?.isEmpty == false { minutes[i].reduced += 1 }
        if let v = snap.load { minutes[i].gpuSum += v; minutes[i].gpuCount += 1 }
        if let cpu { minutes[i].cpuSum += cpu; minutes[i].cpuCount += 1 }
        let gpu = snap.clients.filter { (snap.targets[$0] ?? 100) < 100 }
        let cpuIDs = snap.cpuTargets.filter { $0.value < 100 }.keys
        minutes[i].requested += gpu.count + cpuIDs.count
        minutes[i].paused += gpu.filter { snap.gpuPauseMS?[$0] != nil }.count + cpuIDs.filter { snap.cpuPauseMS?[$0] != nil }.count
    }
    mutating func flush(_ store:Store, at now:Date, force:Bool = false) throws {
        guard force || lastWrite > now || now.timeIntervalSince(lastWrite) >= 60 else { return }
        prune(now)
        try store.write(minutes,Self.file)
        lastWrite = now
    }
}
