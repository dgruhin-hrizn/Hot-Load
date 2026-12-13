import Foundation

// A GPU reservation and a CPU worker can coexist under one workload ID.
// A recent wait proves pacing only for the resource with a live limit.
enum WorkerEvidence:Equatable {
    case demand, off, awaitingTarget, unrestricted, pending(Int), paused(Int,Double)
    init?(_ snapshot:Snapshot, id:String, cpu:Bool) {
        let target = (cpu ? snapshot.cpuTargets : snapshot.targets)[id]
        if cpu && target == nil { return nil }
        if !cpu && !snapshot.clients.contains(id) {
            guard target != nil else { return nil }
            self = .demand
            return
        }
        guard snapshot.mode != .off else { self = .off; return }
        guard let target else { self = .awaitingTarget; return }
        guard target < 100 else { self = .unrestricted; return }
        if let ms = (cpu ? snapshot.cpuPauseMS : snapshot.gpuPauseMS)?[id], ms.isFinite && ms > 0 {
            self = .paused(target,ms)
        } else { self = .pending(target) }
    }
    var summary:String {
        switch self {
        case .demand: return "Demand only"
        case .off: return "Connected · scheduling off"
        case .awaitingTarget: return "Waiting for target"
        case .unrestricted: return "100% target · unrestricted"
        case .pending(let target): return "\(target)% target · pause unconfirmed"
        case .paused(let target,let ms):
            return "\(target)% target · " + (ms < 0.1 ? "<0.1" : String(format:"%.1f",ms)) + " ms recent pause"
        }
    }
    var needsEvidence:Bool {
        switch self {
        case .pending,.awaitingTarget: return true
        default: return false
        }
    }
}

// Count CPU and GPU separately, even when both belong to one app.
// Only a limited, cooperating worker is expected to report a pause.
struct WorkerLimit {
    let id:String
    let resource:String
    let target:Int
    let pause:Double?
    var confirmed:Bool { pause != nil }

    static func current(_ snapshot:Snapshot) -> [WorkerLimit] {
        var limits = [WorkerLimit]()
        for cpu in [true,false] {
            let resource = cpu ? "CPU" : "GPU"
            let targets = cpu ? snapshot.cpuTargets : snapshot.targets
            for id in targets.keys.sorted() {
                switch WorkerEvidence(snapshot,id:id,cpu:cpu) {
                case .pending(let target):
                    limits.append(Self(id:id,resource:resource,target:target,pause:nil))
                case .paused(let target,let ms):
                    limits.append(Self(id:id,resource:resource,target:target,pause:ms))
                default: continue
                }
            }
        }
        return limits
    }

    var detail:String {
        let prefix = "\(id) · \(resource) target \(target)% · "
        guard let pause else { return prefix + "pause unconfirmed" }
        return prefix + (pause < 0.1 ? "<0.1" : String(format:"%.1f",pause)) + " ms recent pause"
    }
}

// Never include request content in connection reports.
// Never forward server text, headers, credentials or localized network errors.
struct ConnectionReport {
    enum Level { case success, attention, failure }
    let level: Level
    let title: String
    let action: String
    let endpoint: String?
    let date = Date()

    init(_ level:Level, _ title:String, _ action:String, _ endpoint:String? = nil) {
        self.level = level
        self.title = title
        self.action = action
        self.endpoint = endpoint
    }

    static func local(_ app:Workload, snapshot s:Snapshot, hint:String) -> Self {
        let id = app.id
        let gpu = WorkerEvidence(s,id:id,cpu:false)
        let cpu = WorkerEvidence(s,id:id,cpu:true)
        if s.clients.contains(id) || cpu != nil {
            let details = [gpu.map { "GPU · " + $0.summary },cpu.map { "CPU · " + $0.summary }]
                .compactMap { $0 }.joined(separator:". ") + "."
            let waiting = gpu?.needsEvidence == true || cpu?.needsEvidence == true
            return Self(waiting ? .attention : .success,waiting ? "Worker connected · pause unconfirmed" : "Worker connected",
                        details + (waiting ? " Run pacing diagnostics during a longer overlap." : ""))
        }
        if s.targets[id] != nil {
            return Self(.attention,"Demand only","This job reserves GPU time. Connect a pacing adapter to the worker you want to slow down.")
        }
        if s.status[id] == "Adapter ready" {
            return Self(.success,"Adapter ready · idle","Start a job and test again while it is running.")
        }
        if id == "omlx" {
            return Self(.attention,"Observation off","Choose Observe oMLX to check local activity, or start a job with a cooperating adapter.")
        }
        if id == "comfyui" {
            return Self(.attention,"No active ComfyUI worker","Run a supported workflow with the pacing plugin enabled. If just installed, restart ComfyUI after current jobs finish.")
        }
        return Self(.attention,"No active worker",hint)
    }
}

enum ProbeFailure: Error {
    case refused, timeout, disconnected, invalidPort, settings, credentials, tooLarge, malformed, incompatible, metrics, network
    case http(Int)

    static func transport(_ code:URLError.Code) -> Self {
        switch code {
        case .cannotConnectToHost: return .refused
        case .timedOut: return .timeout
        case .networkConnectionLost: return .disconnected
        default: return .network
        }
    }

    func report(_ endpoint:String?, kind:EngineKind? = nil) -> ConnectionReport {
        func fail(_ reason:String,_ action:String) -> ConnectionReport { .init(.failure,reason,action,endpoint) }
        let metricsHelp = kind == .llama ? "Enable --metrics on llama-server and check its port." :
            kind == .strata ? "Check the Strata port and enable Prometheus metrics." :
            "Check the vLLM port and enable Prometheus metrics."
        switch self {
        case .refused: return fail("Could not connect","Start the local server and verify its listening port matches the one shown.")
        case .timeout: return fail("Local request timed out","Check the server is running on this port. Wait for model loading to finish, then retry.")
        case .disconnected: return fail("Connection interrupted","Check whether the server restarted or closed the connection. Retry when it is ready.")
        case .invalidPort: return fail("Invalid local port","Set a server port from 1 to 65535.")
        case .settings: return fail("Cannot read oMLX settings","Open oMLX and save its local server configuration. Then retry.")
        case .credentials: return fail("Invalid oMLX configuration","Check the configured server port and API key in oMLX. No request was sent.")
        case .tooLarge: return fail("Response exceeded 1 MiB","Check that the port points to the intended service. Reduce the metrics or model list size.")
        case .malformed: return fail("Invalid JSON response","Check the port and API path. A web interface may be answering instead of the API.")
        case .incompatible: return fail("Unexpected API response","Check the engine type, port and API version. The expected fields were missing.")
        case .metrics: return fail("Expected activity metrics missing",metricsHelp)
        case .network: return fail("Local request failed","Check that the server accepts HTTP on 127.0.0.1 at the indicated port.")
        case .http(let code):
            let prefix = "HTTP \(code) · "
            switch code {
            case 300...399: return fail(prefix + "redirect blocked","Use the local API port directly. Hot Load does not follow redirects.")
            case 401,403: return fail(prefix + "access denied",kind == nil ?
                "Verify the API key and activity permissions in oMLX." :
                "Check local API permissions. This probe sends no credentials. Keep authentication enabled and use an adapter if needed.")
            case 404: return fail(prefix + "endpoint missing",[.llama,.vllm,.strata].contains(kind) ? metricsHelp : "Check that this server supports the displayed API path and port.")
            case 429: return fail(prefix + "rate limited","Wait before retrying. Check the server’s local request limits.")
            case 500...599: return fail(prefix + "server error","Check the local server log and retry after it recovers.")
            default: return fail(prefix + "unexpected status","Check the configured port and API path. The probe expects HTTP 200.")
            }
        }
    }
}

extension EngineKind {
    var probePath:String? {
        switch self {
        case .llama,.vllm: return "metrics"
        case .strata: return "metrics/prometheus"
        case .ollama: return "api/version"
        case .studio: return "api/v0/models"
        case .openai: return "v1/models"
        case .client: return nil
        }
    }
}

extension LocalProbe {
    func diagnose(_ kind:EngineKind, port:Int) async -> ConnectionReport {
        guard let path = kind.probePath else { return .init(.attention,"Adapter only","Start a job with the adapter enabled.") }
        let endpoint = "127.0.0.1:\(port)/\(path)"
        do {
            let signal = try await sample(kind,port:port)
            if signal.observed {
                return .init(.success,signal.active ? "Metrics online · busy" : "Metrics online · idle",
                             "Metrics show demand. Only a connected worker can confirm pacing.",endpoint)
            }
            return .init(.success,"Server reachable","Route a request through the local relay to signal demand. A relay alone cannot pace the server.",endpoint)
        } catch {
            return (error as? ProbeFailure ?? .network).report(endpoint,kind:kind)
        }
    }
}
