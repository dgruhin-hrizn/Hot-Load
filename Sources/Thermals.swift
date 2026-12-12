import Foundation

enum CoolingProfile: String, Codable, CaseIterable {
    case monitor = "Monitor", automatic = "Auto", quiet = "Quiet", sustained = "Sustained", custom = "Custom"
}
enum TemperatureSource: String, Codable, CaseIterable {
    case average = "GPU average", hottest = "Hottest GPU"
}
enum Pressure: String, Codable, CaseIterable {
    case nominal = "Nominal", fair = "Fair", serious = "Serious", critical = "Critical", unknown = "Unknown"
    static var system: Pressure {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .unknown
        }
    }
}

struct ThermalPolicy: Codable, Equatable {
    var profile: CoolingProfile = .monitor
    var source: TemperatureSource = .average
    var start = 70
    var end = 85
    var floor = 50
    var recovery = 10
    var includeProtected = false

    var valid: Bool {
        (40...90).contains(start) && ((start+5)...100).contains(end)
            && (10...95).contains(floor) && (3...60).contains(recovery)
    }
    // Workload preferences, not hardware temperature ratings.
    var curve: (start:Int,end:Int,floor:Int)? {
        switch profile {
        case .quiet: return (60,80,40)
        case .sustained: return (75,90,65)
        case .custom: return (start,end,floor)
        case .monitor, .automatic: return nil
        }
    }
    func pressureScale(_ p:Pressure) -> Int {
        guard profile != .monitor else { return 100 }
        switch p {
        case .nominal, .unknown: return 100
        case .fair: return profile == .quiet ? 85 : 100
        case .serious: return 60
        case .critical: return 25
        }
    }
    func temperatureScale(_ degrees:Double?) -> Int {
        guard let curve, let t = degrees, t.isFinite, valid else { return 100 }
        let position = max(0,min(1,(t-Double(curve.start))/Double(curve.end-curve.start)))
        return 100 - Int((position * Double(100-curve.floor)).rounded())
    }
}

struct HardwareSample: Equatable, Codable {
    var average: Double?
    var hottest: Double?
    var channels = 0
    var fans: [Int] = []
    var canBoost = false
    // Keep monitoring useful on systems that expose only the tachometers.
    var fanTargets: [Int]?
    var fanModes: [Int]?
    var fanMinimums: [Int]?
    var fanMaximums: [Int]?
    var commonRPM: ClosedRange<Int>? {
        guard let minima = fanMinimums, let maxima = fanMaximums,
              minima.count == fans.count, maxima.count == fans.count,
              let low = minima.max(), let high = maxima.min(), max(1,low) <= high else { return nil }
        return max(1,low)...high
    }
    func curveTargets(_ percent:Int) -> [Int] {
        guard let lows = fanMinimums, let highs = fanMaximums,
              lows.count == fans.count, highs.count == fans.count, (40...100).contains(percent) else { return [] }
        return zip(lows,highs).map { $0 + ($1-$0)*percent/100 }
    }
    var fanCount: Int?
    init(temperatures: [Double] = [], fans: [Int] = [], fanCount: Int? = nil) {
        // Some inactive Apple Silicon channels return a fixed 40.0 sentinel.
        let valid = temperatures.filter { $0.isFinite && (15...120).contains($0) && $0 != 40 }
        channels = valid.count
        if let hi = valid.max() {
            average = ((valid.reduce(0,+) / Double(valid.count))*10).rounded()/10
            hottest = (hi*10).rounded()/10
        }
        self.fanCount = fanCount
        if let count = fanCount, count == fans.count, fans.allSatisfy({ (0...20000).contains($0) }) {
            self.fans = fans
        }
    }
    func owner(_ index: Int) -> String? {
        guard let fanModes, fanModes.indices.contains(index) else { return nil }
        switch fanModes[index] {
        case 0: return "Automatic"
        case 1: return "Manual"
        default: return nil
        }
    }
    func target(_ index: Int) -> Int? {
        guard let fanTargets, fanTargets.indices.contains(index) else { return nil }
        return fanTargets[index]
    }
    func temperature(_ source:TemperatureSource) -> Double? {
        source == .average ? average : hottest
    }
}

struct CoolingStatus: Codable, Equatable {
    var pressure: Pressure = .unknown
    var hardware = HardwareSample()
    var scale = 100
    var reason = "Monitoring"
    var reduced: [String] = []
}

// Hardware access is read-only and serialized off the scheduling thread.
// Expire missing readings independently of the public macOS pressure signal.
final class ThermalMonitor: @unchecked Sendable {
    private let worker = DispatchQueue(label:"local.gpucoordinator.sensors",qos:.utility)
    private var reader: SensorReader?  // worker only
    private var sample = HardwareSample()
    private var stamp = -Double.infinity
    private var nextRead = -Double.infinity
    private var busy = false

    func read(now:Double) -> HardwareSample {
        if now >= nextRead && !busy {
            busy = true
            nextRead = now + 2
            worker.async {
                if self.reader == nil { self.reader = SensorReader() }
                let data = self.reader?.sample()
                var current = HardwareSample(temperatures:data?.gpu ?? [], fans:data?.fans ?? [],fanCount:data?.count)
                if let rows = self.reader?.states() {
                    if !rows.isEmpty && rows.count == current.fans.count {
                        current.canBoost = rows.allSatisfy { $0.mode == 0 }
                        current.fanMinimums = rows.map(\.low)
                        current.fanMaximums = rows.map(\.high)
                        current.fanModes = rows.map(\.mode)
                        current.fanTargets = rows.map(\.target)
                    }
                }
                let value = current
                let unavailable = value.channels == 0 && value.fans.isEmpty
                if unavailable { self.reader = nil }
                DispatchQueue.main.async {
                    self.busy = false
                    self.sample = value
                    self.stamp = now
                    if unavailable { self.nextRead = now + 30 }
                }
            }
        }
        return now-stamp < 6 ? sample : HardwareSample()
    }
}

struct ThermalController {
    private var lastPolicy: ThermalPolicy?
    private var scale = 100
    private var recoveringSince: Double?
    private var lastStep = -Double.infinity

    mutating func update(_ policy: ThermalPolicy, mode: Mode, pressure: Pressure,
                         hardware: HardwareSample, now: Double) -> CoolingStatus {
        var status = CoolingStatus(pressure:pressure,hardware:hardware)
        if policy != lastPolicy || mode == .off || policy.profile == .monitor {
            scale = 100
            recoveringSince = nil
            lastPolicy = policy
        }
        guard mode != .off, policy.profile != .monitor else {
            status.reason = mode == .off ? "Pacing off" : "Monitoring"
            return status
        }
        let pressureLimit = policy.pressureScale(pressure)
        let tempLimit = policy.temperatureScale(hardware.temperature(policy.source))
        let desired = min(pressureLimit,tempLimit)
        if desired <= scale {
            scale = desired
            recoveringSince = nil
        } else {
            if recoveringSince == nil { recoveringSince = now }
            if now - (recoveringSince ?? now) >= Double(policy.recovery), now-lastStep >= 2 {
                scale = min(desired,scale+5)
                lastStep = now
            }
        }
        status.scale = scale
        if scale < desired { status.reason = "Cooling down" }
        else if scale == 100 { status.reason = "No reduction" }
        else if pressureLimit <= tempLimit { status.reason = "Thermal pressure" }
        else { status.reason = policy.source.rawValue }
        return status
    }

    static func apply(_ policy: ThermalPolicy, status: inout CoolingStatus,
                      apps: [Workload], snapshot: inout Snapshot) {
        guard snapshot.mode != .off, status.scale < 100 else { return }
        for app in apps where snapshot.clients.contains(app.id) {
            guard policy.includeProtected || app.protect != true,
                  let share = snapshot.targets[app.id] else { continue }
            let limited = max(1,share*status.scale/100)
            guard limited < share else { continue }
            snapshot.targets[app.id] = limited
            snapshot.status[app.id] = "Thermal pacing · \(limited)% target"
            status.reduced.append(app.id)
        }
    }
}

enum MenuActivity: String, CaseIterable {
    case idle = "Idle"
    case off = "Sharing off"
    case observing = "Watching only"
    case unrestricted = "Full speed"
    case competing = "Competing for time"
    case limited = "Limit requested"
    case pacing = "Pause measured"

    init(_ snap:Snapshot) {
        if snap.mode == .off { self = .off; return }
        let gpu = snap.targets.filter { snap.clients.contains($0.key) }
        let cpu = snap.cpuTargets
        if gpu.isEmpty && cpu.isEmpty {
            self = snap.targets.isEmpty ? .idle : .observing
            return
        }
        func measured(_ targets:[String:Int], _ pauses:[String:Double]?) -> Bool {
            targets.contains { $0.value < 100 && (pauses?[$0.key] ?? 0) > 0 }
        }
        if measured(gpu,snap.gpuPauseMS) || measured(cpu,snap.cpuPauseMS) {
            self = .pacing
        } else if gpu.values.contains(where:{$0 < 100}) || cpu.values.contains(where:{$0 < 100}) {
            self = .limited
        } else if cpu.count > 1 || (!gpu.isEmpty && snap.targets.count > 1) {
            self = .competing
        } else {
            self = .unrestricted
        }
    }

    var symbol:String {
        switch self {
        case .idle: return "circle"
        case .off: return "power"
        case .observing: return "eye"
        case .unrestricted: return "forward.fill"
        case .competing: return "arrow.left.arrow.right"
        case .limited: return "hourglass"
        case .pacing: return "pause.circle.fill"
        }
    }
}

struct MenuReadout: Codable, Equatable {
    enum Metric:String, Codable, CaseIterable {
        case cpu = "CPU load", gpu = "GPU load", temperature = "GPU temperature"
        case fans = "Fan RPM", activity = "Scheduling"
    }
    enum FanMode:String, Codable, CaseIterable {
        case both = "Both", fastest = "Fastest", first = "Fan 1", second = "Fan 2"
    }
    enum Profile:String, CaseIterable {
        case minimal = "Minimal", balanced = "Balanced", detailed = "Detailed"
    }
    var order = Metric.allCases
    var hidden = Set<Metric>()
    var fanMode = FanMode.both
    var visible:[Metric] { order.filter { !hidden.contains($0) } }
    var showsFans:Bool { !hidden.contains(.fans) }

    init(_ profile:Profile = .detailed) {
        switch profile {
        case .minimal: hidden = [.cpu,.temperature,.fans]
        case .balanced: fanMode = .fastest
        case .detailed: break
        }
    }

    static func restore(_ defaults:UserDefaults = .standard) -> Self {
        if let data = defaults.data(forKey:"menuLayout"),
           let saved = try? JSONDecoder().decode(Self.self,from:data),
           saved.order.count == Metric.allCases.count, Set(saved.order) == Set(Metric.allCases),
           !saved.visible.isEmpty { return saved }
        var layout = Self()
        switch defaults.string(forKey:"menuReadout") {
        case "GPU and fan speeds": layout.hidden = [.cpu,.temperature]
        case "GPU, temperature and fans": layout.hidden = [.cpu]
        case "GPU and fastest fan": layout.hidden = [.cpu,.temperature]; layout.fanMode = .fastest
        case "Fan speeds only": layout.hidden = [.cpu,.gpu,.temperature,.activity]
        case "GPU only": layout = Self(.minimal)
        case "CPU and GPU load": layout.hidden = [.fans,.temperature]
        case "CPU, GPU and fan speeds": layout.hidden = [.temperature]
        case "CPU, GPU, temperature and fans": break
        default: layout = Self(.balanced)
        }
        return layout
    }

    mutating func toggle(_ metric:Metric) {
        if hidden.contains(metric) { hidden.remove(metric) }
        else if visible.count > 1 { hidden.insert(metric) }
    }

    mutating func move(_ metric:Metric, by offset:Int) {
        guard let source = order.firstIndex(of:metric) else { return }
        let destination = min(order.count-1,max(0,source+offset))
        order.remove(at:source)
        order.insert(metric,at:destination)
    }

    func speeds(_ fans:[Int]) -> [Int] {
        switch fanMode {
        case .fastest: return fans.max().map { [$0] } ?? []
        case .first: return Array(fans.prefix(1))
        case .second: return Array(fans.dropFirst().prefix(1))
        case .both: return Array(fans.prefix(2))
        }
    }

    static func details(_ snapshot: Snapshot, cpuLoad: Int? = nil) -> String {
        var lines = ["Hot Load · " + MenuActivity(snapshot).rawValue]
        for (label,targets) in [("CPU",snapshot.cpuTargets),("GPU",snapshot.targets)] {
            if targets.count > 1 { lines.append("\(label) · \(targets.count) competing workloads") }
            for id in targets.keys.sorted() where label == "CPU" || snapshot.clients.contains(id) {
                if let value = targets[id], value < 100 { lines.append("\(id) · \(label) target \(value)%") }
            }
        }
        if let cpuLoad { lines.append("CPU load \(cpuLoad)%") }
        if let load = snapshot.load { lines.append("GPU load \(load)%") }
        if let status = snapshot.cooling {
            let h = status.hardware
            if let t = h.average { lines.append(String(format:"GPU average %.1f°C",t)) }
            if let t = h.hottest { lines.append(String(format:"Hottest GPU %.1f°C",t)) }
            lines.append("Thermal pressure · \(status.pressure.rawValue)")
            for i in h.fans.indices {
                var row = "Fan \(i+1) · \(h.fans[i]) RPM"
                if let owner = h.owner(i) { row += " · \(owner)" }
                if let target = h.target(i) { row += " · Target \(target)" }
                lines.append(row)
            }
            if h.fans.isEmpty { lines.append(h.fanCount == 0 ? "No fans reported" : "Fan speed unavailable") }
        }
        lines.append("Click for priorities and Thermals. Use the gear to customize the menu bar.")
        return lines.joined(separator:"\n")
    }
}
