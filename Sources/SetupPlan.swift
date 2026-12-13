import Foundation

/// A local recommendation. Reading a plan never probes servers or writes settings.
struct SetupPlan {
    let entry: Entry
    let current: Policy
    let snapshot: Snapshot

    // Process presence is a setup hint only. It never establishes demand.
    enum Evidence:Int {
        case worker, demand, ready, online, open, installed, added, unknown
        var label:String? {
            switch self {
            case .worker: return "Worker connected"
            case .demand: return "Demand only"
            case .ready: return "Adapter ready"
            case .online: return "Server online"
            case .open: return "Open"
            case .installed,.added,.unknown: return nil
            }
        }
    }
    static func evidence(_ id:String, installed:Set<String>, open:Set<String>, policy:Policy, snapshot:Snapshot) -> Evidence {
        if snapshot.clients.contains(id) || snapshot.cpuTargets[id] != nil { return .worker }
        if snapshot.targets[id] != nil { return .demand }
        if snapshot.status[id] == "Adapter ready" { return .ready }
        if snapshot.detected.contains(id) { return .online }
        if open.contains(id) { return .open }
        if installed.contains(id) { return .installed }
        return policy.apps.contains(where:{ $0.id == id }) ? .added : .unknown
    }
    static func choices(_ entries:[Entry], installed:Set<String>, open:Set<String> = [], policy:Policy, snapshot:Snapshot) -> [Entry] {
        entries.map { entry in
            (entry,evidence(entry.id,installed:installed,open:open,policy:policy,snapshot:snapshot))
        }.sorted { $0.1.rawValue < $1.1.rawValue }.map { $0.0 }
    }

    var configured: Workload? { current.apps.first { $0.id == entry.id } }
    var preview: Policy? {
        guard configured == nil, current.apps.count < 12, entry.valid else { return nil }
        var result = current
        result.add(entry.workload)
        return result.valid ? result : nil
    }
    var checksPort: Bool { entry.kind != .client && entry.port != nil }
    var capability: String {
        let gpu = snapshot.clients.contains(entry.id)
        let cpu = snapshot.cpuTargets[entry.id] != nil
        if gpu && cpu { return "CPU and GPU workers connected" }
        if gpu { return "GPU worker connected" }
        if cpu { return "CPU worker connected" }
        if snapshot.targets[entry.id] != nil { return "Demand only" }
        if snapshot.status[entry.id] == "Adapter ready" { return "Adapter ready · idle" }
        if snapshot.detected.contains(entry.id) { return "Server detected · no active worker" }
        return "No active worker"
    }

    var resources:[(name:String,evidence:WorkerEvidence)] {
        [false,true].compactMap { cpu in
            WorkerEvidence(snapshot,id:entry.id,cpu:cpu).map { (cpu ? "CPU" : "GPU",$0) }
        }
    }

    var guidance: String {
        if snapshot.clients.contains(entry.id) || snapshot.cpuTargets[entry.id] != nil {
            if snapshot.mode == .off { return "The worker is connected. Scheduling is paused." }
            if resources.contains(where:{ $0.evidence.needsEvidence }) {
                return "Keep the job running and open Diagnostics to check for a reported pause. A target alone cannot confirm a wait."
            }
            if resources.contains(where:{ if case .paused = $0.evidence { return true }; return false }) {
                return "A recent pause confirms that the worker yielded. Open Activity to compare the target with performance."
            }
            if resources.contains(where:{ $0.evidence == .demand }) {
                return "The CPU worker can yield. GPU demand can influence other jobs, but pacing this app’s GPU work needs a GPU adapter."
            }
            return "Run another job on the same resource. Check Diagnostics for a recent pause while both are busy."
        }
        if snapshot.targets[entry.id] != nil {
            return "This app signals demand. Connect the background job you want to slow down to a pacing adapter."
        }
        switch entry.id {
        case "ffmpeg","blender","handbrake":
            return "Use the CPU launcher for a new command-line job. Existing jobs and GPU encoding are unaffected."
        case "comfyui":
            return "The ComfyUI plugin can pace supported GPU work. Start a workflow with the plugin enabled, then check for a connected GPU worker."
        case "omlx":
            return "Observation can give generation priority. To slow the engine itself, run it with a cooperating adapter. Observation is optional."
        case "llama","strata":
            return "Metrics signal demand. To apply GPU limits to this engine, connect its pacing adapter."
        case "vllm":
            return "Metrics can signal active requests so other workers yield. Metrics alone cannot slow this server."
        case "ollama","lm-studio","jan","draw-things":
            return "Route generation requests through a relay to signal demand. A relay cannot slow this server by itself."
        default: return entry.hint
        }
    }
}

// Undo is scoped to the open assistant and the exact priorities it just saved.
struct SetupChange {
    let id: String
    let before: Policy
    let after: Policy
    func canUndo(_ current:Policy, relayActive:Bool) -> Bool {
        !relayActive && current == after
    }
}
