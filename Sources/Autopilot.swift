import Foundation

enum WorkKind:String,Codable,CaseIterable {
    case automatic = "Detect automatically", interactive = "Interactive", batch = "Background"
}

struct FlightPlan {
    var shares:[String:Int]
    var favored:Set<String> = []
    var burst = false
    var reasons:[String:String]? {
        guard !favored.isEmpty else { return nil }
        return Dictionary(uniqueKeysWithValues:shares.keys.map { id in
            (id,favored.contains(id) ? (burst ? "Autopilot burst" : "Autopilot interactive") : "Autopilot background")
        })
    }
}

struct Autopilot {
    private var previous = Set<String>()
    private var burstUntil = -Double.infinity
    private var nextBurst = -Double.infinity
    mutating func plan(_ policy:Policy, active:Set<String>, cpu:Bool, requests:Set<String>, front:String?,
                       now:Double) -> FlightPlan {
        let normal = FlightPlan(shares:policy.targets(active,cpu:cpu))
        let running = policy.apps.filter { active.contains($0.id) }
        guard policy.autopilot == true, policy.mode == .auto else { previous = []; burstUntil = -Double.infinity; nextBurst = -Double.infinity; return normal }
        let favorites = running.filter { app in
            switch app.kind ?? .automatic {
            case .interactive: return true
            case .batch: return false
            case .automatic:
                if let front, app.bundleID == front { return true }
                return !cpu && (requests.contains(app.id) || ["omlx","mlx-lm","llama","strata","ollama","lm-studio","jan","vllm"].contains(app.id))
            }
        }
        let favored = Set(favorites.map(\.id))
        let others = running.filter { !favored.contains($0.id) }
        guard !favorites.isEmpty, !others.isEmpty else {
            previous = []
            burstUntil = -Double.infinity
            return normal
        }
        defer { previous = favored }
        if !favored.subtracting(previous).isEmpty && now >= nextBurst {
            burstUntil = now + 2
            nextBurst = now + 12
        }
        let burst = now < burstUntil
        let floor = min(5, 20 / others.count)
        let total = min(100 - floor*others.count,max(burst ? 85 : 70,favorites.reduce(0) { $0 + (normal.shares[$1.id] ?? 0) }))
        var shares = [String:Int]()
        for (group,points,minimum) in [(favorites,total,1),(others,100-total,floor)] {
            let values = Policy.divide(group.map { $0.share(cpu) },points-(minimum-1)*group.count)
            for (app,value) in zip(group,values) { shares[app.id] = value+minimum-1 }
        }
        return FlightPlan(shares:policy.capped(shares,cpu:cpu),favored:favored,burst:burst)
    }
}

// Keep wire protocol v1 intact while exposing Autopilot as a distinct choice.
enum SharingStyle:String, CaseIterable {
    case automatic = "Priorities", pilot = "Autopilot", adaptive = "Adaptive", off = "Off"
    var summary:String {
        switch self {
        case .automatic: return "Share by saved priority during competition. Solo jobs run freely within your caps and safety limits."
        case .pilot: return "Favor interactive jobs automatically. A burst gives new requests extra time before background work recovers."
        case .adaptive: return "Adjust GPU reservations to token goals. CPU work follows saved priorities."
        case .off: return "Pause scheduling, limits and rules. Fan controls stay active."
        }
    }
}
extension Policy {
    var style:SharingStyle {
        get {
            switch mode {
            case .auto: return autopilot == true ? .pilot : .automatic
            case .adaptive: return .adaptive
            case .off: return .off
            }
        }
        set {
            autopilot = newValue == .pilot ? true : nil
            switch newValue {
            case .automatic,.pilot: mode = .auto
            case .adaptive: mode = .adaptive
            case .off: mode = .off
            }
        }
    }
}
