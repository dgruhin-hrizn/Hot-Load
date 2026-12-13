import Foundation

/// A local recommendation. Reading a plan never probes servers or writes settings.
struct SetupPlan {
    let entry: Entry
    let current: Policy
    let snapshot: Snapshot

    // Rank by evidence, keeping catalog order within each group.
    static func choices(_ entries:[Entry], installed:Set<String>, policy:Policy, snapshot:Snapshot) -> [Entry] {
        let configured = Set(policy.apps.map(\.id))
        let active = Set(snapshot.clients).union(snapshot.cpuTargets.keys).union(snapshot.targets.keys)
        let found = installed.union(snapshot.detected)
        func rank(_ id:String) -> Int {
            if active.contains(id) { return 0 }
            if found.contains(id) { return 1 }
            return configured.contains(id) ? 2 : 3
        }
        return entries.sorted { rank($0.id) < rank($1.id) }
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

    var guidance: String {
        if snapshot.clients.contains(entry.id) || snapshot.cpuTargets[entry.id] != nil {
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
