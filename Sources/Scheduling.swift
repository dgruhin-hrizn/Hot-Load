import Foundation

// Only current, active workload samples may influence the scheduler.
struct Feedback {
    private var previous: Policy?
    private var participants = Set<String>()
    private var extras: [String:Int] = [:]
    private var last = -Double.infinity

    mutating func allocate(_ p: Policy, _ active: Set<String>, rates: [String:Double],
                           now: Double) -> [String:Int] {
        let base = p.targets(active)
        if p != previous || active != participants {
            extras.removeAll()
            previous = p
            participants = active
            last = -Double.infinity
        }
        guard p.mode == .adaptive, base.count > 1 else { return base }
        let eligible = p.apps.filter { app in
            guard let rate = rates[app.id] else { return false }
            return app.goal != nil && base[app.id] != nil && rate.isFinite && rate > 0
        }
        extras = extras.filter { base[$0.key] != nil && rates[$0.key] != nil }
        if eligible.isEmpty { extras.removeAll(); return base }
        if now - last >= 1 {
            last = now
            for app in eligible {
                let ratio = rates[app.id]! / Double(app.goal!)
                let step = ratio < 0.92 ? 5 : ratio > 1.08 ? -5 : 0
                extras[app.id] = max(0, min(40, extras[app.id, default:0] + step))
            }
        }
        // Transfer up to 40 points per goal, keeping a floor for each donor.
        var result = base
        let ids = p.apps.map(\.id).filter { base[$0] != nil }
        let donors = ids.filter { extras[$0, default:0] == 0 }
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
        if samples.count > 64 { samples.removeAll(); lastStamp.removeAll() }
        var window = (samples[key] ?? []).filter { now-$0.0 < 900 }
        if solo && lastStamp[key] != stamp {
            window.append((now,rate))
            lastStamp[key] = stamp
        }
        window = Array(window.suffix(30))
        samples[key] = window
        guard window.count >= 8 else { return nil }
        let sorted = window.map(\.1).sorted()
        let median = sorted[sorted.count/2]
        guard sorted[sorted.count*3/4] - sorted[sorted.count/4] <= median * 0.2 else { return nil }
        return median
    }
}
