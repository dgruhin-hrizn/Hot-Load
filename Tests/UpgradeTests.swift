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
        let boost = fm.fileExists(atPath:dest.appendingPathComponent("Contents/MacOS/GPUFanBoost").path)
        precondition((try? SignedUpdate.install(dest,candidate:next,current:args[2],next:args[4],boost:!boost)) == nil)
        try SignedUpdate.install(dest,candidate:next,current:args[2],next:args[4],boost:boost)
        try SignedUpdate.verify(next,version:args[2],boost:boost)
        precondition((try? SignedUpdate.install(dest,candidate:next,current:args[4],next:args[2],boost:boost)) == nil)
        let bin = dest.appendingPathComponent("Contents/MacOS/GPUCoordinator")
        let process = Process()
        process.executableURL = bin
        let state = root.appendingPathComponent("lab")
        process.arguments = ["--serve","--test-directory",state.path]
        try process.run()
        defer { if process.isRunning { process.terminate() }; process.waitUntilExit() }
        for _ in 0..<100 {
            if fm.fileExists(atPath:state.appendingPathComponent("state.json").path) {
                print("PASS signed upgrade, preserved predecessor, rejected downgrade and wrong edition, new heartbeat")
                return
            }
            Thread.sleep(forTimeInterval:0.05)
        }
        fatalError("No heartbeat after upgrade")
    }
}
