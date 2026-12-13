import Foundation

@main struct UpgradeTests {
    static func main() throws {
        let fm = FileManager.default
        let os = OperatingSystemVersion(majorVersion:15,minorVersion:2,patchVersion:1)
        precondition(SignedUpdate.supports("15.2.1",on:os))
        precondition(SignedUpdate.supports("14",on:os))
        precondition(!SignedUpdate.supports("15.3",on:os))
        precondition(!SignedUpdate.supports("15.2.2",on:os))
        precondition(!SignedUpdate.supports("15..0",on:os))
        guard CommandLine.arguments.count == 5 else { fatalError("Pass old.app oldVersion new.app newVersion") }
        let args = CommandLine.arguments
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:root) }
        let dest = root.appendingPathComponent("Installed.app")
        let next = root.appendingPathComponent("Candidate.app")
        try fm.copyItem(at:URL(fileURLWithPath:args[1]),to:dest)
        try fm.copyItem(at:URL(fileURLWithPath:args[3]),to:next)
        let state = root.appendingPathComponent("lab")
        try fm.createDirectory(at:state,withIntermediateDirectories:false)
        let policy = state.appendingPathComponent("policy.json")
        let snapshot = state.appendingPathComponent("state.json")
        func exercise() throws {
            if fm.fileExists(atPath:snapshot.path) { try fm.removeItem(at:snapshot) }
            let process = Process()
            process.executableURL = dest.appendingPathComponent("Contents/MacOS/GPUCoordinator")
            process.arguments = ["--serve","--test-directory",state.path]
            try process.run()
            defer { if process.isRunning { process.terminate() }; process.waitUntilExit() }
            for _ in 0..<100 {
                if let data = try? Data(contentsOf:snapshot),
                   let json = try JSONSerialization.jsonObject(with:data) as? [String:Any],
                   json["mode"] as? String == "Adaptive" { return }
                Thread.sleep(forTimeInterval:0.05)
            }
            fatalError("No fresh Adaptive heartbeat")
        }
        try SignedUpdate.verify(dest,version:args[2],predecessor:true)
        let hasHelper = fm.fileExists(atPath:dest.appendingPathComponent("Contents/MacOS/GPUFanBoost").path)
        if !hasHelper { precondition((try? SignedUpdate.verify(dest,version:args[2])) == nil) }
        var saved:[String:Any] = ["mode":"Adaptive","apps":[
            ["id":"worker","name":"Worker","source":"client","weight":35,"cpuWeight":60,"gpuMax":75],
            ["id":"chat","name":"Chat","source":"client","weight":65,"cpuWeight":40,"cpuMax":85]]]
        if hasHelper {
            saved["boost"] = ["preset":"Balanced","start":68,"full":88,"peak":100,"anticipate":true,"fixedRPM":3500]
        }
        let bytes = try JSONSerialization.data(withJSONObject:saved,options:.sortedKeys)
        try bytes.write(to:policy)
        try exercise()
        try SignedUpdate.install(dest,candidate:next,current:args[2],next:args[4])
        try SignedUpdate.verify(next,version:args[2],predecessor:true)
        precondition((try? SignedUpdate.install(dest,candidate:next,current:args[4],next:args[2])) == nil)
        try exercise()
        let retained = try Data(contentsOf:policy)
        precondition(retained == bytes)
        print("PASS signed migration from",hasHelper ? "fan-enabled" : "Standard",
              "with priorities, limits, policy, predecessor, downgrade rejection and fresh heartbeat")
    }
}
