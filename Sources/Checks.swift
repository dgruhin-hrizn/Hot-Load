import Foundation
import Darwin

struct Checks {
    static func benchmark() throws -> String {
        let store = Store(root:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at:store.root) }
        let engine = try Engine(store)
        engine.offline = true
        func lease(_ name:String) throws -> Int32 {
            let fd = open(store.file(name + ".lock").path,O_RDWR|O_CREAT|O_EXCL,0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
            guard flock(fd,LOCK_SH|LOCK_NB) == 0 else {
                close(fd)
                throw CocoaError(.fileWriteUnknown)
            }
            return fd
        }
        let render = try lease("client-comfyui")
        defer { close(render) }
        let policy = Policy()
        let solo = try engine.tick(policy)
        let request = try lease("request-omlx")
        let start = ProcessInfo.processInfo.systemUptime
        var samples = [Double]()
        do {
            defer { close(request) }
            for _ in 0..<100 {
                let t = ProcessInfo.processInfo.systemUptime
                let shared = try engine.tick(policy)
                guard shared.targets["comfyui"] == 50 else { throw CocoaError(.fileReadCorruptFile) }
                samples.append((ProcessInfo.processInfo.systemUptime-t)*1000)
            }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime-start
        let recovered = try engine.tick(policy)
        guard solo.targets["comfyui"] == 100, recovered.targets["comfyui"] == 100 else { throw CocoaError(.fileReadCorruptFile) }
        return String(format:"100%% → 50%% → 100%% · 100 scheduler ticks in %.1f ms · p95 %.2f ms",elapsed*1000,samples.sorted()[94])
    }

    static func profile(_ policy:Policy) -> Policy {
        var copy = policy
        copy.boost = nil
        for i in copy.apps.indices {
            let a = copy.apps[i]
            copy.apps[i] = Workload(id:a.id,name:a.id,weight:a.weight,source:.client,goal:a.goal,
                protect:a.protect,cpuWeight:a.cpuWeight,cpuMax:a.cpuMax,gpuMax:a.gpuMax,kind:a.kind)
        }
        return copy
    }

    static func restore(_ data:Data, to current:Policy) throws -> Policy {
        let saved = try JSONDecoder().decode(Policy.self,from:data)
        guard saved.valid, Set(saved.apps.map(\.id)) == Set(current.apps.map(\.id)) else { throw CocoaError(.fileReadCorruptFile) }
        return Preset.custom.apply(to:current,favorite:nil,saved:saved)
    }

    static func newer(_ tag:String,than current:String) -> Bool {
        guard tag.range(of:"^v?[0-9]{1,6}(\\.[0-9]{1,6}){2}\\z",options:.regularExpression) != nil else { return false }
        return String(tag.drop(while:{$0=="v"})).compare(current,options:.numeric) == .orderedDescending
    }
}
