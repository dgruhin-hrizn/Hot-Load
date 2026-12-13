import Foundation
import Darwin

/// A synchronous, single-worker lease. Use on a submission worker, never the UI thread.
public final class GPUClient {
    private struct State: Decodable {
        var timestamp: Double
        var version: Int
        var includedApps: [String:String]?
        var cpuTargets: [String:Int]?
        var targets: [String:Int]
    }
    private let root: URL
    private let cpu: Bool
    private let isApplication: Bool
    private let id: String
    private var fd: Int32 = -1
    private var refresh = 0.0
    private var nextPause = 0.0
    private var workloadID: String?
    private var cached = 100
    private let clock = ProcessInfo.processInfo

    private static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/GPU Coordinator")
    }

    public convenience init?(_ id: String, cpu: Bool = false, root: URL? = nil) {
        guard id.range(of:"^[a-z][a-z0-9-]{0,47}\\z",options:.regularExpression) != nil else { return nil }
        self.init(id:id,cpu:cpu,root:root ?? Self.defaultRoot,isApplication:false)
    }

    /// Use in an app launched through Launch Services. The user's Include Apps list selects the policy.
    public convenience init?(application bundle: Bundle = .main, cpu: Bool = false, root: URL? = nil) {
        guard let id = bundle.bundleIdentifier,
              id.range(of:"^[A-Za-z0-9][A-Za-z0-9.-]{0,199}\\z",options:.regularExpression) != nil else { return nil }
        self.init(id:id,cpu:cpu,root:root ?? Self.defaultRoot,isApplication:true)
    }

    private init(id:String, cpu:Bool, root:URL, isApplication:Bool) {
        self.id = id
        self.cpu = cpu
        self.root = root
        self.isApplication = isApplication
    }

    private var leasePrefix: String {
        if isApplication { return cpu ? "app-cpu-" : "app-gpu-" }
        return cpu ? "cpu-" : "client-"
    }

    @discardableResult public func begin() -> Bool {
        guard fd < 0 else { return true }
        try? FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,
                                                 attributes:[.posixPermissions:0o700])
        fd = open(root.appendingPathComponent(leasePrefix + id + ".lock").path,
                  O_RDWR|O_CREAT|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd >= 0, flock(fd,LOCK_SH|LOCK_NB) == 0 else { idle(); return false }
        return true
    }

    public func idle() {
        if fd >= 0 { close(fd); fd = -1 }
        workloadID = nil
        cached = 100
        refresh = 0
    }
    deinit { idle() }

    private func snapshot() -> Data? {
        let f = open(root.appendingPathComponent("state.json").path,
                     O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard f >= 0 else { return nil }
        defer { close(f) }
        var info = stat()
        guard fstat(f,&info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= 1_048_576 else { return nil }
        let size = Int(info.st_size)
        var data = Data(count:size + 1)
        let count = data.withUnsafeMutableBytes { read(f,$0.baseAddress,size + 1) }
        guard count == size else { return nil }
        data.removeLast()
        return data
    }

    public func budget() -> Int {
        guard fd >= 0 else { return 100 }
        guard clock.systemUptime >= refresh else { return cached }
        refresh = clock.systemUptime + 0.05
        cached = 100
        workloadID = nil
        guard let data = snapshot(),
              let state = try? JSONDecoder().decode(State.self,from:data), state.version == 1,
              (0...2).contains(Date().timeIntervalSince1970 - state.timestamp),
              let workload = isApplication ? state.includedApps?[id] : id,
              let share = (cpu ? state.cpuTargets : state.targets)?[workload], (1...100).contains(share) else { return 100 }
        // The included-app mapping comes from the coordinator snapshot.
        guard workload.range(of:"^[a-z][a-z0-9-]{0,47}\\z",options:.regularExpression) != nil else { return 100 }
        workloadID = workload
        cached = share
        return share
    }

    public func report(stepSeconds:Double) {
        guard !cpu else { return }
        sample("step",stepSeconds)
    }
    private func sample(_ prefix:String,_ value:Double) {
        guard fd >= 0, value > 0, value <= 1e6, let workload = isApplication ? workloadID : id else { return }
        let data = Data("\(Date().timeIntervalSince1970) \(value)\n".utf8)
        try? data.write(to:root.appendingPathComponent("\(prefix)-\(workload)"),options:.atomic)
    }
    public func report(tokensPerSecond rate: Double) {
        guard !isApplication, !cpu, fd >= 0, rate > 0, rate <= 1e6 else { return }
        let sample = "\(Date().timeIntervalSince1970) \(rate)\n"
        try? Data(sample.utf8).write(to:root.appendingPathComponent("rate-\(id)"),options:.atomic)
    }

    public func batch<T>(synchronize: () -> Void = {}, cancelled: () -> Bool = { false },
                         _ work: () throws -> T) rethrows -> T {
        let start = clock.systemUptime
        let result = try work()
        if budget() < 100 {
            synchronize()
            let end = clock.systemUptime
            while !cancelled() {
                let p = Double(budget())
                let left = (end-start)*(100-p)/p - (clock.systemUptime-end)
                if left <= 0 { break }
                let before = clock.systemUptime
                Thread.sleep(forTimeInterval:min(0.02,left))
                let after = clock.systemUptime
                if after >= nextPause {
                    nextPause = after + 0.5
                    sample(cpu ? "pause-cpu" : "pause-gpu",(after-before)*1000)
                }
            }
        }
        return result
    }
}
