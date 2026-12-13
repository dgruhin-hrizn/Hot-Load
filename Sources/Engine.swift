import Foundation
import AppKit
import IOKit
import Darwin

func locked(_ url: URL) -> Bool {
    let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    return flock(fd, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK
}

struct CPUUsage {
    private var previous: [UInt32]?
    mutating func sample() -> Int? {
        var ticks = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue:ticks)/MemoryLayout<integer_t>.stride)
        let capacity = Int(count)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_,host) }
        let status = withUnsafeMutablePointer(to:&ticks) {
            $0.withMemoryRebound(to:integer_t.self,capacity:capacity) {
                host_statistics(host,HOST_CPU_LOAD_INFO,$0,&count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let t = ticks.cpu_ticks
        let current = [t.0,t.1,t.2,t.3]
        defer { previous = current }
        guard let last = previous else { return nil }
        let delta = zip(current,last).map { Int($0 &- $1) }
        let total = delta.reduce(0,+)
        return total > 0 ? 100 - (100*delta[Int(CPU_STATE_IDLE)] + total/2)/total : nil
    }
}

func gpuLoad() -> Int? {
    let gpu = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
    guard gpu != 0 else { return nil }
    defer { IOObjectRelease(gpu) }
    let stats = IORegistryEntryCreateCFProperty(gpu, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String:Any]
    return stats?["Device Utilization %"] as? Int
}

final class LocalProbe: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session: URLSession = {
        let conf = URLSessionConfiguration.ephemeral
        conf.connectionProxyDictionary = [:]
        conf.httpShouldSetCookies = false
        conf.urlCache = nil
        conf.urlCredentialStorage = nil
        conf.timeoutIntervalForRequest = 0.8
        conf.timeoutIntervalForResource = 1.2
        return URLSession(configuration:conf,delegate:self,delegateQueue:nil)
    }()
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    typealias JSON = [String:Any]
    func fetch(_ port: Int, _ path:String, key:String? = nil) async throws -> Data {
        guard (1...65535).contains(port), let url = URL(string:"http://127.0.0.1:\(port)/\(path)") else { throw ProbeFailure.invalidPort }
        var req = URLRequest(url:url)
        if let key, !key.isEmpty {
            guard key.utf8.count <= 8192, key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw ProbeFailure.credentials }
            req.setValue("Bearer " + key, forHTTPHeaderField:"Authorization")
        }
        do {
            try Task.checkCancellation()
            let (stream,response) = try await session.bytes(for:req)
            defer { stream.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw ProbeFailure.network }
            guard http.statusCode == 200 else { throw ProbeFailure.http(http.statusCode) }
            guard http.expectedContentLength <= 1048576 else { throw ProbeFailure.tooLarge }
            var data = Data()
            for try await byte in stream {
                guard data.count < 1048576 else { throw ProbeFailure.tooLarge }
                data.append(byte)
            }
            return data
        } catch let error as URLError {
            throw ProbeFailure.transport(error.code)
        }
    }
    func get(_ port:Int,_ path:String,key:String? = nil) async throws -> JSON {
        let data = try await fetch(port,path,key:key)
        guard let json = try? JSONSerialization.jsonObject(with:data) as? JSON else { throw ProbeFailure.malformed }
        return json
    }
    static func generating(_ json: JSON) -> Bool? {
        guard let models = (json["active_models"] as? JSON)?["models"] as? [JSON] else { return nil }
        return models.contains { m in
            if let b = m["generating"] as? Bool, b { return true }
            if let list = m["generating"] as? [Any], !list.isEmpty { return true }
            if let count = m["generating"] as? Int, count > 0 { return true }
            return (m["activities"] as? [JSON] ?? []).contains {
                ["generating", "synthesizing speech", "streaming speech"].contains($0["kind"] as? String ?? "")
            }
        }
    }
    func omlx(settings:URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".omlx/settings.json")) async -> (Signal?,ConnectionReport) {
        let path = "admin/api/activity"
        var endpoint:String?
        do {
            guard let data = try? Data(contentsOf:settings),
                  let config = try? JSONSerialization.jsonObject(with:data) as? JSON else { throw ProbeFailure.settings }
            let rawPort = (config["server"] as? JSON)?["port"]
            if let number = rawPort as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                throw ProbeFailure.invalidPort
            }
            let configured = rawPort as? Int
            let key = (config["auth"] as? JSON)?["api_key"] as? String
            // Never guess where to send a credential when the port is missing.
            guard configured != nil || (rawPort == nil && (key ?? "").isEmpty) else { throw ProbeFailure.credentials }
            let port = configured ?? 8000
            guard (1...65535).contains(port) else { throw ProbeFailure.invalidPort }
            endpoint = "127.0.0.1:\(port)/" + path
            let json = try await get(port,path,key:key)
            guard let active = Self.generating(json) else { throw ProbeFailure.incompatible }
            let models = (json["active_models"] as? JSON)?["models"] as? [JSON] ?? []
            let rate = models.flatMap { $0["generating"] as? [JSON] ?? [] }
                .compactMap { $0["tokens_per_second"] as? Double }.filter { $0 > 0 }.reduce(0,+)
            return (Signal(active:active,rate:rate > 0 ? rate : nil,rateStamp:Date().timeIntervalSince1970),
                    .init(.success,active ? "Activity online · generating" : "Activity online · idle",
                          "Observation can reserve GPU time. A pacing adapter is required to slow the engine itself.",endpoint))
        } catch {
            return (nil,(error as? ProbeFailure ?? .network).report(endpoint))
        }
    }
    func comfy() async -> Bool? {
        guard let json = try? await get(8188,"prompt"), let info = json["exec_info"] as? JSON,
              let count = info["queue_remaining"] as? Int else { return nil }
        return count > 0
    }
}

final class Engine {
    let store: Store
    private let probe = LocalProbe()
    private var lockFD: Int32 = -1
    private var omlx: Signal?
    private var lastActivity = Date.distantPast
    private var memoryGuard = MemoryGuard()
    private var learning = LearningMonitor()
    private var feedback = Feedback()
    private var pilotGPU = Autopilot()
    private var pilotCPU = Autopilot()
    private var thermalController = ThermalController()
    private let sensors = ThermalMonitor()
    private var lastIdle = [String:Double]()
    // Local chart bookkeeping only. Keep producer timestamps out of state.json.
    private(set) var observedRateStamps = [String:Double]()
    private var limitedSince = [String:Double]()
    let discovery: Discovery
    var lab = false
    private var queue: Bool?
    private var activityTask: Task<Void,Never>?
    private var probingComfy = false
    private var lastProbe = Date.distantPast
    private var lastQueue = Date.distantPast
    private var lastWrite = Date.distantPast
    private var last: Snapshot?
    private var load: Int?
    private var lastLoad = Date.distantPast
    private var lastFront: String?
    var offline = false
    init(_ store: Store) throws {
        self.store = store
        try store.prepare()
        discovery = Discovery(store)
        lockFD = open(store.file("engine.lock").path, O_RDWR|O_CREAT|O_NOFOLLOW|O_CLOEXEC, 0o600)
        guard lockFD >= 0 && flock(lockFD, LOCK_EX|LOCK_NB) == 0 else {
            throw NSError(domain:"GPUCoordinator",code:2,userInfo:[NSLocalizedDescriptionKey:"Another coordinator is running or the data folder is unavailable."])
        }
    }
    deinit { if lockFD >= 0 { close(lockFD) } }
    private func sample(_ name: String, at now: Date, ttl: Double, after: Double = 0, onStamp: ((Double)->Void)? = nil, context: ((String)->Void)? = nil) -> Double? {
        let url = store.file(name)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd,&st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size < 96 else { return nil }
        var data = [UInt8](repeating:0,count:96)
        let n = read(fd,&data,96)
        guard n > 0 else { return nil }
        let fields = String(decoding:data.prefix(n),as:UTF8.self).split(whereSeparator: { $0.isWhitespace })
        if let context, fields.count == 3 {
            guard fields[2].count == 32, fields[2].allSatisfy({$0.isHexDigit}) else { return nil }
            context(String(fields[2]))
        } else if fields.count != 2 { return nil }
        guard let time = Double(fields[0]), time >= after, let value = Double(fields[1]),
              (0...ttl).contains(now.timeIntervalSince1970-time), value > 0, value <= 1000000 else { return nil }
        onStamp?(time)
        return value
    }
    // A wait from a previous period of contention can still be inside the
    // two-second telemetry window. Only count waits during this continuous
    // limit. Adaptive changes below 100% keep the same window.
    private func collectPauses(_ snap: inout Snapshot, at now: Date) -> [String:Double] {
        var current = [String:Double]()
        for cpu in [false,true] {
            let targets = cpu ? snap.cpuTargets : snap.targets
            var reports = [String:Double]()
            for (id,target) in targets where target < 100 && (cpu || snap.clients.contains(id)) {
                let name = (cpu ? "pause-cpu-" : "pause-gpu-") + id
                let since = limitedSince[name] ?? now.timeIntervalSince1970
                current[name] = since
                if let pause = sample(name,at:now,ttl:2,after:since) {
                    reports[id] = pause
                }
            }
            if !reports.isEmpty {
                if cpu { snap.cpuPauseMS = reports } else { snap.gpuPauseMS = reports }
            }
        }
        return current
    }

    func tick(_ policy: Policy) throws -> Snapshot {
        let now = Date()
        let ready = locked(store.file("ready-comfyui.lock"))
        let nativeReady = locked(store.file("ready-omlx.lock"))
        let watchesApps = !offline && !lab && policy.apps.contains { $0.bundleID != nil }
        let runningBundles = watchesApps ? Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) : []
        let included = policy.apps.compactMap { app -> (String,String)? in
            guard let bundle = app.includedBundle, runningBundles.contains(bundle) else { return nil }
            return (bundle,app.id)
        }
        func busy(_ app:Workload, cpu:Bool) -> Bool {
            if let bundle = app.includedBundle {
                guard runningBundles.contains(bundle) else { return false }
                let resource = cpu ? "cpu" : "gpu"
                if locked(store.file("app-\(resource)-\(bundle).lock")) { return true }
            }
            let role = cpu ? "cpu" : "client"
            return locked(store.file("\(role)-\(app.id).lock")) ||
                (!cpu && sample("pulse-\(app.id)",at:now,ttl:0.45) != nil)
        }
        let live = policy.apps.filter { busy($0,cpu:false) }.map(\.id)
        if !offline { discovery.poll(policy,now:now) }
        if !offline && !lab {
            if !policy.apps.contains(where: { $0.source == .generation }) {
                activityTask?.cancel()
                activityTask = nil
                omlx = nil
                lastProbe = .distantPast
            } else if activityTask == nil && now.timeIntervalSince(lastProbe) > (live.isEmpty ? 0.85 : 0.23) {
                lastProbe = now
                activityTask = Task { @MainActor in
                    guard !Task.isCancelled else { return }
                    let result = await self.probe.omlx()
                    guard !Task.isCancelled else { return }
                    self.omlx = result.0
                    self.lastActivity = Date()
                    self.activityTask = nil
                }
            }
            if policy.apps.contains(where:{ $0.id == "comfyui" && $0.adapter == nil }) && !ready && !probingComfy && now.timeIntervalSince(lastQueue) > 1.5 {
                lastQueue = now
                probingComfy = true
                Task { @MainActor in
                    self.queue = await self.probe.comfy()
                    self.probingComfy = false
                }
            }
            if now.timeIntervalSince(lastLoad) >= 1 { load = gpuLoad(); lastLoad = now }
        }
        let legacy = !offline && !lab && locked(FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/comfyui-omlx-pacing/priority.lock"))
        if watchesApps, let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           front != Bundle.main.bundleIdentifier { lastFront = front }
        var active = Set(live)
        var snap = Snapshot(mode:policy.mode, clients:live, load:load)
        snap.includedApps = Dictionary(uniqueKeysWithValues:included)
        let cpu = policy.apps.filter { busy($0,cpu:true) }
        let cpuPlan = pilotCPU.plan(policy,active:Set(cpu.map(\.id)),cpu:true,requests:[],front:lastFront,now:ProcessInfo.processInfo.systemUptime)
        snap.cpuTargets = cpuPlan.shares
        snap.pilotCPU = cpuPlan.reasons
        var requests = Set<String>()
        snap.detected = discovery.detected(policy,now:now)
        var tagged = [String:(String,Double)]()
        var rateStamps = [String:Double]()
        for app in policy.apps {
            if live.contains(app.id) {
                let since = lastIdle[app.id] ?? 0
                var stamp = 0.0
                if let step = sample("step-" + app.id,at:now,ttl:3,after:since,onStamp:{ stamp = $0 }) {
                    if snap.stepTimestamps == nil { snap.stepTimestamps = [:] }
                    snap.stepTimestamps?[app.id] = stamp
                    if snap.stepSeconds == nil { snap.stepSeconds = [:] }
                    snap.stepSeconds?[app.id] = step
                }
            }
            let signal = app.source == .generation ? (now.timeIntervalSince(lastActivity) < 2 ? omlx : nil)
                                                   : discovery.signal(app,now:now)
            let requested = locked(store.file("request-\(app.id).lock"))
            if requested { requests.insert(app.id) }
            let running = app.bundleID.map(runningBundles.contains) ?? false
            var detail = "Idle"
            if live.contains(app.id) {
                detail = "Pacing connected"
            } else if requested || (legacy && app.id == "omlx") {
                detail = "Priority requested"
                active.insert(app.id)
            } else if let s = signal, app.source != .generation {
                if s.active { active.insert(app.id); detail = "Processing · observed" }
                else { detail = s.observed ? "Idle · observed" : "Detected · waiting for relay" }
            } else if app.source == .generation {
                if signal?.active == true { active.insert(app.id); detail = "Generating · observed" }
                else { detail = signal == nil ? "API unavailable" : (nativeReady ? "Adapter ready" : "Idle · observed") }
            } else if app.id == "comfyui" {
                if ready { detail = "Adapter ready" }
                else if queue == true {
                    // An unmodified background renderer cannot yield. Throttling the
                    // foreground model alone makes existing starvation worse.
                    detail = "Queue busy · restart to connect"
                }
                else { detail = queue == nil ? "Waiting for adapter" : "Restart to connect" }
            } else if app.includedBundle != nil {
                detail = running ? "Open · watching for work" : "Closed · watching for launch"
            } else if app.source == .frontmost || app.source == .running {
                let focus = app.source == .frontmost
                if running && (!focus || lastFront == app.bundleID) {
                    active.insert(app.id)
                    detail = focus ? "Frontmost · observed" : "Open · observed"
                } else { detail = focus ? "Watch focus" : "Watch launch" }
            }
            if active.contains(app.id) {
                var stamp = 0.0
                var key = ""
                if let value = sample("rate-" + app.id,at:now,ttl:2,after:lastIdle[app.id] ?? 0,
                                      onStamp:{ stamp = $0 },context:{ key = $0 }) ?? signal?.rate,
                   value > 0, value < 1000000,
                   let measured = stamp > 0 ? stamp : signal?.rateStamp,
                   measured >= (lastIdle[app.id] ?? 0), now.timeIntervalSince1970 - measured <= 2 {
                    rateStamps[app.id] = measured
                    if !key.isEmpty && stamp > 0 { tagged[app.id] = (key,stamp) }
                    snap.rates[app.id] = (value*10).rounded()/10
                }
                snap.levels[app.id] = live.contains(app.id) ? "Cooperative" : "Observed"
                if snap.rates[app.id] != nil && policy.mode == .adaptive && app.goal != nil {
                    snap.levels[app.id] = live.contains(app.id) ? "Adaptive" : "Observed + rate"
                }
            } else if let s = signal { snap.levels[app.id] = s.observed ? "Observed" : "Detected" }
            else if app.port != nil && app.adapter != "client" { detail = "Waiting on port " + String(app.port!) }
            if !active.contains(app.id) { lastIdle[app.id] = now.timeIntervalSince1970 }
            snap.status[app.id] = detail
        }
        let thermal = policy.thermal ?? ThermalPolicy()
        let uptime = ProcessInfo.processInfo.systemUptime
        let isolated = offline || lab
        var cooling = thermalController.update(thermal,mode:policy.mode,
            pressure:isolated ? .nominal : .system,
            hardware:isolated ? HardwareSample() : sensors.read(now:uptime),now:uptime)
        // Keep the throughput controller from compensating for a thermal reduction.
        var scheduling = policy
        let memory: MemoryLevel = isolated || policy.memoryGuard != true ? .unknown : .read()
        let pressure = cooling.scale < 100 || memory == .warning || memory == .critical
        learning.apply(&scheduling,snapshot:&snap,active:active,tagged:tagged,
                       now:uptime,wall:now.timeIntervalSince1970,pressure:pressure)
        snap.allocations = feedback.allocate(scheduling,active,rates:cooling.scale < 100 ? [:] : snap.rates,
                                             stamps:rateStamps,contexts:tagged.mapValues { $0.0 },
                                             now:uptime,wall:now.timeIntervalSince1970)
        let gpuPlan = pilotGPU.plan(policy,active:active,cpu:false,requests:requests,front:lastFront,now:uptime)
        snap.pilotGPU = gpuPlan.reasons
        if !gpuPlan.favored.isEmpty { snap.allocations = gpuPlan.shares }
        snap.allocations = policy.capped(snap.allocations)
        snap.targets = snap.allocations
        // Protected workloads still reserve a share, while their own gate stays open.
        for app in policy.apps where (app.protect == true || gpuPlan.favored.contains(app.id)) && active.contains(app.id) {
            snap.targets[app.id] = policy.mode == .off ? 100 : app.ceiling(false)
            if live.contains(app.id) { snap.status[app.id] = snap.targets[app.id] == 100 ? "Protected · full speed" : "Protected · capped" }
        }
        ThermalController.apply(thermal,status:&cooling,apps:policy.apps,snapshot:&snap)
        snap.cooling = cooling
        memoryGuard.apply(memory,now:uptime,policy:policy,snapshot:&snap)
        let windows = collectPauses(&snap,at:now)
        if last != snap || now.timeIntervalSince(lastWrite) > 0.65 {
            var stamped = snap
            stamped.timestamp = now.timeIntervalSince1970
            try store.write(stamped,"state.json")
            last = snap
            lastWrite = now
        }
        observedRateStamps = rateStamps
        limitedSince = windows
        return snap
    }
}
