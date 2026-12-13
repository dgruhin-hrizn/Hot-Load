import Foundation
import Darwin

@main struct SDKCheck {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        precondition(GPUClient("../invalid",root:root) == nil)
        let client = GPUClient("swift",root:root)!
        precondition(client.begin())
        let path = root.appendingPathComponent("state.json")
        let bundleURL = root.appendingPathComponent("Fixture.app")
        let contents = bundleURL.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at:contents,withIntermediateDirectories:true)
        let bundleID = "local.gpucoordinator.sdk-fixture"
        let plist = try PropertyListSerialization.data(fromPropertyList:["CFBundleIdentifier":bundleID],
                                                        format:.xml,options:0)
        try plist.write(to:contents.appendingPathComponent("Info.plist"))
        let bundle = Bundle(url:bundleURL)!
        let appGPU = GPUClient(application:bundle,root:root)!
        let appCPU = GPUClient(application:bundle,cpu:true,root:root)!
        precondition(appGPU.begin() && appCPU.begin())
        for resource in ["cpu","gpu"] {
            precondition(FileManager.default.fileExists(atPath:root.appendingPathComponent("app-\(resource)-\(bundleID).lock").path))
        }
        func write(_ age: Double, included:Bool = true) throws {
            let t = Date().timeIntervalSince1970-age
            let entries = included ? "\"\(bundleID)\":\"swift\"" : ""
            try Data("{\"includedApps\":{\(entries)},\"cpuTargets\":{\"swift\":20},\"targets\":{\"swift\":50},\"timestamp\":\(t),\"version\":1}".utf8).write(to:path)
        }
        try write(0)
        precondition(client.budget() == 50 && appGPU.budget() == 50 && appCPU.budget() == 20)
        let cpu = GPUClient("swift",cpu:true,root:root)!
        precondition(cpu.begin() && cpu.budget() == 20)
        cpu.idle()
        var sync = false
        let start = Date()
        _ = client.batch(synchronize:{ sync = true }) { usleep(15000) }
        precondition(sync && Date().timeIntervalSince(start) >= 0.029)
        client.report(tokensPerSecond:120)
        precondition(FileManager.default.fileExists(atPath:root.appendingPathComponent("rate-swift").path))
        try write(0,included:false)
        usleep(60000)
        precondition(appGPU.budget() == 100 && appCPU.budget() == 100)
        appGPU.report(stepSeconds:2)
        precondition(!FileManager.default.fileExists(atPath:root.appendingPathComponent("step-swift").path))
        try write(0)
        let other = root.appendingPathComponent("other.json")
        try FileManager.default.moveItem(at:path,to:other)
        try FileManager.default.createSymbolicLink(at:path,withDestinationURL:other)
        usleep(60000)
        precondition(appGPU.budget() == 100 && appCPU.budget() == 100)
        try FileManager.default.removeItem(at:path)
        precondition(mkfifo(path.path,0o600) == 0)
        usleep(60000)
        alarm(3)
        precondition(appGPU.budget() == 100 && appCPU.budget() == 100)
        alarm(0)
        try FileManager.default.removeItem(at:path)
        try write(0)
        usleep(60000)
        precondition(appGPU.budget() == 50 && appCPU.budget() == 20)
        appGPU.idle()
        precondition(appGPU.begin())
        appGPU.report(stepSeconds:2)
        precondition(!FileManager.default.fileExists(atPath:root.appendingPathComponent("step-swift").path))
        try write(3)
        usleep(60000)
        precondition(client.budget() == 100)
        client.idle()
        appGPU.idle()
        appCPU.idle()
        print("PASS Swift lease, completion barrier, pacing, rate, expiry")
    }
}
