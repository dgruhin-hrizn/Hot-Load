import AppKit
import SwiftUI
import Foundation

// The state directory and all new snapshots are private to this user.
umask(0o077)
let args = Array(CommandLine.arguments.dropFirst())
let preview = args.first == "--preview"
let headless = args.first == "--serve"
if preview && args.count < 2 { exit(2) }
let store:Store = {
    if preview { return Store(root:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) }
    if headless && args.count == 3 && ["--test-directory","--lab"].contains(args[1]) { return Store(root:URL(fileURLWithPath:args[2])) }
    return Store.standard
}()

func runLoop(_ action:@escaping ()->Void) {
    let timer = Timer(timeInterval:0.125,repeats:true) { _ in action() }
    timer.tolerance = 0.018
    RunLoop.main.add(timer,forMode:.common)
    action()
}

final class AppDelegate:NSObject, NSApplicationDelegate, NSPopoverDelegate {
    var dashboard:NSWindow?
    var item:NSStatusItem!
    private var menuFan: MenuFan?
    private var menuLayout: MenuBarLayout?
    private var menuIcon: NSImage?
    private var panelOpen = false
    let popover = NSPopover()
    var controller:Controller!
    var host:NSHostingController<Panel>!
    var activity:NSObjectProtocol?
    func applicationDidFinishLaunching(_ notification:Notification) {
        do { controller = try Controller(store) }
        catch { NSAlert(error:error).runModal(); NSApp.terminate(nil); return }
        controller.openDashboard = { [weak self] in self?.showDashboard() }
        host = NSHostingController(rootView:Panel(model:controller))
        host.sizingOptions = [.preferredContentSize]
        host.view.appearance = NSAppearance(named:.darkAqua)
        popover.contentViewController = host
        popover.delegate = self
        popover.behavior = .transient
        popover.appearance = NSAppearance(named:.darkAqua)
        item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(toggle)
            button.imagePosition = .imageOnly
            if !preview {
                menuFan = MenuFan { [weak self] image in
                    self?.menuIcon = image
                    self?.renderMenuBar()
                }
            }
            button.toolTip = "Hot Load"
        }
        if preview {
            controller.engine.offline = true
            controller.mainTab = args.contains("--overview") || args.contains("--idle") ? .overview : .workloads
            controller.snap = Snapshot(targets:["omlx":50,"comfyui":50],clients:["comfyui"],
                status:["comfyui":"Pacing connected","omlx":"Generating · observed"],load:82)
            for i in 0..<60 { let wave = 17.0 * sin(Double(i)/3.0); controller.history.append(56 + Int(wave) + (i%7)*3) }
            controller.history[59] = 82
            controller.policy.mode = .adaptive
            controller.policy.apps[1].goal = 100
            controller.policy.add(Workload(id:"llama",name:"llama.cpp",weight:1,source:.client,adapter:"llama",port:8080))
            controller.snap.targets = ["comfyui":40,"omlx":60]
            controller.snap.rates = ["omlx":87.3]
            let end = Date()
            controller.lastPoint = end
            controller.cpuHistory = controller.history.map { $0 / 2 }
            for i in 0..<48 {
                let time = end.addingTimeInterval(Double(i-47)*10)
                let sharing = i >= 16 && i < 36
                controller.measurements.append(.init(time:time,app:"omlx",value:(sharing ? 88 : 150) + 5*sin(Double(i)),metric:"tok/s",competing:sharing,
                    soloReference:args.contains("--learning") && i >= 19 ? 150 : nil))
                if i % 4 == 0 { controller.measurements.append(.init(time:time,app:"comfyui",value:(sharing ? 16 : 9)+sin(Double(i)),metric:"s/step",competing:sharing)) }
            }
            controller.transitions = [.init(time:end.addingTimeInterval(-310),shared:true),.init(time:end.addingTimeInterval(-120),shared:false)]
            controller.snap.detected = ["llama","ollama"]
            controller.snap.status["llama"] = "Idle · observed"
            var hw = HardwareSample(temperatures:[68,72,76,78],fans:[1480,1490],fanCount:2)
            if args.contains("--wide") {
                hw = HardwareSample(temperatures:[100.4,101.2,103,107.5],fans:[9999,10000],fanCount:2)
            } else if args.contains("--narrow") {
                hw = HardwareSample(temperatures:[52,61],fans:[998,999],fanCount:2)
            }
            hw.canBoost = true
            hw.fanModes = [0,0]
            hw.fanMinimums = [1000,1000]
            hw.fanMaximums = [3625,3625]
            hw.fanTargets = args.contains("--wide") ? [10000,10000] : [1500,1500]
            if args.contains("--fanless") { hw = HardwareSample(fanCount:0) }
            controller.snap.cooling = CoolingStatus(pressure:.nominal,hardware:hw)
            if args.contains("--thermal") || args.contains("--fans") {
                controller.mainTab = args.contains("--fans") ? .fans : .workloads
                controller.thermalOpen = !args.contains("--fans")
                controller.policy.thermal = ThermalPolicy(profile:.custom)
                controller.policy.boost = BoostSettings(preset:.custom)
                controller.snap.cooling?.scale = 88
                controller.snap.cooling?.reason = "GPU average"
            }
            if args.contains("--preset") {
                controller.policy.thermal = ThermalPolicy(profile:.monitor)
                controller.policy.boost = BoostSettings(preset:.balanced)
            }
            if args.contains("--fans") {
                controller.policy.boost?.preferCurve = !args.contains("--rpm")
                if args.contains("--rpm") { controller.policy.boost?.fixedRPM = 3500 }
            }
            if args.contains("--cpu") {
                controller.cpuPage = true
                controller.cpuHistory = controller.history.map { $0/2 }
                controller.policy.set("comfyui",60,cpu:true)
                controller.policy.apps[0].cpuMax = 55
                controller.snap.cpuTargets = ["comfyui":55,"omlx":45]
            }
            if args.contains("--idle") {
                controller.snap.targets = [:]
                controller.snap.clients = []
                controller.snap.status = ["comfyui":"Adapter ready","omlx":"Waiting for adapter"]
                controller.measurements = []
                controller.transitions = []
            }
            if args.contains("--settings") { controller.settingsOpen = true }
            if args.contains("--add") { controller.adding = true }
            if args.contains("--catalog") { controller.catalog = true; controller.scanLibrary = true }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.35) { self.capture() }
            return
        }
        activity = ProcessInfo.processInfo.beginActivity(options:[.userInitiatedAllowingIdleSystemSleep],reason:"Update active GPU client budgets")
        controller.onTick = { [weak self] snap in
            guard let self, !self.panelOpen, let button = self.item.button else { return }
            let display = self.controller.readout
            let layout = MenuBarLayout(display,snapshot:snap,cpuLoad:self.controller.cpuLoad)
            if self.menuLayout != layout {
                if self.menuLayout?.size != layout.size { self.item.length = layout.statusItemWidth }
                self.menuLayout = layout
                self.renderMenuBar()
            }
            let tip = MenuReadout.details(snap,cpuLoad:self.controller.cpuLoad)
            self.menuFan?.update(rpm:display.showsFans ? layout.speeds.max() : nil, enabled:self.controller.animateFan)
            if button.toolTip != tip {
                button.toolTip = tip
                button.setAccessibilityLabel(tip.replacingOccurrences(of:"\n",with:", "))
            }
        }
        runLoop { [weak self] in self?.controller.refresh() }
        Updates.shared.check()
        Timer.scheduledTimer(withTimeInterval:3600,repeats:true) { _ in Task { @MainActor in Updates.shared.check() } }
        if args.contains("--dashboard") { showDashboard() }
    }
    private func renderMenuBar() {
        guard let layout = menuLayout, let icon = menuIcon else { return }
        item.button?.image = layout.image(icon:icon)
    }

    func capture() {
        let page = DashboardPage.allCases.first { args.contains("--dashboard-" + $0.rawValue.lowercased()) }
        controller.dashboardPage = page ?? .overview
        if page == .activity {
            let end = Date()
            for i in 0...300 {
                let time = end.addingTimeInterval(Double(i-300))
                let shared = (55...140).contains(i) || i >= 204
                let wave = sin(Double(i)*0.14)
                let pulse = sin(Double(i)*0.51)
                var snap = Snapshot(mode:.adaptive,targets:["comfyui":100],clients:["comfyui"])
                snap.load = Int((shared ? 92 : 78) + 5*wave + 3*pulse)
                var heat = CoolingStatus()
                heat.hardware = HardwareSample(temperatures:[68 + 6*wave + Double(i)/40],fans:[1450 + Int(180*wave)+i],fanCount:1)
                snap.cooling = heat
                if shared {
                    snap.targets = ["comfyui":40,"omlx":60]
                    snap.rates = ["omlx":115 + 9*wave + 4*pulse]
                    snap.references = ["omlx":156]
                    if i % 4 != 1 { snap.gpuPauseMS = ["comfyui":12.5] }
                }
                controller.timeline.observe(snap,policy:controller.policy,at:time)
                let step = ActivityTimeline.Step(seconds:(shared ? 11 : 6)+wave,estimated:false)
                controller.timeline.sample(snap,cpu:Int(36 + 9*wave + 7*pulse),steps:i%10 == 0 ? ["comfyui":step] : [:],at:time)
            }
        }
        if page == .performance {
            controller.memorySamples = [MemoryReading()]
            if args.contains("--learning") {
                controller.snap.references = ["omlx":150]
                controller.snap.learning = ["omlx":.below(120)]
            }
        }
        if page == .diagnostics && args.contains("--connections") {
            controller.snap.detected = []
            controller.snap.status["llama"] = "Waiting on port 8080"
            controller.snap.gpuPauseMS = ["comfyui":12]
            controller.policy.apps[1].source = .generation
            controller.reports["llama"] = ProbeFailure.http(404).report("127.0.0.1:8080/metrics",kind:.llama)
            controller.reports["comfyui"] = .local(controller.policy.apps[0],snapshot:controller.snap,hint:"")
        }
        if page == .diagnostics && args.contains("--results") {
            let start = Date()
            controller.pacingCheck.begin(seconds:15,now:start)
            for i in 0...60 {
                var snap = Snapshot(targets:["comfyui":100],clients:["comfyui"])
                if (10..<32).contains(i) || (40..<52).contains(i) {
                    snap.targets = ["comfyui":40,"omlx":60]
                    if (13..<32).contains(i) { snap.gpuPauseMS = ["comfyui":12.5] }
                }
                controller.pacingCheck.record(snap,policy:controller.policy,now:start.addingTimeInterval(Double(i)/4))
            }
        }
        let card = NSHostingView(rootView:Dashboard(model:controller))
        let view:NSView
        if args.contains("--setup") {
            controller.snap = Snapshot()
            let id = args.contains("--configured") ? "comfyui" : "ollama"
            if args.contains("--results") {
                controller.snap = Snapshot(targets:[id:40],cpuTargets:[id:65],clients:[id],gpuPauseMS:[id:12.5])
            }
            controller.installations[id] = Installation(state:.open,url:store.root)
            view = NSHostingView(rootView:SetupAssistant(model:controller))
        } else {
            view = page == nil ? host.view : card
        }
        let size = page == nil || args.contains("--setup") ? view.fittingSize : NSSize(width:1150,height:745)
        let window = NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.borderless],backing:.buffered,defer:false)
        window.contentView = view
        window.appearance = NSAppearance(named:.darkAqua)
        view.frame = NSRect(origin:.zero,size:size)
        view.layoutSubtreeIfNeeded()
        if let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) {
            view.cacheDisplay(in:view.bounds,to:rep)
            try? rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:args[1]))
        }
        try? FileManager.default.removeItem(at:store.root)
        NSApp.terminate(nil)
    }
    func applicationWillTerminate(_ notification:Notification) {
        if !preview, let controller {
            if controller.keepHistory { try? controller.archive.flush(store,at:Date(),force:true) }
            Updates.shared.finish(controller)
        }
        controller?.boost.stop()
    }
    func popoverDidClose(_ notification: Notification) {
        controller.scanLibrary = false
        panelOpen = false
        controller.onTick?(controller.snap)
    }
    @objc func toggle() {
        if popover.isShown { popover.performClose(nil) }
        else if let button = item.button {
            // Keep the anchor fixed while any controls, editors or menus are in use.
            // Only the status item pauses. Sensor reads, pacing and the watchdog continue.
            panelOpen = true
            menuFan?.pause()
            NSApp.activate(ignoringOtherApps:true)
            popover.contentSize = host.view.fittingSize
            popover.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
            if !popover.isShown { panelOpen = false; controller.onTick?(controller.snap) }
            popover.contentViewController?.view.window?.makeKey()
        }
    }
    func applicationShouldHandleReopen(_ sender:NSApplication, hasVisibleWindows flag:Bool)->Bool {
        if !popover.isShown { toggle() }
        return true
    }
}

if headless {
    guard args.count == 1 || (args.count == 3 && ["--test-directory","--lab"].contains(args[1]) && args[2].hasPrefix("/")) else {
        fputs("Usage: --serve [--test-directory ABSOLUTE_PATH | --lab ABSOLUTE_PATH]\n",stderr)
        exit(2)
    }
    do {
        let engine = try Engine(store)
        engine.offline = args.contains("--test-directory")
        engine.lab = args.contains("--lab")
        var p = try store.policy()
        var automation = Automation()
        if args.count == 1 { automation.rules = store.read("rules.json",[Rule].self) ?? [] }
        var snapshot = Snapshot()
        runLoop {
            if let next = try? store.policy() { p = next }
            do { snapshot = try engine.tick(automation.resolve(p,snapshot:snapshot,now:Date())) } catch { fputs("Snapshot failed\n",stderr) }
        }
        RunLoop.main.run()
    } catch { fputs("\(error.localizedDescription)\n",stderr); exit(1) }
} else {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    application.delegate = delegate
    application.run()
}
