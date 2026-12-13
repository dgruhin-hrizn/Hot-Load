import Foundation

@main struct Tests {
    static func main() {
        try! testActivityTimeline()
        try! testPacingCheck()
        try! testLearning()
        let scratch = Store(root:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try! scratch.prepare()
        defer { try? FileManager.default.removeItem(at:scratch.root) }
        let launcher = Launcher("ffmpeg",store:scratch,resources:scratch.root)!
        precondition(Launcher("../test",store:scratch,resources:scratch.root) == nil)
        try! launcher.install()
        precondition(launcher.installed)
        try! launcher.remove()
        try! Data("keep".utf8).write(to:launcher.url)
        precondition((try? launcher.install()) == nil && (try? launcher.remove()) == nil)
        let prior = ProcessSample(id:42,name:"Sample",start:1,uptime:2,footprint:20,ticks:40,nanojoules:1)
        var sample = ProcessSample(id:42,name:"Sample",start:1,uptime:7,footprint:20,ticks:400,nanojoules:10_000_000_001)
        sample.compare(prior)
        precondition(sample.watts == 2 && (sample.percent ?? 0) > 0)
        sample.compare(ProcessSample(id:42,name:"Sample",start:2,uptime:3,footprint:20,ticks:40,nanojoules:1))
        precondition(sample.watts == nil && sample.percent == nil)
        sample.compare(sample)
        precondition(sample.watts == nil)
        precondition(ProcessSample.read(getpid(),name:"self") != nil)
        var archive = ActivityArchive()
        let stamp = Date()
        let activity = Snapshot(targets:["alpha":50,"beta":50],clients:["alpha"],load:65,gpuPauseMS:["alpha":3])
        archive.record(activity,cpu:10,at:stamp)
        archive.record(activity,cpu:10,at:stamp)
        precondition(archive.minutes.count==1 && archive.minutes[0].concurrent==1 && archive.minutes[0].paused==1)
        archive.record(Snapshot(),cpu:nil,at:stamp.addingTimeInterval(604800))
        precondition(archive.minutes.count==1 && archive.minutes[0].busy==0)
        var modes = Policy()
        for style in SharingStyle.allCases {
            modes.style = style
            let decoded = try! JSONDecoder().decode(Policy.self,from:JSONEncoder().encode(modes))
            precondition(decoded.style == style && decoded.valid)
        }
        modes.style = .pilot
        modes.style = .automatic
        precondition(modes.mode == .auto && modes.autopilot == nil)
        modes.style = .pilot
        precondition(Preset.quiet.apply(to:modes,favorite:nil,saved:nil).style == .pilot)
        var edge = Autopilot()
        func transition(_ ids:Set<String>,_ now:Double) -> FlightPlan {
            edge.plan(modes,active:ids,cpu:false,requests:[],front:nil,now:now)
        }
        precondition(transition(["omlx"],0).shares == ["omlx":100])
        precondition(transition(["omlx","comfyui"],1).burst)
        precondition(!transition(["comfyui"],1.2).burst)
        precondition(!transition(["omlx","comfyui"],1.3).burst)
        precondition(!transition(["omlx"],13).burst)
        precondition(transition(["omlx","comfyui"],14).burst)
        var pilot = Autopilot()
        var automatic = Policy()
        automatic.autopilot = true
        func simulate(_ time:Double, _ cpu:Bool = false) -> FlightPlan {
            pilot.plan(automatic,active:Set(automatic.apps.map(\.id)),cpu:cpu,requests:[],front:nil,now:time)
        }
        precondition(simulate(0).shares["omlx"] == 85)
        precondition(simulate(3).shares["comfyui"] == 30)
        automatic.apps[1].gpuMax = 40
        precondition(simulate(4).shares["comfyui"] == 60)
        automatic.apps[1].gpuMax = nil
        precondition(simulate(5,true).shares["comfyui"] == 50)
        automatic.mode = .off
        precondition(simulate(6).shares["comfyui"] == 100)
        automatic.mode = .auto
        for n in 2...12 {
            if n > 2 { automatic.add(Workload(id:"w"+String(n),name:"Test",weight:1,source:.client)) }
            for i in 1..<n {
                for j in automatic.apps.indices { automatic.apps[j].kind = j < i ? .interactive : .batch }
                let plan = simulate(Double(n*20+i))
                precondition(plan.shares.values.reduce(0,+)==100 && plan.shares.values.allSatisfy{$0>0})
            }
        }
        print("PASS Autopilot burst, caps, off, CPU and 66 contention groups")
        print(try! Checks.benchmark())
        precondition(Checks.newer("v1.10.0",than:"1.9.0"))
        precondition(!Checks.newer("v1.0.1-rc",than:"1.0.0"))
        var original = Policy()
        original.apps[0].port = 1234
        original.apps[0].name = "Hidden"
        let profile = try! JSONEncoder().encode(Checks.profile(original))
        precondition(!String(decoding:profile,as:UTF8.self).contains("Hidden"))
        precondition(try! Checks.restore(profile,to:original) == original)
        precondition((try? Checks.restore(Data(),to:original)) == nil)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:path) }
        try! Data("Ignore old logs\n".utf8).write(to:path)
        var log = RenderLog()
        log.path = path.path
        log.poll(now:Date())
        let limited = Snapshot(targets:["comfyui":50],clients:["comfyui"])
        log.observeTarget(limited,at:Date())
        let handle = try! FileHandle(forWritingTo:path)
        try! handle.seekToEnd()
        try! handle.write(contentsOf:Data("[oMLX Pacing] target=50%\n 25%|██| 2/8 [00:12<00:40, 6.25s/it]\r".utf8))
        log.poll(now:Date())
        precondition(log.acknowledgedTarget == 50 && log.step == .estimate(6.25))
        try! handle.write(contentsOf:Data("[oMLX Pacing] 8 bursts, 1.25s added pause\n".utf8))
        log.poll(now:Date())
        precondition(log.acknowledgedTarget == nil && log.lastPause?.1 == 1.25)
        let tick = Date()
        func appendMarker(_ line:String) { try! handle.write(contentsOf:Data(line.utf8)) }
        func progress(_ index:Int, _ elapsed:String, total:Int = 8) {
            appendMarker(" 50%|██| \(index)/\(total) [\(elapsed)<00:40, 2.00it/s]\r")
        }
        // A completed prompt must break continuity even at matching step counts.
        progress(3,"00:18")
        log.poll(now:tick)
        precondition(log.step == .estimate(0.5))
        progress(4,"00:23")
        log.poll(now:tick)
        precondition(log.step == .measured(5))
        // A poll that also had native telemetry must not leak its step into the next poll.
        log.poll(now:tick)
        precondition(log.step == nil)
        progress(5,"00:29")
        progress(7,"00:36")
        log.poll(now:tick)
        precondition(log.step == .estimate(0.5))
        progress(8,"00:39")
        log.poll(now:tick)
        precondition(log.step == .measured(3))
        progress(Int.max,"00:01",total:Int.max)
        progress(1,"00:02",total:Int.max)
        log.poll(now:tick)
        precondition(log.step == .estimate(0.5))
        progress(2,"00:78",total:Int.max)
        progress(3,"00::05",total:Int.max)
        progress(9,"00:07")
        log.poll(now:tick)
        precondition(log.step == nil)
        print("PASS fresh render steps, batched estimates, prompt boundaries and malformed progress")
        let marker = "[oMLX Pacing] target=50%\n"
        for boundary:Snapshot? in [nil,Snapshot(),Snapshot(mode:.off,targets:["comfyui":50],clients:["comfyui"]),
                                  Snapshot(targets:["comfyui":50]),Snapshot(targets:["comfyui":100],clients:["comfyui"]),
                                  Snapshot(targets:["comfyui":40],clients:["comfyui"])] {
            appendMarker(marker)
            log.poll(now:tick)
            precondition(log.acknowledgedTarget == 50)
            appendMarker(marker) // unread bytes from the prior limit
            log.observeTarget(boundary,at:tick)
            log.observeTarget(limited,at:tick)
            log.poll(now:tick)
            precondition(log.acknowledgedTarget == nil)
        }
        appendMarker("[oMLX Pacing] target=")
        log.poll(now:tick)
        log.observeTarget(nil,at:tick)
        log.observeTarget(limited,at:tick)
        appendMarker("50%\n")
        log.poll(now:tick)
        precondition(log.acknowledgedTarget == nil)
        appendMarker(marker)
        log.poll(now:tick)
        precondition(log.acknowledgedTarget == 50)
        log.observeTarget(limited,at:tick.addingTimeInterval(3))
        precondition(log.acknowledgedTarget == nil)
        appendMarker(marker)
        log.poll(now:tick.addingTimeInterval(3))
        precondition(log.acknowledgedTarget == 50)
        try! handle.close()
        try! Data(marker.utf8).write(to:path,options:.atomic)
        log.poll(now:tick.addingTimeInterval(4))
        precondition(log.acknowledgedTarget == nil && log.lastPause == nil && log.step == nil)
        let fresh = try! FileHandle(forWritingTo:path)
        try! fresh.seekToEnd()
        try! fresh.write(contentsOf:Data(marker.utf8))
        try! fresh.close()
        log.poll(now:tick.addingTimeInterval(5))
        precondition(log.acknowledgedTarget == 50)
        print("PASS log acknowledgement boundaries, unread lines, partial markers, and scheduler gaps")
        var reference = SoloReference()
        for tick in 0..<8 {
            let result = reference.observe(key:"a",stamp:Double(tick),rate:110,now:Double(tick),solo:true)
            precondition(result == (tick == 7 ? 110 : nil))
        }
        precondition(reference.observe(key:"b",stamp:8,rate:70,now:8,solo:false) == nil)
        precondition(reference.observe(key:"a",stamp:9,rate:70,now:950,solo:false) == nil)
        var rule = Rule()
        rule.trigger = .schedule
        rule.start = 22
        rule.end = 6
        precondition(rule.matches(Policy(),busy:[],bundles:[],hour:0,onBattery:false))
        precondition(!rule.matches(Policy(),busy:[],bundles:[],hour:6,onBattery:false))
        var automation = Automation(rules:[Rule(workload:"omlx",preset:.interactive,favorite:"omlx")])
        let start = Date()
        let busySnapshot = Snapshot(targets:["omlx":100])
        let temporary = automation.resolve(Policy(),snapshot:busySnapshot,now:start)
        precondition(temporary.apps[1].weight == 75 && temporary.apps[1].cpuShare == 75)
        precondition(automation.resolve(Policy(),snapshot:Snapshot(),now:start.addingTimeInterval(2)) == Policy())
        var guardPolicy = Policy()
        guardPolicy.memoryGuard = true
        guardPolicy.apps[1].protect = true
        var pressureGuard = MemoryGuard()
        var observed = Snapshot(targets:["comfyui":90,"omlx":100],clients:["comfyui","omlx"])
        pressureGuard.apply(.warning,now:0,policy:guardPolicy,snapshot:&observed)
        precondition(observed.targets["comfyui"] == 90)
        pressureGuard.apply(.critical,now:6,policy:guardPolicy,snapshot:&observed)
        precondition(observed.targets == ["comfyui":35,"omlx":100])
        pressureGuard.apply(.normal,now:7,policy:guardPolicy,snapshot:&observed)
        precondition(pressureGuard.since == nil)
        var p = Policy()
        for n in 2...12 {
            if n > 2 { p.add(Workload(id:"test-\(n)",name:"Test",weight:1,source:.client)) }
            for value in 0...100 {
                p.set(p.apps[value % n].id,value)
                precondition(p.valid && p.apps.count == n)
                let selected = Set(p.apps.prefix((value % n)+1).map(\.id))
                let targets = p.targets(selected)
                precondition(targets.values.reduce(0,+) == 100 && targets.values.min()! >= 1)
            }
        }
        for n in (3...12).reversed() { p.remove("test-\(n)"); precondition(p.valid) }
        p.balance()
        p.set("comfyui",20)
        precondition(p.targets(["comfyui"]) == ["comfyui":100])
        let pair:Set<String> = ["comfyui","omlx"]
        p.set("comfyui",70,cpu:true)
        precondition(p.valid && p.targets(pair)["comfyui"] == 20 && p.targets(pair,cpu:true)["comfyui"] == 70)
        p.apps[0].cpuMax = 40
        p.apps[1].gpuMax = 35
        precondition(p.targets(pair,cpu:true) == ["comfyui":40,"omlx":60])
        precondition(p.targets(pair) == ["comfyui":65,"omlx":35])
        precondition(p.targets(["omlx"]) == ["omlx":35] && p.targets(["omlx"],cpu:true) == ["omlx":100])
        p.apps[0].gpuMax = 10
        precondition(p.targets(pair) == ["comfyui":10,"omlx":35])
        p.apps[0].cpuMax = 0
        precondition(!p.valid)
        p = Policy()
        p.mode = .off
        precondition(p.targets(["omlx","comfyui"]) == ["omlx":100,"comfyui":100])
        precondition(LocalProbe.generating(["active_models":["models":[["generating":[],"prefilling":[1]]]]]) == false)
        precondition(LocalProbe.generating(["active_models":["models":[["generating":[1]]]]]) == true)
        precondition(LocalProbe.generating([:]) == nil)
        var feedback = Feedback()
        p.mode = .adaptive
        p.balance()
        p.apps[1].goal = 100
        let both: Set<String> = ["comfyui","omlx"]
        do {
            var guarded = Feedback()
            func share(_ tick:Double, _ stamp:Double, pressure:Bool = false) -> Int {
                guarded.allocate(p,both,rates:["omlx":10],stamps:["omlx":1000+stamp],
                                 now:tick,wall:1000+tick,pressure:pressure)["omlx"]!
            }
            precondition(share(0,0) == 55)
            precondition(share(1,1) == 60)
            precondition(share(2,2,pressure:true) == 50)
            precondition(share(3,3,pressure:true) == 50)
            precondition(share(3.2,3.1) == 50)
            precondition(share(3.4,3.1) == 50)
            precondition(share(3.5,3.45) == 55)
            precondition(share(3.6,3.45,pressure:true) == 50)
            precondition(share(3.7,3.7) == 50)
            precondition(share(3.8,3.8) == 55)
            print("PASS Adaptive clears boosts under pressure and waits for a fresh recovery rate")
        }
        do {
            var window = Feedback()
            var group = p
            group.add(Workload(id:"third",name:"Third",weight:20,source:.client))
            let trio = both.union(["third"])
            func split(_ active:Set<String>,_ stamp:Double,_ tick:Double) -> [String:Int] {
                window.allocate(group,active,rates:["omlx":20],stamps:["omlx":stamp],now:tick,wall:1000+tick)
            }
            precondition(split(["omlx"],1000,0) == ["omlx":100])
            precondition(split(both,1000,0.1) == group.targets(both))
            precondition(split(both,1000,1.2) == group.targets(both))
            precondition(split(both,1001.25,1.3)["omlx"]! == group.targets(both)["omlx"]! + 5)
            precondition(split(trio,1001.25,1.4) == group.targets(trio))
            precondition(split(both,1001.25,1.5) == group.targets(both))
            precondition(split(trio,1001.55,1.6)["omlx"]! == group.targets(trio)["omlx"]! + 5)
            precondition(split(trio,990, -10)["omlx"]! == group.targets(trio)["omlx"]! + 5)
            print("PASS Adaptive discards cached solo and prior-group rates across peer changes")
        }
        do {
            var independent = Feedback()
            var group = p
            group.add(Workload(id:"other",name:"Other",weight:20,source:.client,goal:100))
            let active = both.union(["other"])
            let base = group.targets(active)
            func gain(_ now:Double, _ stamps:[String:Double]) -> [String:Int] {
                let t = independent.allocate(group,active,rates:stamps.mapValues { _ in 30 },stamps:stamps,now:now)
                return ["omlx":t["omlx"]! - base["omlx"]!, "other":t["other"]! - base["other"]!]
            }
            precondition(gain(0,["omlx":100])["omlx"] == 5)
            precondition(gain(0.4,["omlx":100,"other":101]) == ["omlx":5,"other":5])
            precondition(gain(1.1,["omlx":100,"other":102]) == ["omlx":5,"other":5])
            precondition(gain(1.5,["omlx":99,"other":102]) == ["omlx":5,"other":10])
            precondition(gain(1.6,["omlx":101])["omlx"] == 10)
        }
        do {
            var controller = Feedback()
            var group = p
            group.add(Workload(id:"other",name:"Other",weight:20,source:.client,goal:100))
            let active = both.union(["other"])
            let base = group.targets(active)
            func gains(_ now:Double,_ context:String?,_ rate:Double = 30) -> [Int] {
                let result = controller.allocate(group,active,rates:["omlx":rate,"other":30],
                    stamps:["omlx":100+now,"other":100+now],contexts:context.map { ["omlx":$0] } ?? [:],now:now)
                precondition(result.values.reduce(0,+) == 100)
                return ["omlx","other"].map { result[$0]! - base[$0]! }
            }
            precondition(gains(0,"model-a") == [5,5])
            precondition(gains(1,"model-a") == [10,10])
            // After its boost clears, the switched worker can donate to the peer.
            let reset = gains(1.2,"model-b",100)
            precondition(reset[0] <= 0 && reset[1] == 10)
            precondition(gains(1.4,"model-b") == reset)
            precondition(gains(2.5,"model-b") == [5,15])
            let untagged = gains(2.6,nil,100)
            precondition(untagged[0] <= 0 && untagged[1] == 15)
            group.apps[1].goal = nil
            precondition(gains(2.7,nil) == untagged)
            group.apps[1].goal = 80
            precondition(gains(2.8,"model-a") == [5,15])
            print("PASS Adaptive context switches reset one worker without discarding peer feedback")
        }
        func share(_ rate: Double, _ now: Double) -> Int {
            feedback.allocate(p,both,rates:["omlx":rate],now:now)["omlx"]!
        }
        precondition(share(40,0) == 55 && share(40,0.4) == 55 && share(40,1) == 60)
        precondition(share(101,2) == 60 && share(180,3) == 55)
        precondition(feedback.allocate(p,both,rates:[:],now:4)["omlx"] == 50)
        for i in 5...18 { _ = share(5,Double(i)) }
        precondition(share(5,19) == 90)
        precondition(feedback.allocate(p,["comfyui"],rates:[:],now:20) == ["comfyui":100])
        do {
            var limited = p
            limited.apps[1].gpuMax = 52
            var controller = Feedback()
            for tick in 0..<12 {
                let t = controller.allocate(limited,both,rates:["omlx":30],now:Double(tick))
                precondition(t == ["comfyui":48,"omlx":52])
            }
            // A long period at the maximum should unwind in a single step.
            precondition(controller.allocate(limited,both,rates:["omlx":120],now:12)["omlx"] == 50)
            limited.apps[0].goal = 100
            limited.apps[1].gpuMax = 50
            let slow = ["comfyui":40.0,"omlx":40.0]
            precondition(controller.allocate(limited,both,rates:slow,now:13) == limited.targets(both))
            limited.apps[1].gpuMax = nil
            _ = controller.allocate(limited,both,rates:slow,now:14)
            for invalid in [Double.nan, .infinity, 0, -1] {
                var copy = controller
                let t = copy.allocate(limited,both,rates:["comfyui":40,"omlx":invalid],now:14.2)
                precondition(t == ["comfyui":55,"omlx":45])
            }
        }
        for n in 3...12 {
            p.add(Workload(id:"worker-\(n)",name:"Other",weight:1,source:.client,goal:100))
            for tick in 0...100 {
                p.set("comfyui",tick)
                let apps = Set(p.apps.map(\.id))
                let rate = Dictionary(uniqueKeysWithValues:apps.map { ($0, Double(tick+1)) })
                let t = feedback.allocate(p,apps,rates:rate,now:Double(tick))
                precondition(t.values.reduce(0,+)==100 && t.values.min()! > 0)
            }
        }
        let busy = "llamacpp:requests_processing 1\n"
        precondition(Signal.metrics(busy,kind:.llama)?.active == true)
        precondition(Signal.metrics(busy,kind:.strata) == nil)
        precondition(Signal.metrics(busy + "strata:requests_total 4\n",kind:.strata)?.active == true)
        precondition(Signal.metrics(busy + "strata:requests_total 4\n",kind:.llama) == nil)
        let metrics = "vllm:num_requests_running{rank=\"0\"} 1\nvllm:generation_tokens_total{label=\"a b\"} 1234\n"
        let parsed = Signal.metrics(metrics,kind:.vllm)!
        precondition(parsed.active && parsed.counters.count == 1 && parsed.counters.values.first == 1234)
        var meter = GenerationMeter()
        func scrape(_ time: Double, _ rows: [String], running: Int = 1) -> Signal {
            let body = "vllm:num_requests_running \(running)\n" +
                rows.map { "vllm:generation_tokens_total" + $0 }.joined(separator:"\n")
            var sample = Signal.metrics(body,kind:.vllm)!
            meter.update(&sample,at:Date(timeIntervalSince1970:time))
            precondition(sample.active == (running > 0))
            return sample
        }
        let a = #"{model="x\"} y"} "#, b = #"{rank="1"} "#, c = #"{rank="2"} "#
        precondition(scrape(0,[a+"10"]).rate == nil)
        precondition(scrape(1,[a+"30 123456"]).rate == 20)
        precondition(scrape(1.5,[a+"36"]).rateStamp == 1)
        precondition(scrape(2,[a+"40",b+"9000"]).rate == nil)
        precondition(scrape(3,[b+"9010",a+"50"]).rate == 20)
        precondition(scrape(3.25,[a+"70",b+"9020"]).rate == 20)
        precondition(scrape(3.5,[a+"55",b+"9100"]).rate == nil)
        precondition(scrape(4.5,[a+"65",c+"9200"]).rate == nil)
        precondition(scrape(5.5,[a+"10000"]).rate == nil)
        precondition(scrape(6.5,[a+"10020",b+"NaN"]).rate == nil)
        precondition(scrape(7.5,[a+"10040",a+"10040"]).rate == nil)
        precondition(scrape(8.5,[" 100"]).rate == nil)
        precondition(scrape(9.5,[" 130"]).rate == 30)
        precondition(scrape(10,[" 140"],running:0).rate == nil)
        precondition(scrape(11,[" 150"]).rate == nil)
        precondition(scrape(14,[" 250"]).rate == nil)
        print("PASS vLLM series changes, resets and rate freshness")
        precondition(Signal.metrics("invalid",kind:.llama) == nil)
        let entries = try! JSONDecoder().decode([Entry].self,from:Data(contentsOf:URL(fileURLWithPath:"Registry/engines.json")))
        precondition(entries.allSatisfy(\.valid) && Set(entries.map(\.id)).count == entries.count)
        testSetupPlan(entries)
        print("PASS adaptive feedback, 1,010 multi-goal allocations, metrics, registry")
        print("PASS 1,111 allocation edits, active subsets, presets, removals, and detection")
    }
}
