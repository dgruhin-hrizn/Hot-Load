import Foundation

func testPacingCheck() throws {
    var check = PacingCheck()
    let start = Date()
    var policy = Policy()
    policy.apps[0].name = "Private label"
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:root) }
    let engine = try Engine(Store(root:root))
    engine.offline = true
    func lock(_ name:String) -> Int32 {
        let fd = open(root.appendingPathComponent(name+".lock").path, O_RDWR|O_CREAT,0o600)
        precondition(fd >= 0 && flock(fd,LOCK_SH|LOCK_NB) == 0)
        return fd
    }
    let job = lock("client-comfyui")
    defer { close(job) }
    let demand = lock("request-omlx")
    check.begin(seconds:15,now:start)
    let before = try engine.tick(policy)
    check.record(before,policy:policy,now:start)
    check.record(before,policy:policy,now:start.addingTimeInterval(0.1))
    precondition(check.frames.count == 1 && check.rows.map(\.last.evidence) == [.pending,.observed])
    try "\(Date().timeIntervalSince1970) 12.5\n".write(to:root.appendingPathComponent("pause-gpu-comfyui"),atomically:true,encoding:.utf8)
    let live = try engine.tick(policy)
    check.record(live,policy:policy,now:start.addingTimeInterval(0.25))
    precondition(check.rows.first?.last.pause == 12.5)
    close(demand)
    check.record(try engine.tick(policy),policy:policy,now:start.addingTimeInterval(1))
    precondition(check.gaps == 2 && check.rows.map(\.last.evidence) == [.free,.idle])
    // Reapply a limit before the previous wait expires. A continuous limit
    // on the other resource must retain its own evidence independently.
    let cpu = lock("cpu-comfyui")
    defer { close(cpu) }
    policy.apps[0].cpuMax = 35
    policy.apps[0].gpuMax = 45
    let restarted = try engine.tick(policy)
    precondition(restarted.targets["comfyui"] == 45 && restarted.gpuPauseMS == nil)
    for resource in ["cpu","gpu"] {
        try "\(Date().timeIntervalSince1970) 7.25\n".write(
            to:root.appendingPathComponent("pause-\(resource)-comfyui"),atomically:true,encoding:.utf8)
    }
    let both = try engine.tick(policy)
    precondition(both.cpuPauseMS?["comfyui"] == 7.25 && both.gpuPauseMS?["comfyui"] == 7.25)
    policy.apps[0].gpuMax = nil
    policy.apps[0].cpuMax = 30
    let cpuOnly = try engine.tick(policy)
    precondition(cpuOnly.cpuPauseMS?["comfyui"] == 7.25 && cpuOnly.gpuPauseMS == nil)
    policy.mode = .off
    let off = try engine.tick(policy)
    precondition(off.cpuPauseMS == nil && off.gpuPauseMS == nil)
    policy.mode = .auto
    policy.apps[0].gpuMax = 45
    let resumed = try engine.tick(policy)
    precondition(resumed.cpuPauseMS == nil && resumed.gpuPauseMS == nil)
    var mixed = live
    mixed.cpuTargets = ["comfyui":35]
    mixed.cpuPauseMS = ["comfyui":Double.nan]
    mixed.memoryLimited = ["comfyui"]
    mixed.pilotGPU = ["comfyui":"Private reason"]
    check.record(mixed,policy:policy,now:start.addingTimeInterval(1.25))
    precondition(check.rows.last?.last.evidence == .pending)
    precondition(check.rows.first!.last.reason.contains("Memory pressure"))
    mixed.cpuPauseMS = ["comfyui":3]
    check.record(mixed,policy:policy,now:start.addingTimeInterval(1.5))
    precondition(check.rows.last?.last.evidence == .paused)
    precondition(check.rows.first?.summary.contains("3 of 4") == true)
    let report = check.anonymousText
    for text in ["Private","comfyui","omlx","oMLX"] { precondition(!report.contains(text)) }
    precondition(report.contains("Worker 1 · CPU") && report.contains("Worker 1 · GPU"))
    check.record(mixed,policy:policy,now:start.addingTimeInterval(10000))
    precondition(!check.running && check.frames.count == 60 && check.rows.first?.last.evidence == .gap)
    check.begin(seconds:60,now:start)
    for n in 0...240 {
        check.record(Snapshot(),policy:policy,now:start.addingTimeInterval(Double(n)/4))
    }
    precondition(!check.running && check.frames.count == 240 && check.rows.isEmpty && check.gaps == 0)
    check.begin(seconds:30,now:start)
    check.record(nil,policy:policy,now:start)
    check.stop()
    check.record(mixed,policy:policy,now:start.addingTimeInterval(1))
    precondition(check.gaps == 1 && check.frames.count == 1)
    print("PASS native diagnostics, isolated live waits, CPU/GPU separation, redaction, gaps, stop and reset")
}
