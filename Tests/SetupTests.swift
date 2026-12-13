import Foundation

func testSetupPlan(_ entries:[Entry]) {
    var policy = Policy()
    policy.set("comfyui",75)
    policy.set("omlx",65,cpu:true)
    let original = policy
    let idle = Snapshot()
    let ordered = SetupPlan.choices(entries,installed:["ollama"],policy:policy,snapshot:idle)
    precondition(ordered.first?.id == "ollama")
    precondition(ordered[1].id == "comfyui")
    let active = Snapshot(targets:["omlx":50],cpuTargets:["omlx":70],clients:["omlx"])
    precondition(SetupPlan.choices(entries,installed:["ollama"],policy:policy,snapshot:active).first?.id == "omlx")
    let signals = Snapshot(targets:["llama":50,"omlx":50],cpuTargets:["ffmpeg":100],clients:["omlx"],
                           status:["comfyui":"Adapter ready"],detected:["jan","llama"])
    let ranked = SetupPlan.choices(entries,installed:["ollama","lm-studio"],open:["lm-studio"],policy:policy,snapshot:signals)
    precondition(Array(ranked.prefix(7).map(\.id)) == ["omlx","ffmpeg","llama","comfyui","jan","lm-studio","ollama"])
    precondition(SetupPlan.evidence("lm-studio",installed:[],open:["lm-studio"],policy:policy,snapshot:idle) == .open)
    precondition(SetupPlan.evidence("llama",installed:[],open:["llama"],policy:policy,snapshot:signals) == .demand)
    precondition(SetupPlan.evidence("omlx",installed:[],open:["omlx"],policy:policy,snapshot:signals) == .worker)
    precondition(SetupPlan.choices(entries,installed:["ollama","lm-studio"],open:[],policy:policy,snapshot:idle).first?.id == "ollama")
    for entry in entries {
        let plan = SetupPlan(entry:entry,current:policy,snapshot:idle)
        if policy.apps.contains(where:{ $0.id == entry.id }) {
            precondition(plan.preview == nil && plan.configured != nil)
        } else {
            var applied = policy
            applied.add(entry.workload)
            precondition(plan.preview == applied && applied.valid)
            let undo = SetupChange(id:entry.id,before:policy,after:applied)
            precondition(undo.canUndo(applied,relayActive:false))
            precondition(!undo.canUndo(applied,relayActive:true))
            applied.mode = .off
            precondition(!undo.canUndo(applied,relayActive:false))
        }
        precondition(!plan.guidance.isEmpty && plan.capability == "No active worker")
    }
    precondition(policy == original)
    let ollama = ordered[0]
    let om = entries.first { $0.id == "omlx" }!
    let relay = entries.first { $0.id == "jan" }!
    let manual = entries.first { $0.id == "mlx-lm" }!
    precondition(SetupPlan(entry:ollama,current:policy,snapshot:idle).checksPort)
    precondition(SetupPlan(entry:relay,current:policy,snapshot:idle).checksPort)
    precondition(!SetupPlan(entry:manual,current:policy,snapshot:idle).checksPort)
    precondition(SetupPlan(entry:om,current:policy,snapshot:active).capability == "CPU and GPU workers connected")
    let request = Snapshot(targets:["omlx":50])
    precondition(SetupPlan(entry:om,current:policy,snapshot:request).capability == "Demand only")
    var mixed = Snapshot(targets:["omlx":50],cpuTargets:["omlx":100])
    func setup() -> SetupPlan { SetupPlan(entry:om,current:policy,snapshot:mixed) }
    precondition(setup().resources.map(\.evidence) == [.demand,.unrestricted])
    precondition(setup().guidance.contains("GPU adapter"))
    mixed.clients = ["omlx"]
    mixed.cpuTargets["omlx"] = 25
    mixed.gpuPauseMS = ["omlx":3]
    for invalid in [Double.nan, .infinity, 0, -1] {
        mixed.cpuPauseMS = ["omlx":invalid]
        precondition(setup().resources.map(\.evidence) == [.paused(50,3),.pending(25)])
        precondition(setup().guidance.contains("Diagnostics"))
    }
    mixed.cpuPauseMS = ["omlx":0.03]
    precondition(setup().resources.last!.evidence.summary.contains("<0.1 ms"))
    precondition(setup().guidance.contains("Activity"))
    mixed.mode = .off
    precondition(setup().resources.map(\.evidence) == [.off,.off])
    precondition(setup().guidance.contains("paused"))
    mixed.mode = .auto
    mixed.targets.removeAll()
    mixed.cpuTargets["omlx"] = 100
    precondition(setup().resources.map(\.evidence) == [.awaitingTarget,.unrestricted])
    for i in 0..<10 { policy.add(Workload(id:"job-\(i)",name:"Job",weight:1,source:.client)) }
    precondition(policy.valid && SetupPlan(entry:ollama,current:policy,snapshot:idle).preview == nil)
    print("PASS setup ranking, connection signals, registry guidance, port disclosures and CPU/GPU previews")
}
