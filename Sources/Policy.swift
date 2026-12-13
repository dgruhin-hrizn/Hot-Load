import Foundation

enum Mode: String, CaseIterable, Codable {
    case auto = "Auto", adaptive = "Adaptive", off = "Off"
    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        let raw = try box.decode(String.self)
        if raw == "Fixed" { self = .auto }
        else if let mode = Mode(rawValue:raw) { self = mode }
        else { throw DecodingError.dataCorruptedError(in:box,debugDescription:"Unknown mode") }
    }
}
enum Source: String, Codable {
    case generation, client, frontmost, running
}
struct Workload: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var weight: Int
    var source: Source
    var bundleID: String? = nil
    var includeOnLaunch: Bool? = nil
    var adapter: String? = nil
    var port: Int? = nil
    var goal: Int? = nil
    var protect: Bool? = nil
    var cpuWeight: Int?
    var cpuMax: Int?
    var gpuMax: Int?
    var kind: WorkKind?
    static func validBundleID(_ id: String) -> Bool {
        id.range(of: "^[A-Za-z0-9][A-Za-z0-9.-]{0,199}\\z", options: .regularExpression) != nil
    }
    var includedBundle: String? { includeOnLaunch == true ? bundleID : nil }
    var cpuShare: Int { cpuWeight ?? weight }
    func share(_ cpu: Bool) -> Int { cpu ? cpuShare : weight }
    func ceiling(_ cpu: Bool) -> Int { (cpu ? cpuMax : gpuMax) ?? 100 }
}
struct Policy: Codable, Equatable {
    var mode: Mode = .auto
    var apps: [Workload] = [
        .init(id: "comfyui", name: "ComfyUI", weight: 50, source: .client, adapter:"client"),
        .init(id: "omlx", name: "oMLX", weight: 50, source: .client, adapter:"client")
    ]
    var autopilot: Bool?
    var relativeGoal: Int?
    var memoryGuard: Bool?
    var thermal: ThermalPolicy? = nil
    var boost: BoostSettings? = nil
    var valid: Bool {
        (10...100).contains(relativeGoal ?? 80) && (thermal?.valid ?? true) && (boost?.valid ?? true) &&
        (1...12).contains(apps.count) && Set(apps.map(\.id)).count == apps.count &&
        Set(apps.compactMap(\.includedBundle)).count == apps.compactMap(\.includedBundle).count &&
        apps.allSatisfy { (1...100).contains($0.weight) && (1...100).contains($0.cpuShare) &&
            (1...100).contains($0.ceiling(true)) && (1...100).contains($0.ceiling(false)) && !$0.name.isEmpty && $0.name.count <= 80 &&
            (1...100000).contains($0.goal ?? 1) && (1...65535).contains($0.port ?? 1) &&
            ($0.includeOnLaunch != true || ($0.bundleID.map(Workload.validBundleID) ?? false)) &&
            ($0.source != .generation || $0.id == "omlx") &&
            ($0.adapter == nil || EngineKind(rawValue:$0.adapter!) != nil) &&
            $0.id.range(of: "^[a-z][a-z0-9-]{0,47}\\z", options: .regularExpression) != nil } &&
        apps.map(\.weight).reduce(0, +) == 100 && apps.map(\.cpuShare).reduce(0,+) == 100
    }
    // Largest remainders keep integer allocations exact. A configured app always has at least 1%.
    static func divide(_ weights: [Int], _ total: Int = 100) -> [Int] {
        guard !weights.isEmpty else { return [] }
        precondition(total >= weights.count)
        let sum = weights.reduce(0,+)
        var result = weights.map { max(1, $0 * total / sum) }
        let ideal = weights.map { Double($0 * total) / Double(sum) }
        var delta = total - result.reduce(0,+)
        while delta != 0 {
            let step = delta > 0 ? 1 : -1
            let idx = result.indices.filter { result[$0] + step > 0 }.max { a,b in
                (ideal[a] - Double(result[a])) * Double(step) < (ideal[b] - Double(result[b])) * Double(step)
            }!
            result[idx] += step
            delta -= step
        }
        return result
    }
    private mutating func assign(_ weights:[Int], cpu:Bool) {
        for i in apps.indices {
            // Materialize the inherited share before a GPU edit on an old policy.
            apps[i].cpuWeight = cpu ? weights[i] : apps[i].cpuShare
            if !cpu { apps[i].weight = weights[i] }
        }
    }
    mutating func set(_ id:String, _ requested:Int, cpu:Bool = false, baseline:[Workload]? = nil) {
        guard let i = apps.firstIndex(where: { $0.id == id }) else { return }
        let others = apps.indices.filter { $0 != i }
        let weight = others.isEmpty ? 100 : max(1, min(100 - others.count, requested))
        var weights = (baseline ?? apps).map { $0.share(cpu) }
        let pool = Self.divide(others.map { weights[$0] }, 100 - weight)
        for (idx,value) in zip(others,pool) { weights[idx] = value }
        weights[i] = weight
        assign(weights,cpu:cpu)
    }
    mutating func add(_ item: Workload) {
        guard apps.count < 12, !apps.contains(where: { $0.id == item.id }) else { return }
        apps.append(item)
        for cpu in [true,false] { set(item.id,100/apps.count,cpu:cpu) }
    }
    mutating func remove(_ id: String) {
        guard apps.count > 1 else { return }
        apps.removeAll { $0.id == id }
        for cpu in [true,false] { assign(Self.divide(apps.map { $0.share(cpu) }),cpu:cpu) }
    }
    mutating func balance(cpu:Bool = false) {
        assign(Self.divide(apps.map { _ in 1 }),cpu:cpu)
    }
    func targets(_ active:Set<String>, cpu:Bool = false) -> [String:Int] {
        let selected = apps.filter { active.contains($0.id) }
        let values = mode == .off ? selected.map { _ in 100 } : Self.divide(selected.map { $0.share(cpu) })
        return capped(Dictionary(uniqueKeysWithValues:zip(selected.map(\.id),values)),cpu:cpu)
    }
    // Water filling. Only redistribute a capped worker's surplus to eligible peers.
    func capped(_ base:[String:Int], cpu:Bool = false) -> [String:Int] {
        guard mode != .off else { return base }
        var remaining = apps.filter { base[$0.id] != nil }
        var points = base.values.reduce(0,+)
        var result = base
        while !remaining.isEmpty {
            let proposed = Self.divide(remaining.map { base[$0.id]! },points)
            let over = zip(remaining,proposed).filter { $1 > $0.ceiling(cpu) }
            if over.isEmpty {
                for (app,value) in zip(remaining,proposed) { result[app.id] = value }
                break
            }
            for (app,_) in over {
                result[app.id] = app.ceiling(cpu)
                points -= app.ceiling(cpu)
                remaining.removeAll { $0.id == app.id }
            }
        }
        return result
    }
}

enum LearningState: Codable, Equatable {
    case waiting, untagged, capped, needsSolo, pressure, unstable
    case learning(Int), ready(Int), below(Int)

    var message: String {
        switch self {
        case .waiting: return "Waiting for a fresh token rate."
        case .untagged: return "The adapter needs to identify comparable model and phase samples."
        case .capped: return "A GPU maximum prevents full-speed learning."
        case .needsSolo: return "Run this worker alone to collect a reference."
        case .pressure: return "Learning paused while thermal or memory limits apply."
        case .unstable: return "Solo rates vary too much. Collecting more samples."
        case .learning(let count): return "Learning solo speed · \(count) of 8 samples"
        case .ready(let goal): return "Learned goal · \(goal) tok/s"
        case .below(let goal): return "Below the \(goal) tok/s goal during shared work"
        }
    }
}

struct Snapshot: Codable, Equatable {
    var version = 1
    var timestamp: Double = 0
    var mode: Mode = .auto
    var targets: [String:Int] = [:]
    var cpuTargets: [String:Int] = [:]
    var includedApps: [String:String]? = nil
    var clients: [String] = []
    var status: [String:String] = [:]
    var load: Int? = nil
    var cooling: CoolingStatus? = nil
    var allocations: [String:Int] = [:]
    var rates: [String:Double] = [:]
    var detected: [String] = []
    var gpuPauseMS: [String:Double]?
    var cpuPauseMS: [String:Double]?
    var stepTimestamps: [String:Double]?
    var stepSeconds: [String:Double]?
    var references: [String:Double]?
    var learning: [String:LearningState]?
    var pilotGPU: [String:String]?
    var pilotCPU: [String:String]?
    var memoryLimited: [String]?
    var levels: [String:String] = [:]
}

struct Store {
    let root: URL
    static var standard: Store {
        Store(root: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GPU Coordinator"))
    }
    func file(_ name: String) -> URL { root.appendingPathComponent(name) }
    func prepare() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_uid == getuid() else { throw CocoaError(.fileReadNoPermission) }
        // Never chmod a directory supplied to a test or benchmark on the command line.
        if root == Self.standard.root && info.st_mode & 0o077 != 0 {
            guard fchmod(fd,0o700) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        }
    }
    func read<T: Decodable>(_ name: String, _ type: T.Type) -> T? {
        guard let bytes = try? Data(contentsOf:file(name)) else { return nil }
        return try? JSONDecoder().decode(type, from:bytes)
    }
    func write<T: Encodable>(_ value:T, _ name:String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(value).write(to:file(name),options:.atomic)
    }
    func policy() throws -> Policy {
        if !FileManager.default.fileExists(atPath:file("policy.json").path) {
            let p = Policy()
            try write(p,"policy.json")
            return p
        }
        guard let p = read("policy.json",Policy.self), p.valid else {
            throw NSError(domain:"GPUCoordinator", code:1, userInfo:[NSLocalizedDescriptionKey:"Invalid policy.json. Restore a valid policy that totals 100%."])
        }
        return p
    }
}
