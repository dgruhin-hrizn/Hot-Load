import Foundation

func testLearning() throws {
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
