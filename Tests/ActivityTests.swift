import Foundation

func testActivityTimeline() throws {
    var trace = ActivityTimeline()
    var policy = Policy()
    policy.apps[0].name = "Secret name"
    let epoch = Date(timeIntervalSince1970:1850000000)
    var session = SessionSamples()
    var reading = Snapshot(targets:["omlx":100],rates:["omlx":80])
    let base = epoch.timeIntervalSince1970
    session.observe(reading,rateStamps:["omlx":base],at:epoch)
    reading.targets = ["omlx":50,"comfyui":50]
    session.observe(reading,rateStamps:["omlx":base],at:epoch.addingTimeInterval(0.25))
    let solo = session.take()
    precondition(solo.count == 1 && !solo[0].competing && solo[0].time == epoch)
    session.observe(reading,rateStamps:["omlx":base],at:epoch.addingTimeInterval(1))
    precondition(session.take().isEmpty)
    // An identical rate with a new timestamp is a real sample. A step and a
    // rate with the same producer timestamp remain separate measurements.
    reading.stepTimestamps = ["omlx":base+1]
    reading.stepSeconds = ["omlx":0.9]
    session.observe(reading,rateStamps:["omlx":base+1],at:epoch.addingTimeInterval(1.25))
    reading.targets = ["omlx":100]
    session.observe(reading,rateStamps:["omlx":base+1],at:epoch.addingTimeInterval(1.5))
    let shared = session.take()
    precondition(Set(shared.map(\.metric)) == ["tok/s","s/step"] && shared.allSatisfy { $0.competing })
    session.observe(reading,rateStamps:["omlx":base+1.75],at:epoch.addingTimeInterval(1.75))
    reading.rates["omlx"] = 105
    session.observe(reading,rateStamps:["omlx":base+2],at:epoch.addingTimeInterval(2))
    precondition(session.take().map(\.value) == [105])
    session.observe(reading,rateStamps:["omlx":base+1.75],at:epoch.addingTimeInterval(2.25))
    precondition(session.take().isEmpty)
    session.observe(reading,rateStamps:["omlx":base],at:epoch)
    precondition(session.take().map(\.metric) == ["tok/s"])
    // Reproduce a change between a scheduler tick and the one-second graph.
    // Performance keeps the old point. Activity cannot attach it to a new split.
    var aligned = ActivityTimeline()
    var source = SessionSamples()
    var input = Snapshot(targets:["omlx":100],clients:["omlx"],rates:["omlx":120],
                         stepTimestamps:["omlx":base],stepSeconds:["omlx":3],references:["omlx":150])
    func observe(_ delta:Double) {
        let date = epoch.addingTimeInterval(delta)
        aligned.observe(input,policy:policy,at:date)
        source.observe(input,rateStamps:["omlx":base+delta],at:date)
    }
    observe(0)
    let earlier = source.take()
    precondition(earlier.count == 2 && earlier.allSatisfy { !$0.competing })
    input.targets = ["omlx":50,"comfyui":50]
    aligned.observe(input,policy:policy,at:epoch.addingTimeInterval(0.5))
    input.targets = ["omlx":100]
    aligned.observe(input,policy:policy,at:epoch.addingTimeInterval(0.75))
    aligned.sample(input,cpu:30,readings:earlier,at:epoch.addingTimeInterval(1))
    let withheld = aligned.frames.last!
    precondition(withheld.omittedEarlierReadings && withheld.rates.isEmpty && withheld.steps.isEmpty)
    precondition(withheld.references.isEmpty && aligned.export.contains("Earlier performance readings omitted"))
    precondition(!aligned.export.contains("120.0 tok/s"))
    observe(1.25)
    input.cpuTargets = ["comfyui":40]
    input.references = ["omlx":999]
    aligned.observe(input,policy:policy,at:epoch.addingTimeInterval(1.5))
    aligned.sample(input,cpu:30,readings:source.take(),at:epoch.addingTimeInterval(2))
    let kept = aligned.frames.last!
    precondition(!kept.omittedEarlierReadings && kept.rates["omlx"] == 120 && kept.references["omlx"] == 150)
    observe(2.25)
    aligned.interrupt()
    aligned.observe(input,policy:policy,at:epoch.addingTimeInterval(2.5))
    aligned.sample(input,cpu:30,readings:source.take(),at:epoch.addingTimeInterval(3))
    precondition(aligned.frames.last!.omittedEarlierReadings && aligned.frames.last!.rates.isEmpty)
    aligned.clear()
    aligned.observe(input,policy:policy,at:epoch.addingTimeInterval(4))
    aligned.sample(input,cpu:30,readings:earlier,at:epoch.addingTimeInterval(4))
    precondition(!aligned.frames.last!.omittedEarlierReadings && aligned.frames.last!.rates.isEmpty)
    print("PASS Activity excludes pre-change readings, preserves CPU-only transitions and pairs original baselines")
    print("PASS distinct readings, unchanged rates, batched measurements and solo versus concurrent attribution")
    let gpu = ActivityTimeline.Lane(id:"comfyui",cpu:false)
    let cpu = ActivityTimeline.Lane(id:"comfyui",cpu:true)
    let observer = ActivityTimeline.Lane(id:"omlx",cpu:false)
    var state = Snapshot(targets:["comfyui":100],clients:["comfyui"])
    func tick(_ t:Double, sample:Bool = true) {
        let date = epoch.addingTimeInterval(t)
        trace.observe(state,policy:policy,at:date)
        if sample { trace.sample(state,cpu:31,steps:[:],at:date) }
    }
    tick(0)
    precondition(trace.frames[0].temperature == nil && trace.frames[0].fans.isEmpty)
    state.targets = ["comfyui":50,"omlx":100]
    state.allocations = ["comfyui":50,"omlx":50]
    tick(0.125,sample:false)
    state.targets = ["comfyui":100]
    tick(0.25,sample:false)
    tick(1)
    precondition(trace.frames.count == 2 && trace.events.count == 5)
    precondition(trace.sampleTime(for:trace.events[0]) == epoch)
    let brief = trace.events.first { $0.lane == gpu && $0.decision?.percent == 50 }!
    precondition(trace.sampleTime(for:brief) == nil)
    let restored = trace.events.last { $0.lane == gpu }!
    precondition(trace.sampleTime(for:restored) == epoch.addingTimeInterval(1))
    let ended = trace.events.last { $0.lane == observer }!
    precondition(trace.sampleTime(for:ended) == epoch.addingTimeInterval(1))
    // A repeated target after a gap or a short release is a different limit.
    var replay = trace
    let eventTime = epoch.addingTimeInterval(1.125)
    let limit = Snapshot(targets:["comfyui":40],clients:["comfyui"])
    replay.observe(limit,policy:policy,at:eventTime)
    let firstLimit = replay.events.last!
    replay.observe(state,policy:policy,at:epoch.addingTimeInterval(1.25))
    replay.observe(limit,policy:policy,at:epoch.addingTimeInterval(1.375))
    let secondLimit = replay.events.last!
    replay.interrupt()
    replay.observe(limit,policy:policy,at:epoch.addingTimeInterval(1.5))
    replay.sample(limit,cpu:12,steps:[:],at:epoch.addingTimeInterval(2))
    precondition(replay.sampleTime(for:firstLimit) == nil && replay.sampleTime(for:secondLimit) == nil)
    precondition(replay.sampleTime(for:replay.events.last!) == epoch.addingTimeInterval(2))
    print("PASS event inspection ignores earlier samples, repeated limits and interrupted intervals")
    precondition(trace.events.filter { $0.lane == observer }.last?.label == "Activity ended")
    state.targets = ["comfyui":35,"omlx":100]
    state.cpuTargets = ["comfyui":70]
    state.cpuPauseMS = ["comfyui":7]
    state.gpuPauseMS = ["comfyui":11,"omlx":33]
    state.pilotGPU = ["comfyui":"Secret reason"]
    state.memoryLimited = ["comfyui"]
    state.cooling = CoolingStatus(hardware:HardwareSample(temperatures:[65,75],fans:[1200,1400],fanCount:2),reduced:["comfyui"])
    state.rates = ["omlx":85,"comfyui":.nan]
    state.references = ["omlx":100]
    policy.apps[0].cpuMax = 70
    let time = epoch.addingTimeInterval(2)
    trace.observe(state,policy:policy,at:time)
    trace.sample(state,cpu:40,steps:["comfyui":.init(seconds:0.78,estimated:true)],at:time)
    let frame = trace.frames.last!
    precondition(frame.temperature == 70 && frame.fans == [1200,1400])
    precondition(frame.waits == [cpu:7,gpu:11])
    precondition(frame.decisions[observer]?.observing == true && frame.decisions[observer]?.percent == 50)
    precondition(frame.decisions[cpu]?.reason == "App maximum")
    precondition(frame.decisions[gpu]!.reason.contains("Thermal pacing · Memory pressure"))
    let report = trace.export
    for secret in ["Secret","comfyui","omlx","1850000000","nan tok/s"] { precondition(!report.contains(secret)) }
    for expected in ["+0.125 s","0.78 s/it estimate","85.0 tok/s","100.0 solo tok/s","11.0 ms recent pause"] {
        precondition(report.contains(expected))
    }
    trace.interrupt()
    tick(2.25,sample:false)
    tick(3)
    precondition(trace.frames.last!.gap)
    tick(33)
    precondition(trace.frames.last!.gap)
    tick(0)
    precondition(trace.frames.count == 1 && !trace.frames[0].gap)
    for i in 1...910 {
        state.targets["comfyui"] = 35+i%2
        tick(Double(i))
    }
    precondition(trace.frames.count == 901 && trace.frames.first?.time == epoch.addingTimeInterval(10))
    precondition(trace.events.allSatisfy { $0.time >= epoch.addingTimeInterval(10) })
    for i in 1...4200 {
        state.targets["comfyui"] = 35+i%2
        tick(910+Double(i)/8,sample:false)
    }
    precondition(trace.truncated != nil && trace.events.count <= 4096)
    trace.clear()
    precondition(trace.names.isEmpty && trace.frames.isEmpty && trace.events.isEmpty && trace.export.isEmpty)
    print("PASS Activity sub-second scheduling, retention, recovery, sensors, waits, reservations and export privacy")
}
