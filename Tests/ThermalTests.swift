import AppKit
import Foundation
import Darwin

// The isolated test executable has no helper and never requests authorization.
let helperDigest = String(repeating:"0",count:64)

final class SimulatedFans: FanDevice {
    var modes = [0,0], targets = [1250,1250]
    var failIndex:Int?
    var failRelease = 0
    var unavailable = false
    var invalid = false
    var writes = 0
    var lagAfterWrite = 0
    var staleReads = 0
    func states() -> [FanState]? {
        if unavailable { return nil }
        let stale = staleReads > 0
        if stale { staleReads -= 1 }
        return modes.indices.map {
            FanState(index:$0,low:1000,high:invalid ? 500 : 3600,actual:targets[$0],
                     target:stale ? 1250 : targets[$0],mode:modes[$0])
        }
    }
    func mode(_ index:Int, manual:Bool) -> Bool {
        writes += 1
        if !manual && failRelease > 0 { failRelease -= 1; return false }
        modes[index] = manual ? 1 : 0
        if !manual { targets[index] = 1250 }
        return true
    }
    func target(_ index:Int,rpm:Int) -> Bool {
        writes += 1
        precondition((1000...3600).contains(rpm) && rpm >= targets[index])
        if failIndex == index { return false }
        staleReads = lagAfterWrite
        targets[index] = rpm
        return true
    }
}

@main struct ThermalTests {
    static func main() throws {
        let session = BoostSession(simulation:true)
        var restoredPreferences = BoostSettings()
        restoredPreferences.fixedRPM = 3500
        for curve in [true,false] {
            restoredPreferences.showCurve = curve
            let restored = try JSONDecoder().decode(BoostSettings.self,from:JSONEncoder().encode(restoredPreferences))
            session.tick(Snapshot(),policy:ThermalPolicy(),settings:restored)
            precondition(!session.running && session.fixedRPM == nil && session.requested == 0)
        }
        print("PASS saved curve and fixed RPM remain inactive without an explicit start")
        let hw = HardwareSample(temperatures:[.nan, .infinity, 40, 0, -10, 72, 84, 150],
                                fans:[1200,1250],fanCount:2)
        precondition(hw.average == 78 && hw.hottest == 84 && hw.channels == 2)
        let air = HardwareSample(temperatures:[],fanCount:0)
        precondition(!air.canBoost && air.fans.isEmpty && air.average == nil)
        var pair = hw
        pair.fanTargets = [1500,1600]
        pair.fanModes = [0,1]
        let single = HardwareSample(fans:[1320],fanCount:1)
        for profile in MenuReadout.Profile.allCases {
            let display = MenuReadout(profile)
            let held = MenuBarLayout(display,snapshot:Snapshot(),cpuLoad:nil)
            precondition(held.statusItemWidth <= 165)
            for speed in [0,9,10,99,100,999,1000,9999,10000,20000] {
                for load in [nil,0,9,10,99,100] {
                    var sample = Snapshot(load:load)
                    sample.cooling = CoolingStatus(hardware:HardwareSample(temperatures:[120],fans:[speed,speed],fanCount:2))
                    let layout = MenuBarLayout(display,snapshot:sample,cpuLoad:load)
                    precondition(held.frames == layout.frames && held.statusItemWidth == layout.statusItemWidth)
                }
            }
        }
        let suite = UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        prefs.set("CPU, GPU, temperature and fans",forKey:"menuReadout")
        precondition(MenuReadout.restore(prefs) == MenuReadout(.detailed))
        var custom = MenuReadout(.minimal)
        custom.toggle(.gpu)
        custom.toggle(.activity)
        precondition(custom.visible == [.activity])
        custom.toggle(.fans)
        custom.move(.fans,by:1)
        precondition(custom.visible == [.activity,.fans])
        prefs.set(try! JSONEncoder().encode(custom),forKey:"menuLayout")
        precondition(MenuReadout.restore(prefs) == custom)
        for indicator in MenuActivity.allCases {
            precondition(NSImage(systemSymbolName:indicator.symbol,accessibilityDescription:nil) != nil)
        }
        precondition(MenuReadout(.balanced).speeds([1250,1200]) == [1250])
        var state = Snapshot(targets:["a":50,"b":50],clients:["a"])
        precondition(MenuActivity(state) == .limited)
        state.gpuPauseMS = ["a":3]
        precondition(MenuActivity(state) == .pacing)
        state.cpuTargets = ["a":35]
        precondition(MenuActivity(state) == .partial)
        let mixedTip = MenuReadout.details(state)
        precondition(mixedTip.contains("1 of 2 limits confirmed"))
        precondition(mixedTip.contains("a · CPU target 35% · pause unconfirmed"))
        precondition(mixedTip.contains("a · GPU target 50% · 3.0 ms recent pause"))
        precondition(!mixedTip.contains("b · GPU"))
        for invalid in [Double.nan, .infinity, 0, -2] {
            state.cpuPauseMS = ["a":invalid]
            precondition(MenuActivity(state) == .partial)
        }
        state.cpuPauseMS = ["a":0.02]
        precondition(MenuActivity(state) == .pacing && MenuReadout.details(state).contains("<0.1 ms"))
        state.mode = .off
        precondition(MenuActivity(state) == .off && !MenuReadout.details(state).contains("recent pause"))
        state.mode = .auto
        state.cpuTargets = [:]
        state.targets["a"] = 100
        precondition(MenuActivity(state) == .competing)
        state.mode = .off
        precondition(MenuActivity(state) == .off)
        var info = Snapshot()
        info.cooling = CoolingStatus(hardware:pair)
        let tip = MenuReadout.details(info,cpuLoad:31)
        precondition(tip.contains("CPU load 31%"))
        precondition(tip.contains("Fan 1 · 1200 RPM · Automatic · Target 1500"))
        precondition(tip.contains("Fan 2 · 1250 RPM · Manual · Target 1600"))
        precondition(pair.owner(2) == nil && single.target(0) == nil)
        print("PASS menu readouts, measured RPM vs target, missing readings and per-fan modes")
        precondition(SensorReader.decode(0x42700000,type:0x666c7420,size:4) == 60)
        precondition(SensorReader.decode(0x003c,type:0x73703738,size:2) == 60)
        precondition(SensorReader.decode(0xa00f,type:0x66706532,size:2) == 1000)
        precondition(SensorReader.decode(1,type:0x75693820,size:1) == 1)
        precondition(SensorReader.decode(1,type:42,size:4) == nil)
        let legacy = try JSONDecoder().decode(Policy.self,from:Data("""
          {"mode":"Auto","apps":[{"id":"job","name":"Job","weight":100,"source":"client"}]}
          """.utf8))
        precondition(legacy.valid && legacy.thermal == nil && legacy.boost == nil)
        var p = legacy
        p.thermal = ThermalPolicy(profile:.custom,start:90,end:91)
        precondition(!p.valid)
        p.thermal = ThermalPolicy(profile:.custom,start:70,end:85)
        p.boost = BoostSettings(preset:.custom)
        let roundtrip = try JSONDecoder().decode(Policy.self,from:JSONEncoder().encode(p))
        precondition(roundtrip == p && p.valid)

        for profile in CoolingProfile.allCases {
            let thermal = ThermalPolicy(profile:profile)
            var last = 100
            for degree in 15...120 {
                let scale = thermal.temperatureScale(Double(degree))
                precondition(scale <= last && (1...100).contains(scale))
                last = scale
            }
        }
        var control = ThermalController()
        var policy = ThermalPolicy(profile:.custom)
        let a = control.update(policy,mode:.auto,pressure:.nominal,hardware:hw,now:1)
        policy.source = .hottest
        let b = control.update(policy,mode:.auto,pressure:.nominal,hardware:hw,now:2)
        precondition(a.scale == 73 && b.scale == 53)
        policy.profile = .automatic
        precondition(control.update(policy,mode:.auto,pressure:.serious,hardware:air,now:3).scale == 60)
        var hot = control.update(policy,mode:.auto,pressure:.critical,hardware:air,now:4)
        precondition(hot.scale == 25)
        precondition(control.update(policy,mode:.auto,pressure:.nominal,hardware:air,now:5).scale == 25)
        precondition(control.update(policy,mode:.auto,pressure:.nominal,hardware:air,now:14).scale == 25)
        precondition(control.update(policy,mode:.auto,pressure:.nominal,hardware:air,now:15).scale == 30)
        precondition(control.update(policy,mode:.off,pressure:.critical,hardware:hw,now:16).scale == 100)
        precondition(control.update(ThermalPolicy(),mode:.auto,pressure:.critical,hardware:hw,now:17).scale == 100)
        var workloads = Policy().apps
        workloads[1].protect = true
        var snap = Snapshot(targets:["comfyui":50,"omlx":100],clients:["comfyui","omlx"])
        ThermalController.apply(policy,status:&hot,apps:workloads,snapshot:&snap)
        precondition(snap.targets == ["comfyui":12,"omlx":100])
        policy.includeProtected = true
        snap.clients = ["omlx"]
        ThermalController.apply(policy,status:&hot,apps:workloads,snapshot:&snap)
        precondition(snap.targets == ["comfyui":12,"omlx":25])
        print("PASS telemetry, missing sensors, fanless pressure, recovery, protection and migration")

        var curve = BoostCurve()
        let cfg = BoostSettings()
        precondition(curve.sample(62,load:95,now:0,settings:cfg) == 0)
        precondition(curve.sample(62,load:95,now:5,settings:cfg) >= 40)
        precondition(curve.sample(62,load:95,now:16,settings:cfg) == 0)
        for preset in FanPreset.allCases {
            let profile = BoostSettings(preset:preset)
            var last = 0
            for t in 15...120 {
                let goal = profile.percent(temperature:Double(t),sustained:false)
                precondition(goal >= last && goal <= 100)
                last = goal
            }
        }
        pair.fanMinimums = [1000,1200]
        pair.fanMaximums = [3625,3600]
        precondition(pair.commonRPM == 1200...3600 && air.commonRPM == nil)
        precondition(pair.curveTargets(80) == [3100,3120])
        precondition(BoostSettings.parseRPM(" 3500 ",in:pair.commonRPM) == 3500)
        for invalid in ["", "-1", "1.0", "3,500", "1e3", "1199", "3601", "１２３４", "3500;exit"] {
            precondition(BoostSettings.parseRPM(invalid,in:pair.commonRPM) == nil)
        }
        var preset = BoostSettings()
        preset.fixedRPM = 3500
        preset.showCurve = false
        var saved = legacy
        saved.boost = preset
        let decoded = try JSONDecoder().decode(Policy.self,from:JSONEncoder().encode(saved))
        precondition(decoded.valid && decoded.boost?.fixedRPM == 3500 && decoded.boost?.showCurve == false)
        let direct = SimulatedFans()
        let fixed = FanGuard(direct)
        let hold = Int(BoostLink.hold)
        precondition(!fixed.apply(hold,fixedRPM:3601) && direct.writes == 0)
        precondition(!fixed.apply(85,fixedRPM:3500) && direct.writes == 0)
        precondition(fixed.apply(hold,fixedRPM:3500) && direct.targets == [3500,3500])
        precondition(fixed.apply(hold,fixedRPM:3500) && direct.writes == 4)
        precondition(fixed.restore() && direct.modes == [0,0])
        direct.targets = [3550,1400]
        precondition(fixed.apply(hold,fixedRPM:3500) && direct.targets == [3550,3500] && direct.modes == [0,1])
        precondition(fixed.restore() && direct.modes == [0,0] && direct.targets[0] == 3550)
        direct.targets = [3550,3560]
        precondition(fixed.apply(hold,fixedRPM:3500) && !fixed.controlling)
        print("PASS fixed RPM input, saved policy, exact requests and faster automatic fans")

        let delayed = SimulatedFans()
        // Count simulated sensor samples without depending on host scheduling jitter.
        var simulatedTime = 0.0
        let slow = FanGuard(delayed,clock:{ simulatedTime },waitForSample:{ simulatedTime += 0.025 })
        delayed.lagAfterWrite = 6
        precondition(slow.apply(64) && delayed.writes == 4 && delayed.staleReads == 0)
        precondition(abs(simulatedTime-0.15) < 0.00001)
        precondition(slow.restore() && delayed.modes == [0,0])
        delayed.lagAfterWrite = 100
        precondition(!slow.apply(64) && slow.failure == .targetUnconfirmed)
        precondition(delayed.modes == [0,0] && !slow.controlling)
        precondition(simulatedTime >= 0.60 && simulatedTime < 0.63)
        print("PASS delayed target reporting, bounded confirmation and rollback without repeated boost writes")

        let mock = SimulatedFans()
        let driver = FanGuard(mock)
        mock.modes[0] = 1
        precondition(!driver.apply(80) && mock.writes == 0)
        mock.modes[0] = 0
        mock.invalid = true
        precondition(!driver.apply(80) && mock.writes == 0)
        mock.invalid = false
        mock.failIndex = 1
        precondition(!driver.apply(80) && mock.modes == [0,0])
        mock.failIndex = nil
        precondition(driver.apply(50) && mock.targets == [2300,2300])
        precondition(driver.apply(100) && mock.targets == [3600,3600])
        mock.failRelease = 1
        precondition(driver.apply(40) && mock.modes == [0,0])
        precondition(driver.apply(60))
        mock.modes[0] = 0
        precondition(!driver.apply(65) && mock.modes == [0,0])
        precondition(!driver.apply(101) && !driver.apply(1))
        mock.targets = [3300,3400]
        precondition(driver.apply(60) && mock.modes == [0,0] && !driver.controlling)
        print("PASS simulated fan limits, load anticipation, conflicting controller and partial failure")

        let dir = "/private/tmp/gpucoord-" + UUID().uuidString
        let socketPath = dir + "/control"
        precondition(mkdir(dir,0o700) == 0)
        defer { unlink(socketPath); rmdir(dir) }
        let server = socket(AF_UNIX,SOCK_STREAM,0)
        let local = socket(AF_UNIX,SOCK_STREAM,0)
        precondition(BoostLink.endpoint(server,path:socketPath,bindServer:true))
        precondition(listen(server,1) == 0)
        precondition(BoostLink.endpoint(local,path:socketPath,bindServer:false))
        let accepted = accept(server,nil,nil)
        precondition(accepted >= 0 && BoostLink.peer(accepted,is:getuid()) && BoostLink.peer(local,is:getuid()))
        precondition(!BoostLink.peer(accepted,is:uid_t.max))
        precondition(BoostLink.send(80,local))
        var received:UInt8 = 0
        precondition(recv(accepted,&received,1,MSG_DONTWAIT) == 1 && received == 80)
        close(local); close(accepted); close(server)
        print("PASS private session socket, peer credentials, local heartbeat")

        for scenario in ["hold-stop","hold-timeout","hold-pressure","hold-invalid"] {
            var pair:[Int32] = [-1,-1]
            precondition(socketpair(AF_UNIX,SOCK_STREAM,0,&pair) == 0)
            let peer = pair[0], worker = pair[1]
            let fan = SimulatedFans()
            let complete = DispatchSemaphore(value:0)
            DispatchQueue.global().async {
                var ticks = 0
                _ = serveBoost(worker,device:fan,timeout:1.2,maxAge:0.04,fixedRPM:3500) {
                    ticks += 1
                    return ticks > 2 && scenario == "hold-pressure" ? .thermalStop : nil
                }
                close(worker)
                complete.signal()
            }
            var response:UInt8 = 0
            for _ in 0..<2 {
                precondition(BoostLink.send(BoostLink.hold,peer))
                precondition(recv(peer,&response,1,0) == 1 && response == BoostReply.active.rawValue)
                usleep(80_000) // past the curve deadline, well within the heartbeat
            }
            if scenario == "hold-stop" { _ = BoostLink.send(BoostLink.stop,peer) }
            if scenario == "hold-invalid" { _ = BoostLink.send(80,peer) }
            if scenario == "hold-pressure" { _ = BoostLink.send(BoostLink.hold,peer) }
            let expected:BoostReply = scenario == "hold-pressure" ? .thermalStop : scenario == "hold-invalid" ? .refused : .released
            precondition(complete.wait(timeout:.now()+5) == .success)
            precondition(recv(peer,&response,1,0) == 1 && response == expected.rawValue)
            precondition(fan.modes == [0,0] && fan.writes == 6)
            close(peer)
        }
        print("PASS fixed session outlasts curve limit and hands back on Stop, timeout, pressure and invalid command")

        for scenario in ["stop","quit","timeout","expired","pressure","bad-request","sensor-loss"] {
            var fds:[Int32] = [-1,-1]
            precondition(socketpair(AF_UNIX,SOCK_STREAM,0,&fds) == 0)
            let peer = fds[0], worker = fds[1]
            let fan = SimulatedFans()
            let complete = DispatchSemaphore(value:0)
            var noSig:Int32 = 1
            setsockopt(worker,SOL_SOCKET,SO_NOSIGPIPE,&noSig,4)
            DispatchQueue.global().async {
                var ticks = 0
                _ = serveBoost(worker,device:fan,timeout:0.4,maxAge:scenario=="expired" ? 0.2 : 10) {
                    ticks += 1
                    if scenario == "sensor-loss" && ticks > 1 { return .sensorStop }
                    return scenario == "pressure" && ticks > 1 ? .thermalStop : nil
                }
                close(worker)
                complete.signal()
            }
            precondition(BoostLink.send(80,peer))
            var response:UInt8 = 0
            precondition(recv(peer,&response,1,0) == 1 && response == BoostReply.active.rawValue)
            switch scenario {
            case "stop": _ = BoostLink.send(BoostLink.stop,peer); shutdown(peer,SHUT_WR)
            case "quit": close(peer)
            case "timeout": break
            case "expired": usleep(250000); _ = BoostLink.send(80,peer)
            case "bad-request": _ = BoostLink.send(254,peer)
            default: _ = BoostLink.send(80,peer)
            }
            precondition(complete.wait(timeout:.now()+3) == .success)
            if scenario == "pressure" || scenario == "sensor-loss" {
                let expected:BoostReply = scenario == "pressure" ? .thermalStop : .sensorStop
                precondition(recv(peer,&response,1,0) == 1 && response == expected.rawValue)
            }
            if scenario != "quit" { close(peer) }
            precondition(fan.modes == [0,0],scenario)
        }
        print("PASS automatic handback on stop, UI exit, heartbeat timeout, session expiry, pressure, invalid request and sensor loss")
    }
}
