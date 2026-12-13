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
    var activity = ActivityTimeline()
    activity.observe(before,policy:policy,at:start)
    activity.sample(before,cpu:nil,steps:[:],at:start)
    check.record(before,policy:policy,now:start)
    check.record(before,policy:policy,now:start.addingTimeInterval(0.1))
    precondition(check.frames.count == 1 && check.rows.map(\.last.evidence) == [.pending,.observed])
    try "\(Date().timeIntervalSince1970) 12.5\n".write(to:root.appendingPathComponent("pause-gpu-comfyui"),atomically:true,encoding:.utf8)
    try "\(Date().timeIntervalSince1970) 85\n".write(to:root.appendingPathComponent("rate-comfyui"),atomically:true,encoding:.utf8)
    let live = try engine.tick(policy)
    var session = SessionSamples()
    session.observe(live,rateStamps:engine.observedRateStamps,at:Date())
    precondition(session.take().map(\.value) == [85])
    check.record(live,policy:policy,now:start.addingTimeInterval(0.25))
    precondition(check.rows.first?.last.pause == 12.5)
    activity.observe(live,policy:policy,at:start.addingTimeInterval(1))
    activity.sample(live,cpu:nil,steps:[:],at:start.addingTimeInterval(1))
    close(demand)
    let recovered = try engine.tick(policy)
    precondition(recovered.rates["comfyui"] == 85)
    session.observe(recovered,rateStamps:engine.observedRateStamps,at:Date())
    precondition(session.take().isEmpty)
    activity.observe(recovered,policy:policy,at:start.addingTimeInterval(2))
    activity.sample(recovered,cpu:nil,steps:[:],at:start.addingTimeInterval(2))
    precondition(activity.events.contains { $0.label == "50% → 100% target · Solo" })
    precondition(activity.frames.last!.waits.isEmpty && activity.export.contains("12.5 ms recent pause"))
    check.record(recovered,policy:policy,now:start.addingTimeInterval(1))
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
    // A report early in a trace must not turn later unconfirmed periods green.
    check.begin(seconds:15,now:start)
    func tick(_ time:Double, _ sample:Snapshot?) {
        check.record(sample,policy:policy,now:start.addingTimeInterval(time))
    }
    var active = Snapshot(targets:["comfyui":40],cpuTargets:["comfyui":35],clients:["comfyui"])
    active.gpuPauseMS = ["comfyui":1.5]
    active.cpuPauseMS = ["comfyui":2.0]
    tick(0,active)
    active.gpuPauseMS = nil
    active.cpuPauseMS = nil
    active.targets["comfyui"] = 25
    tick(0.25,active)
    active.targets["comfyui"] = 100
    tick(0.375,active) // shorter than one display sample
    active.targets["comfyui"] = 40
    tick(0.5,active)
    tick(0.75,active)
    let periods = check.rows[0].periods
    precondition(periods.map(\.confirmed) == [true,false])
    precondition(periods.map(\.lowest) == [25,40])
    precondition(periods.map(\.id) == [0,2] && periods.map(\.end) == [2,4])
    precondition(check.rows[1].periods.map(\.confirmed) == [true])
    tick(1,nil)
    tick(1.25,active)
    active.clients = []
    tick(1.5,active)
    active.clients = ["comfyui"]
    tick(1.75,active)
    precondition(check.rows[0].periods.map(\.confirmed) == [true,false,false,false])
    precondition(check.rows[1].periods.map(\.confirmed) == [true,false])
    precondition(check.anonymousText.contains("0.50–1.00 s · lowest target 40% · Unconfirmed"))
    precondition(!check.anonymousText.contains("Private"))
    check.begin(seconds:15,now:start)
    tick(0,active)
    precondition(check.rows[0].periods.map(\.confirmed) == [false])
    // A real demand lease leaves while the worker stays connected.
    policy.apps[0].gpuMax = nil
    check.begin(seconds:15,now:start)
    let request = lock("request-omlx")
    tick(0,try engine.tick(policy))
    close(request)
    tick(0.25,try engine.tick(policy))
    let release = check.rows[0].recoveries
    precondition(release.count == 1 && release[0].shared == 50 && release[0].solo == 100)
    precondition(release[0].outcome == .full && check.rows[1].recoveries.isEmpty)

    check.begin(seconds:15,now:start)
    let shared = Snapshot(targets:["comfyui":40,"omlx":60],cpuTargets:["comfyui":25,"omlx":75],clients:["comfyui"])
    var solo = Snapshot(targets:["comfyui":100],cpuTargets:["comfyui":30],clients:["comfyui"])
    tick(0,shared)
    tick(0.25,solo)
    tick(0.5,solo)
    precondition(check.rows[0].recoveries.map(\.outcome) == [.full])
    precondition(check.rows[1].recoveries.map(\.outcome) == [.maximum])
    precondition(check.rows[1].recoverySummary!.contains("25% shared → 30% solo"))
    for i in 1...4 {
        tick(Double(i),shared)
        solo.targets["comfyui"] = 35
        solo.cooling = CoolingStatus(reduced:i == 1 || i == 3 ? ["comfyui"] : [])
        solo.memoryLimited = i == 2 || i == 3 ? ["comfyui"] : nil
        solo.pilotGPU = ["comfyui":"Private reason"]
        tick(Double(i)+0.25,solo)
    }
    precondition(check.rows[0].recoveries.map(\.outcome) == [.full,.thermal,.memory,.both,.limited])
    precondition(check.rows[1].recoveries.allSatisfy { $0.outcome == .maximum })
    precondition(check.anonymousText.contains("Full target restored"))
    precondition(!check.anonymousText.contains("Private") && !check.anonymousText.contains("comfyui"))
    tick(5,shared)
    tick(5.125,nil)
    tick(5.25,solo)
    precondition(check.rows[0].recoverySummary!.contains("No solo sample"))
    for interrupted in [Snapshot(),Snapshot(mode:.off,targets:["comfyui":100],clients:["comfyui"]),Snapshot(targets:["comfyui":100])] {
        check.begin(seconds:15,now:start)
        tick(0,shared)
        tick(0.125,interrupted)
        tick(0.25,solo)
        tick(0.5,shared)
        tick(1,solo)
        precondition(check.rows.allSatisfy { $0.recoveries.isEmpty })
    }
    // Guidance follows the captured mode and simultaneous activity only.
    check.begin(seconds:15,now:start)
    tick(0,nil)
    tick(0.25,Snapshot())
    precondition(check.noLimit == nil)
    tick(0.5,Snapshot(mode:.off,targets:["omlx":100]))
    precondition(check.noLimit == .off)
    tick(0.75,Snapshot(targets:["omlx":50,"comfyui":50]))
    precondition(check.noLimit == .demand)
    tick(1,Snapshot(cpuTargets:["comfyui":100]))
    precondition(check.noLimit == .solo)
    tick(1.25,Snapshot(targets:["omlx":100],cpuTargets:["comfyui":100]))
    precondition(check.noLimit == .separate)
    tick(1.5,Snapshot(targets:["omlx":50,"comfyui":100],clients:["comfyui"]))
    precondition(check.noLimit == .unrestricted)
    precondition(check.anonymousText.contains("Check app protection") && !check.anonymousText.contains("Private"))
    tick(1.75,shared)
    precondition(check.noLimit == nil && !check.anonymousText.contains("Check app protection"))
    print("PASS actionable no-limit guidance for off, demand, solo, separate resources and unrestricted overlap")
    print("PASS CPU and GPU target recovery, caps, pressure, gaps, disconnects and private exports")
    print("PASS separate limits, short releases, adaptive changes, gaps and independent CPU/GPU evidence")
    print("PASS native diagnostics, isolated live waits, CPU/GPU separation, redaction, gaps, stop and reset")
}
