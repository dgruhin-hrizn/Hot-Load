import Foundation

// Only current, active workload samples may influence the scheduler.
struct Feedback {
    private var previous: Policy?
    private var participants = Set<String>()
    private var lastWall:Double?
    private var ignoreThrough:Double?
    private var recovering = false
    private var extras: [String:Int] = [:]
    private var last = [String:(stamp:Double, tick:Double, context:String?, goal:Int)]()

    mutating func allocate(_ p: Policy, _ active: Set<String>, rates: [String:Double],
                           stamps: [String:Double] = [:], contexts:[String:String] = [:],
                           now: Double, wall:Double? = nil, pressure:Bool = false) -> [String:Int] {
        let base = p.targets(active)
        // Producer timestamps use wall time. Keep the cooldown on uptime.
        // A cached solo reading or one from different peers must not move
        // the new split. Accept new reports arriving between scheduler ticks.
        let timestamp = wall ?? now
        let clockReset = lastWall.map { timestamp < $0 } ?? false
        if clockReset { ignoreThrough = nil }
        else if active != participants { ignoreThrough = lastWall }
        // Pressure can distort rates for manual and learned goals alike.
        // The first normal tick may still carry a measurement taken under
        // pressure, even if it arrived after the last constrained tick.
        if recovering { ignoreThrough = timestamp }
        recovering = pressure
        lastWall = timestamp
        // Learned goals can appear or disappear for one model while other
        // workers continue. Reset their feedback only for shared policy changes.
        var sharedPolicy = p
        for i in sharedPolicy.apps.indices where sharedPolicy.apps[i].goal != nil {
            sharedPolicy.apps[i].goal = nil
        }
        if clockReset || sharedPolicy != previous || active != participants {
            extras.removeAll()
            previous = sharedPolicy
            participants = active
            last.removeAll()
        }
        if pressure {
            extras.removeAll()
            last.removeAll()
            return base
        }
        guard p.mode == .adaptive, base.count > 1 else { return base }
        let eligible = p.apps.filter { app in
            guard let rate = rates[app.id] else { return false }
            if let boundary = ignoreThrough, (stamps[app.id] ?? timestamp) <= boundary { return false }
            return app.goal != nil && base[app.id] != nil && rate.isFinite && rate > 0
        }
        let valid = Set(eligible.map(\.id))
        extras = extras.filter { valid.contains($0.key) }
        if eligible.isEmpty { extras.removeAll(); return base }
        // Cached rates stay visible for two seconds. Consume each measurement
        // once and keep independent cooldowns for asynchronous producers.
        for app in eligible {
            let stamp = stamps[app.id] ?? now
            let context = contexts[app.id]
            let goal = app.goal!
            if let prior = last[app.id] {
                // A new model or phase must not inherit a boost accumulated
                // for the old one, even when their numeric goals match.
                if context != prior.context || goal != prior.goal {
                    extras[app.id] = nil
                    guard stamp > prior.stamp else { continue }
                } else if stamp <= prior.stamp || now - prior.tick < 1 {
                    continue
                }
            }
            last[app.id] = (stamp,now,context,goal)
            let ratio = rates[app.id]! / Double(goal)
            let step = ratio < 0.92 ? 5 : ratio > 1.08 ? -5 : 0
            // Limit demand before taking points from peers. Redistributing
            // an impossible boost later can inflate an unrelated goal.
            let headroom = app.ceiling(false) - base[app.id]!
            extras[app.id] = max(0, min(40, headroom, extras[app.id, default:0] + step))
        }
        // Transfer up to 40 points per goal, keeping a floor for each donor.
        var result = base
        let ids = p.apps.map(\.id).filter { base[$0] != nil }
        // A worker below goal at its ceiling cannot gain, but should not donate.
        let constrained = Set(eligible.filter {
            base[$0.id] == $0.ceiling(false) && rates[$0.id]! < Double($0.goal!) * 0.92
        }.map(\.id))
        let donors = ids.filter { extras[$0, default:0] == 0 && !constrained.contains($0) }
        let receivers = ids.filter { extras[$0, default:0] > 0 }
        let available = donors.map { max(0, base[$0]! - 5) }
        let desired = receivers.map { extras[$0]! }
        let amount = min(available.reduce(0,+), desired.reduce(0,+))
        guard amount > 0 else { return base }
        // Allocate one point at a time so ties and tiny donor shares are safe.
        for _ in 0..<amount {
            let donor = donors.max { a,b in
                Double(result[a]! - 5) / Double(base[a]!) < Double(result[b]! - 5) / Double(base[b]!)
            }!
            let receiver = receivers.max { a,b in
                Double(base[a]! + extras[a]! - result[a]!) / Double(extras[a]!) <
                Double(base[b]! + extras[b]! - result[b]!) / Double(extras[b]!)
            }!
            result[donor]! -= 1
            result[receiver]! += 1
        }
        return result
    }
}

// Only samples explicitly tagged by a producer as the same model, engine and phase
// can establish a reference. Forget baselines on restart and after fifteen minutes.
struct SoloReference {
    private var samples = [String:[(Double,Double)]]()
    private var lastStamp = [String:Double]()
    mutating func observe(key:String,stamp:Double,rate:Double,now:Double,solo:Bool) -> Double? {
        // Rotating models must not reset every other workload's learned goal.
        if lastStamp[key] == nil, lastStamp.count >= 64,
           let oldest = lastStamp.min(by: { $0.value < $1.value })?.key {
            samples.removeValue(forKey:oldest)
            lastStamp.removeValue(forKey:oldest)
        }
        var window = (samples[key] ?? []).filter { now-$0.0 < 900 }
        if solo && stamp > (lastStamp[key] ?? -.infinity) {
            window.append((now,rate))
        }
        // A concurrent reading must never become a solo sample on a later tick.
        lastStamp[key] = max(stamp,lastStamp[key] ?? -.infinity)
        window = Array(window.suffix(30))
        samples[key] = window
        guard window.count >= 8 else { return nil }
        let sorted = window.map(\.1).sorted()
        let median = sorted[sorted.count/2]
        guard sorted[sorted.count*3/4] - sorted[sorted.count/4] <= median * 0.2 else { return nil }
        return median
    }
    func count(_ key:String) -> Int { samples[key]?.count ?? 0 }
}

// Keep comparison keys in memory. Only the progress and verdict enter the snapshot.
struct LearningMonitor {
    private var references = SoloReference()
    private struct Run {
        let key: String
        let goal: Int
        let participants: Set<String>
        var lastStamp: Double
        var below = 0
    }
    private var runs = [String:Run]()
    private var soloSince = [String:Double]()

    mutating func apply(_ policy:inout Policy, snapshot:inout Snapshot, active:Set<String>,
                        tagged:[String:(String,Double)], now:Double, wall:Double, pressure:Bool) {
        guard let percent = policy.relativeGoal, policy.mode == .adaptive else {
            self = LearningMonitor()
            return
        }
        var progress = [String:LearningState]()
        var nextRuns = [String:Run]()
        var nextSolo = [String:Double]()
        for i in policy.apps.indices {
            let app = policy.apps[i]
            let id = app.id
            guard app.goal == nil, snapshot.clients.contains(id) else { continue }
            guard !pressure else { progress[id] = .pressure; continue }
            let solo = active.count == 1 && app.ceiling(false) == 100
            if solo { nextSolo[id] = soloSince[id] ?? wall }
            guard let rate = snapshot.rates[id], rate.isFinite, rate > 0 else {
                progress[id] = .waiting
                continue
            }
            guard let (context,stamp) = tagged[id] else { progress[id] = .untagged; continue }
            let key = id + ":" + context
            let validSolo = solo && stamp >= (nextSolo[id] ?? wall)
            guard let baseline = references.observe(key:key,stamp:stamp,rate:rate,now:now,solo:validSolo) else {
                let n = references.count(key)
                if app.ceiling(false) < 100 { progress[id] = .capped }
                else if active.count > 1 { progress[id] = .needsSolo }
                else { progress[id] = n >= 8 ? .unstable : .learning(n) }
                continue
            }
            if snapshot.references == nil { snapshot.references = [:] }
            snapshot.references?[id] = baseline
            let goal = max(1,Int((baseline*Double(percent)/100).rounded()))
            policy.apps[i].goal = goal
            progress[id] = .ready(goal)
            guard active.count > 1 else { continue }
            var run = Run(key:key,goal:goal,participants:active,lastStamp:wall)
            if let prior = runs[id], prior.key == key, prior.goal == goal, prior.participants == active {
                run = prior
            }
            if stamp > run.lastStamp {
                run.lastStamp = stamp
                run.below = rate < Double(goal)*0.92 ? min(3,run.below+1) : 0
            }
            if run.below >= 3 { progress[id] = .below(goal) }
            nextRuns[id] = run
        }
        runs = nextRuns
        soloSince = nextSolo
        if !progress.isEmpty { snapshot.learning = progress }
    }
}
