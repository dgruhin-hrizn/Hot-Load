import Foundation

// Test-only entry point. All settings and ports are provided by the fixture.
@main struct ConnectionTests {
    static func main() async {
        precondition(ProbeFailure.transport(.cannotConnectToHost).report(nil).title == "Could not connect")
        precondition(ProbeFailure.transport(.timedOut).report(nil).title.contains("timed out"))
        let args = CommandLine.arguments
        let probe = LocalProbe()
        let report: ConnectionReport
        if args[1] == "omlx" {
            report = await probe.omlx(settings:URL(fileURLWithPath:args[2])).1
        } else {
            report = await probe.diagnose(EngineKind(rawValue:args[1])!,port:Int(args[2])!)
        }
        print(report.level,report.endpoint ?? "local",report.title,report.action)
        let app = Policy().apps[0]
        var snap = Snapshot(targets:[app.id:50])
        func result() -> ConnectionReport { .local(app,snapshot:snap,hint:"") }
        precondition(result().title == "Demand only")
        snap.clients = [app.id]
        precondition(result().level == .attention)
        snap.gpuPauseMS = [app.id:12]
        precondition(result().level == .success)
        snap.cpuTargets = [app.id:35]
        precondition(result().level == .attention)
        snap.cpuPauseMS = [app.id:0]
        precondition(result().level == .attention)
        snap.cpuPauseMS = [app.id:6]
        precondition(result().level == .success)
        snap.clients = []
        precondition(result().action.contains("GPU · Demand only") && result().action.contains("CPU · 35%"))
        precondition(!result().action.contains("12.0 ms"))
    }
}
