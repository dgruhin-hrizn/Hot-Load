import Foundation

func testLearning() throws {
    func sample(_ value:Double,_ reference:Double?,id:String = "chat",metric:String = "tok/s",shared:Bool = true) -> SessionPoint {
        SessionPoint(time:Date(),app:id,value:value,metric:metric,competing:shared,soloReference:reference)
    }
    var points = [sample(100,100,shared:false),sample(100,100,id:"other"),sample(10,100,metric:"s/step"),
                  sample(.nan,100),sample(0,100)]
    precondition(OverlapSpeed(points,app:"chat") == nil)
    points += [sample(50,nil),sample(60,0),sample(10,.infinity)]
    let unknown = OverlapSpeed(points,app:"chat")!
    precondition(unknown.total == 3 && unknown.matched == 0 && unknown.median == nil)
    // A slow model at full speed and a fast model at half speed should
    // contribute equally, regardless of their different raw token counts.
    points += [sample(10,10),sample(100,200)]
    let mixed = OverlapSpeed(points,app:"chat")!
    precondition(mixed.total == 5 && mixed.matched == 2 && mixed.median == 0.75)
    points.append(sample(250,100))
    precondition(OverlapSpeed(points,app:"chat")?.median == 1)
    precondition(OverlapSpeed([sample(120,100)],app:"chat")?.median == 1.2)
    print("PASS per-reading solo normalization, mixed models, missing coverage and median speed")
    var cache = SoloReference()
    for i in 0..<64 {
        _ = cache.observe(key:"model-\(i)",stamp:Double(i),rate:100,now:Double(i),solo:true)
    }
    // Refresh the first context, then rotate past the cache limit while sharing.
    for i in 64...70 {
        _ = cache.observe(key:"model-0",stamp:Double(i),rate:100,now:Double(i),solo:true)
    }
    for i in 71...150 {
        _ = cache.observe(key:"new-\(i)",stamp:Double(i),rate:35,now:Double(i),solo:false)
        precondition(cache.observe(key:"model-0",stamp:Double(i),rate:35,now:Double(i),solo:false) == 100)
        precondition(cache.count("model-1") == 0)
        if i == 71 { precondition(cache.count("model-2") == 1) }
    }
    precondition(cache.observe(key:"model-0",stamp:1000,rate:35,now:1000,solo:false) == nil)

    var monitor = LearningMonitor()
    var policy = Policy()
    policy.mode = .adaptive
    policy.relativeGoal = 80
    let id = "omlx"
    var snap = Snapshot()
    @discardableResult
    func tick(_ wall:Double, stamp:Double? = nil, speed:Double = 100, shared:Bool = false,
              context:String? = "private-context", pressure:Bool = false) -> LearningState? {
        var effective = policy
        snap = Snapshot(clients:[id],rates:[id:speed])
        monitor.apply(&effective,snapshot:&snap,active:shared ? [id,"comfyui"] : [id],
                      tagged:context.map { [id:($0,stamp ?? wall)] } ?? [:],
                      now:wall,wall:wall,pressure:pressure)
        if snap.references?[id] != nil { precondition(effective.apps.first { $0.id == id }?.goal == 80) }
        return snap.learning?[id]
    }
    precondition(tick(1,shared:true) == .needsSolo)
    precondition(tick(2,stamp:1) == .learning(0))
    for i in 1...7 {
        let t = Double(i+2)
        precondition(tick(t) == .learning(i))
        precondition(tick(t+0.2,stamp:t) == .learning(i))
    }
    precondition(tick(10) == .ready(80))
    precondition(tick(11,speed:45,shared:true) == .ready(80))
    precondition(tick(12,speed:45,shared:true) == .ready(80))
    precondition(tick(13,stamp:12,speed:45,shared:true) == .ready(80))
    precondition(tick(14,speed:45,shared:true) == .ready(80))
    precondition(tick(15,speed:45,shared:true) == .below(80))
    let data = try JSONEncoder().encode(snap)
    precondition(!String(decoding:data,as:UTF8.self).contains("private-context"))
    let decoded = try JSONDecoder().decode(Snapshot.self,from:data)
    precondition(decoded == snap)
    precondition(tick(16,speed:81,shared:true) == .ready(80))
    precondition(tick(17,shared:true,context:"other-model") == .needsSolo)
    precondition(tick(18,context:nil) == .untagged)
    precondition(tick(19,pressure:true) == .pressure)
    precondition(tick(20,speed:0) == .waiting)
    policy.apps[1].goal = 50
    precondition(tick(21) == nil && snap.references == nil)
    policy.apps[1].goal = nil
    policy.relativeGoal = nil
    precondition(tick(22) == nil)
    policy.relativeGoal = 80
    policy.apps[1].gpuMax = 60
    precondition(tick(23) == .capped)
    policy.apps[1].gpuMax = nil
    precondition(tick(24,stamp:23) == .learning(0))
    for i in 1...8 { tick(24+Double(i),speed:i%2 == 0 ? 30 : 140) }
    precondition(snap.learning?[id] == .unstable)
    precondition(tick(1000) == .learning(1))
    print("PASS solo learning, stale boundaries, distinct rates, overlap, recovery, privacy and expiry")
}
