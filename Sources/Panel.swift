import SwiftUI
import AppKit
import UniformTypeIdentifiers

let mint = Color(red:0.34,green:0.90,blue:0.78)
let muted = Color(white:0.71)
let palette: [Color] = [Color(red:0.42,green:0.66,blue:1), mint, .orange, .pink, .purple, .yellow, .cyan, .indigo, .green, .red, .brown, .gray]

enum MainTab: String, CaseIterable {
    case overview = "Overview", workloads = "Workloads", fans = "Fans"
}

final class Controller: ObservableObject {
    @Published var setupOpen = false
    @Published var dashboardPage = DashboardPage.overview
    var openDashboard: (() -> Void)?
    @Published var previewCompetition = false
    @Published var draft = Rule()
    var automation = Automation()
    let store: Store
    let engine: Engine
    @Published var policy: Policy {
        didSet {
            for app in oldValue.apps {
                let new = policy.apps.first { $0.id == app.id }
                if new?.port != app.port || new?.source != app.source || new?.adapter != app.adapter || new?.bundleID != app.bundleID {
                    clearConnectionTest(app.id)
                }
            }
        }
    }
    let connectionProbe = LocalProbe()
    @Published var reports = [String:ConnectionReport]()
    @Published var testing = [String:Task<Void,Never>]()
    @Published var snap = Snapshot()
    var timeline = ActivityTimeline()
    @Published var pacingCheck = PacingCheck()
    @Published var checkSeconds = 15
    private var usage = CPUUsage()
    private(set) var cpuLoad: Int?
    @Published var cpuHistory: [Int] = []
    @Published var history: [Int] = []
    @Published var message = ""
    @Published var cpuPage = false
    @Published var historyExpanded = false
    @Published var focusApp: String?
    @Published var adding = false
    @Published var includedAppsOpen = false
    @Published var installations = [String:Installation]()
    @Published var relays = [String:RelaySession]()
    @Published var relayURLs = [String:String]()
    @Published var checks = [String:String]()
    @Published var catalog = false
    @Published var scanLibrary = false {
        didSet { engine.discovery.scanning = scanLibrary && catalog }
    }
    @Published var thermalOpen = false
    @Published var settingsOpen = false
    @Published var rpmDraft: String?
    @Published var draggedMetric: MenuReadout.Metric?
    @Published var dragOffset: CGFloat = 0
    @Published var readout = MenuReadout.restore() {
        didSet {
            if !CommandLine.arguments.contains("--preview") {
                UserDefaults.standard.set(try? JSONEncoder().encode(readout),forKey:"menuLayout")
            }
            onTick?(snap)
        }
    }
    @Published var animateFan = UserDefaults.standard.object(forKey:"animateMenuFan") as? Bool ?? true {
        didSet {
            if !CommandLine.arguments.contains("--preview") {
                UserDefaults.standard.set(animateFan,forKey:"animateMenuFan")
            }
            onTick?(snap)
        }
    }
    @Published var mainTab = MainTab(rawValue:UserDefaults.standard.string(forKey:"mainTab") ?? "") ?? .overview {
        didSet {
            adding = false
            focusApp = nil
            thermalOpen = false
            includedAppsOpen = false
            catalog = false
            scanLibrary = false
            if !CommandLine.arguments.contains("--preview") { UserDefaults.standard.set(mainTab.rawValue,forKey:"mainTab") }
        }
    }
    let boost = BoostSession(simulation:CommandLine.arguments.contains("--preview"))
    @Published var name = ""
    @Published var source = Source.client
    @Published var bundleID: String?
    var base: [Workload]?
    var policyChecked = Date.distantPast
    var renderLog = RenderLog()
    var sessionSamples = SessionSamples()
    var wasSharing: Bool?
    var memorySamples = [MemoryReading]()
    var dashboardVisible = false
    var processReadings = [ProcessSample]()
    var archive = ActivityArchive()
    @Published var keepHistory = false
    var measurements = [SessionPoint]()
    var transitions = [SharingChange]()
    var lastPoint = Date.distantPast
    var onTick: ((Snapshot) -> Void)?
    init(_ store: Store) throws {
        self.store = store
        engine = try Engine(store)
        automation.rules = store.read("rules.json",[Rule].self) ?? []
        renderLog.path = UserDefaults.standard.string(forKey:"renderLog") ?? ""
        policy = try store.policy()
        if let saved = store.read(ActivityArchive.file,[ActivityMinute].self) {
            keepHistory = true
            archive.minutes = Array(saved.suffix(10080))
            archive.prune(Date())
        }
    }
    func update(_ change: (inout Policy)->Void) {
        var next = policy
        change(&next)
        guard next.valid else { message = "Invalid allocation"; return }
        do {
            try store.write(next,"policy.json")
            policy = next
            message = ""
            refresh()
        } catch { message = error.localizedDescription }
    }
    func editMax(_ app:Workload, cpu:Bool) {
        let dialog = NSAlert()
        dialog.messageText = app.name + (cpu ? " · CPU maximum" : " · GPU maximum")
        dialog.informativeText = "Enter 1–100% of worker time. This limit applies even when working alone. Clear it for full speed when idle. Requires a connected worker."
        let field = NSTextField(frame:NSRect(x:0,y:0,width:230,height:24))
        field.placeholderString = "No limit"
        field.stringValue = (cpu ? app.cpuMax : app.gpuMax).map(String.init) ?? ""
        dialog.accessoryView = field
        dialog.window.initialFirstResponder = field
        dialog.addButton(withTitle:"Save")
        dialog.addButton(withTitle:"Cancel")
        dialog.addButton(withTitle:"Clear limit")
        while true {
            let choice = dialog.runModal()
            guard choice == .alertFirstButtonReturn || choice == .alertThirdButtonReturn else { return }
            let raw = field.stringValue.trimmingCharacters(in:.whitespaces)
            guard let value = choice == .alertThirdButtonReturn || raw.isEmpty ? 100 : Int(raw),
                  (1...100).contains(value) else {
                dialog.informativeText = "Use a whole number from 1 to 100, or clear the limit."
                continue
            }
            update { p in
                guard let i = p.apps.firstIndex(where: { $0.id == app.id }) else { return }
                if cpu { p.apps[i].cpuMax = value == 100 ? nil : value }
                else { p.apps[i].gpuMax = value == 100 ? nil : value }
            }
            return
        }
    }
    func refresh() {
        do {
            if base == nil && Date().timeIntervalSince(policyChecked) > 0.25 {
                policyChecked = Date()
                if let saved = store.read("policy.json", Policy.self), saved.valid,
                   saved != policy && saved.apps.map(\.id) == policy.apps.map(\.id) {
                    policy = saved
                }
            }
            for (id,session) in relays where !policy.apps.contains(where:{ $0.id == id && $0.port == session.port }) { disconnect(id) }
            let effective = automation.resolve(policy,snapshot:snap,now:Date())
            let now = try engine.tick(effective)
            let sampledAt = Date()
            if sampledAt < lastPoint {
                measurements.removeAll()
                transitions.removeAll()
                wasSharing = nil
            }
            sessionSamples.observe(now,rateStamps:engine.observedRateStamps,at:sampledAt)
            timeline.observe(now,policy:effective,at:sampledAt)
            renderLog.observeTarget(now,at:sampledAt)
            if pacingCheck.running { pacingCheck.record(now,policy:effective) }
            boost.tick(now,policy:thermal,settings:fanSettings)
            let snapshotChanged = now != snap
            if snapshotChanged { snap = now }
            let previousCPU = cpuLoad
            if sampledAt < lastPoint || sampledAt.timeIntervalSince(lastPoint) >= 1 {
                cpuLoad = usage.sample()
                if let load = cpuLoad { cpuHistory = Array((cpuHistory + [load]).suffix(60)) }
                if let load = now.load {
                    history = Array((history + [load]).suffix(60))
                }
                lastPoint = sampledAt
                let fresh = recordSession(now,at:lastPoint)
                var steps = [String:ActivityTimeline.Step]()
                var chart = now
                chart.rates.removeAll()
                for point in fresh where point.time >= (timeline.started ?? sampledAt) {
                    if point.metric == "tok/s" {
                        chart.rates[point.app] = point.value
                    } else {
                        steps[point.app] = .init(seconds:point.value,estimated:point.metric == "s/it")
                    }
                }
                timeline.sample(chart,cpu:cpuLoad,steps:steps,at:sampledAt)
                sampleMemory()
                logActivity(at:lastPoint)
                objectWillChange.send()
            }
            if snapshotChanged || cpuLoad != previousCPU { onTick?(snap) }
        } catch {
            timeline.interrupt()
            renderLog.observeTarget(nil,at:Date())
            if pacingCheck.running { pacingCheck.record(nil,policy:policy) }
            message = error.localizedDescription
        }
    }
    func chooseIncludedApp() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.applicationBundle]
        picker.directoryURL = URL(fileURLWithPath:"/Applications")
        picker.allowsMultipleSelection = true
        picker.prompt = "Include"
        guard picker.runModal() == .OK else { return }
        var skipped = [String]()
        update { policy in
            for url in picker.urls {
                let name = url.deletingPathExtension().lastPathComponent
                guard let bundle = Bundle(url:url)?.bundleIdentifier, Workload.validBundleID(bundle),
                      bundle != Bundle.main.bundleIdentifier else {
                    skipped.append(name)
                    continue
                }
                if let index = policy.apps.firstIndex(where: { $0.bundleID == bundle }) {
                    policy.apps[index].includeOnLaunch = true
                    continue
                }
                guard policy.apps.count < 12 else { skipped.append(name); continue }
                let label = String(name.prefix(80))
                let slug = name.lowercased().replacingOccurrences(of:"[^a-z0-9]+",with:"-",options:.regularExpression)
                    .trimmingCharacters(in:CharacterSet(charactersIn:"-"))
                let base = String((slug.first?.isLetter == true ? slug : "app-" + slug).prefix(42))
                var id = base
                var suffix = 2
                while policy.apps.contains(where:{ $0.id == id }) {
                    id = base + "-" + String(suffix)
                    suffix += 1
                }
                policy.add(Workload(id:id, name:label, weight:1, source:.client,
                                    bundleID:bundle, includeOnLaunch:true))
            }
        }
        if message.isEmpty && !skipped.isEmpty { message = "Couldn’t include " + skipped.joined(separator:", ") + "." }
    }
    func add(_ name:String, _ source: Source, bundleID:String? = nil) -> Bool {
        let label = String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(40))
        let slug = label.lowercased().replacingOccurrences(of:"[^a-z0-9]+",with:"-",options:.regularExpression)
            .trimmingCharacters(in:CharacterSet(charactersIn:"-"))
        let id = slug.first?.isLetter == true ? slug : "app-" + slug
        guard !label.isEmpty, !policy.apps.contains(where: { $0.id == id || (bundleID != nil && $0.bundleID == bundleID) }) else {
            message = "Choose a unique app name."; return false
        }
        update { $0.add(Workload(id:id, name:label, weight:1, source:source, bundleID:bundleID)) }
        return policy.apps.contains { $0.id == id }
    }
}

struct Sparkline: View {
    let values:[Int]
    var body: some View {
        Canvas { context, size in
            for y in [0.0, 0.5, 1.0] {
                var line = Path()
                line.move(to: .init(x:0,y:size.height*y))
                line.addLine(to:.init(x:size.width,y:size.height*y))
                context.stroke(line, with:.color(.white.opacity(0.12)),style:.init(lineWidth:0.6,dash:[3,3]))
            }
            guard !values.isEmpty else { return }
            var line = Path()
            let x0 = size.width * CGFloat(60-values.count)/59
            var end = CGPoint.zero
            for (i,value) in values.enumerated() {
                end = CGPoint(x:x0 + size.width*CGFloat(i)/59,y:size.height*(1-Double(value)/100))
                if i == 0 { line.move(to:end) } else { line.addLine(to:end) }
            }
            var fill = line
            fill.addLine(to:.init(x:size.width,y:size.height))
            fill.addLine(to:.init(x:x0,y:size.height)); fill.closeSubpath()
            context.fill(fill,with:.linearGradient(Gradient(colors:[mint.opacity(0.28), mint.opacity(0.01)]), startPoint:.zero,endPoint:.init(x:0,y:size.height)))
            context.stroke(line,with:.color(mint),lineWidth:1.8)
            context.fill(Path(ellipseIn:CGRect(x:end.x-3,y:end.y-3,width:6,height:6)),with:.color(mint))
        }
    }
}

struct AppRow: View {
    @ObservedObject var model: Controller
    let app: Workload
    let color: Color

    var body: some View {
        let cpu = model.cpuPage
        let weight = app.share(cpu)
        let cap = app.ceiling(cpu)
        let participating = cpu ? model.snap.cpuTargets[app.id] != nil : model.snap.clients.contains(app.id)
        let active = (cpu ? model.snap.cpuTargets : model.snap.targets)[app.id]
        VStack(spacing:5) {
            HStack(spacing:8) {
                RoundedRectangle(cornerRadius:3).fill(color).frame(width:10,height:10)
                Text(app.name).font(.system(size:14,weight:.semibold)).lineLimit(1)
                Spacer()
                Text(model.budgetLabel(app,cpu:cpu))
                    .font(.system(size:12,weight:.semibold)).foregroundColor(participating ? mint : muted)
                    .help("The current target can change as jobs start or finish. A reservation signals demand to other workers.")
                Menu {
                    Button("Copy app ID  ·  " + app.id) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(app.id,forType:.string)
                    }
                    Menu("Autopilot role") {
                        ForEach(WorkKind.allCases,id:\.self) { kind in
                            Button {
                                model.update { p in
                                    if let i = p.apps.firstIndex(where:{$0.id == app.id}) {
                                        p.apps[i].kind = kind == .automatic ? nil : kind
                                    }
                                }
                            } label: {
                                if (app.kind ?? .automatic) == kind { Label(kind.rawValue,systemImage:"checkmark") }
                                else { Text(kind.rawValue) }
                            }
                        }
                    }
                    Button("Favor this app · 75%") { model.update { $0.set(app.id,75,cpu:cpu) } }
                    if cpu {
                        Button("Copy CPU launch command") {
                            let path = Bundle.main.resourceURL!.appendingPathComponent("Adapters/gpucoord.py").path
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("python3 -B " + ("'" + path.replacingOccurrences(of:"'",with:"'\\''") + "'") + " --cpu " + app.id + " -- ",forType:.string)
                        }
                    } else {
                        if app.bundleID != nil && app.includedBundle == nil {
                            Button(app.source == .frontmost ? "Request while open" : "Request while frontmost") {
                                model.update { p in
                                    if let i = p.apps.firstIndex(where: { $0.id == app.id }) {
                                        p.apps[i].source = app.source == .frontmost ? .running : .frontmost
                                    }
                                }
                            }
                        }
                        Divider()
                        if app.id == "omlx" {
                            Button(app.source == .generation ? "Stop observing oMLX" : "Observe oMLX activity…") {
                                model.toggleObservation(app)
                            }
                        }
                        Button(app.protect == true ? "Allow pacing" : "Keep at full speed") {
                            model.update { p in
                                if let i = p.apps.firstIndex(where:{ $0.id == app.id }) {
                                    p.apps[i].protect = app.protect != true
                                }
                            }
                        }
                        Button("Set token goal…") { model.editNumber(app,port:false) }
                        if app.port != nil {
                            Button("Change local port…") { model.editNumber(app,port:true) }
                            Button("Copy relay command") { model.copyRelay(app) }
                        }
                    }
                    if model.policy.apps.count > 1 {
                        Button("Remove app",role:.destructive) { model.update { $0.remove(app.id) } }
                    }
                } label: { Image(systemName:"ellipsis.circle").foregroundColor(muted) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Options for " + app.name)
                    .help("Copy the workload ID or configure this resource. CPU launch commands are for single-process batch jobs only.")
            }
            HStack(spacing:12) {
                Text("Saved priority").font(.callout).foregroundColor(muted)
                Slider(value:Binding(get:{ Double(weight) },set:{ value in
                    model.update { $0.set(app.id,Int(value.rounded()),cpu:cpu,baseline:model.base?.map(\.id) == model.policy.apps.map(\.id) ? model.base : nil) }
                }),in:1...Double(101-model.policy.apps.count),onEditingChanged:{ editing in
                    model.base = editing ? model.policy.apps : nil
                }).tint(color).accessibilityLabel(app.name + " priority")
                    .help("Drag to change this app’s priority. Other shares adjust to keep the total at 100%. Only connected workers can slow down.")
                Text("\(weight)%").font(.system(size:16,weight:.semibold,design:.rounded)).monospacedDigit().frame(width:47,alignment:.trailing)
                    .help("This is the configured priority. Auto may assign more when another app is idle.")
                Stepper("Adjust",onIncrement:{model.update { $0.set(app.id,weight+1,cpu:cpu) }},
                        onDecrement:{model.update { $0.set(app.id,weight-1,cpu:cpu) }}).labelsHidden().controlSize(.small)
                    .help("Raise or lower priority by one percentage point.")
            }
            HStack(spacing:6) {
                Circle().fill(participating ? mint : active != nil ? Color.orange : Color.gray).frame(width:6,height:6)
                Text(model.connection(app,cpu:cpu)).lineLimit(1).font(.caption).foregroundColor(muted)
                    .help("A connected worker holds an activity lease. Pause measured means the worker reported a completed wait in the last two seconds.")
                Spacer()
                Button(cap == 100 ? (participating ? "Set max…" : "Set future max…") : "Max \(cap)%") { model.editMax(app,cpu:cpu) }
                    .buttonStyle(.plain).font(.system(size:11,weight:.medium)).foregroundColor(cap == 100 ? mint : .orange)
                    .fixedSize().help("A maximum applies when the app has a connected worker, including when it runs alone.")
            }
            if active != nil {
                Text(model.explanation(app,cpu:cpu)).font(.callout)
                    .foregroundColor(muted).frame(maxWidth:.infinity,alignment:.leading)
            }
            if !cpu, let goal = app.goal {
                Button("Goal \(goal) tok/s · \(model.policy.mode == .adaptive ? "Adaptive" : "Inactive")") {
                    model.editNumber(app,port:false)
                }.buttonStyle(.link).font(.caption)
            }
            if !participating && (cpu || (model.snap.status[app.id] != "Adapter ready" && model.snap.status[app.id] != "Closed · watching for launch")) {
                DisclosureGroup(active == nil ? "How to connect" : "How to apply limits") {
                    VStack(alignment:.leading,spacing:6) {
                        Text(setup(cpu)).fixedSize(horizontal:false,vertical:true)
                        HStack {
                            if !cpu && app.id == "omlx" && app.source != .generation {
                                Button("Observe oMLX…") { model.toggleObservation(app) }
                            }
                            Button("Open setup guide") {
                                if let file = Bundle.main.url(forResource:"Guide",withExtension:"txt") { NSWorkspace.shared.open(file) }
                            }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.font(.callout).tint(mint)
            }
        }.surface()
    }

    func setup(_ cpu:Bool) -> String {
        if cpu { return "For a single-process batch job, use ••• → Copy CPU launch command. Paste it in Terminal and append your command. Desktop apps need a CPU adapter." }
        if app.id == "comfyui" { return "Enable the ComfyUI pacing plugin. Start a render to check the connection. The progress log only provides measurements." }
        if app.id == "omlx" { return "Observation lets other jobs yield during generation. To limit oMLX itself, use its native adapter." }
        if app.includedBundle != nil { return "Launch detection watches this app. Its developer must connect the CPU or GPU adapter to apply limits." }
        return "Connect a pacing adapter using the ID \(app.id). Use ••• to copy it. A launch or server signal alone only requests priority."

    }
}

struct Panel: View {
    @ObservedObject var model: Controller
    var about: String { model.policy.style.summary }
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:9) {
                if model.thermalOpen || model.settingsOpen || model.includedAppsOpen {
                    Button {
                        if model.settingsOpen { model.settingsOpen = false }
                        else if model.thermalOpen { model.thermalOpen = false }
                        else { model.includedAppsOpen = false; model.message = "" }
                    } label: {
                        Image(systemName:"chevron.left").font(.system(size:13,weight:.bold))
                            .frame(width:26,height:26).background(Circle().fill(.white.opacity(0.09)))
                    }.buttonStyle(.plain).accessibilityLabel("Back").keyboardShortcut(.cancelAction)
                    .help("Return to the previous page. An active fan session continues.")
                    Text(model.settingsOpen ? "Settings" : model.thermalOpen ? "Thermals" : "Include Apps").font(.system(size:18,weight:.semibold))
                } else {
                    Image(systemName:"waveform.path.ecg").font(.system(size:18,weight:.bold)).foregroundColor(mint)
                    Text("Hot Load").font(.system(size:17,weight:.semibold))
                    if model.mainTab == .overview {
                        Text(model.policy.style.rawValue)
                            .font(.callout).foregroundColor(muted)
                    }
                }
                Spacer()
                if !model.settingsOpen {
                    Button { model.openDashboard?() } label: {
                        Label("Dashboard",systemImage:"macwindow").font(.callout)
                    }.buttonStyle(.plain).help("Open the full dashboard and integration library.")
                    Button { model.settingsOpen = true } label: {
                        Image(systemName:"gearshape").font(.system(size:15)).frame(width:26,height:26)
                    }.buttonStyle(.plain).accessibilityLabel("Settings")
                        .help("Choose menu bar readings and animation, connect a progress log or open the integration guide.")
                }
            }.padding(.bottom,16)
            if !model.settingsOpen {
                HStack(spacing:4) {
                    ForEach(MainTab.allCases,id:\.self) { tab in
                        let selected = model.mainTab == tab
                        Button { model.mainTab = tab } label: {
                            Label(tab.rawValue,systemImage:tab == .overview ? "chart.bar.fill" : tab == .fans ? "fanblades" : "slider.horizontal.3")
                                .font(.system(size:13,weight:.semibold))
                                .frame(maxWidth:.infinity,minHeight:33)
                                .foregroundColor(selected ? mint : muted)
                                .background(selected ? mint.opacity(0.14) : Color.clear,in:RoundedRectangle(cornerRadius:8))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }.padding(3).background(.white.opacity(0.045),in:RoundedRectangle(cornerRadius:10)).padding(.bottom,14)
            }
            if model.settingsOpen {
                SettingsPanel(model:model)
            } else if model.mainTab == .fans || model.thermalOpen {
                ThermalPanel(model:model,boost:model.boost)
            } else if model.mainTab == .overview {
                ScrollView { OverviewPanel(model:model) }.frame(height:480)
            } else if model.includedAppsOpen {
                IncludedAppsPanel(model:model)
            } else if model.catalog {
                CatalogPanel(model:model)
            } else {
            HStack {
                Text("Sharing mode").font(.headline)
                if let rule = model.automation.current { Text(rule.preset.rawValue + " rule").foregroundColor(mint) }
                Spacer()
                SharingPicker(model:model).labelsHidden().frame(width:138)
            }
            Text(about).font(.callout).foregroundColor(muted).frame(maxWidth:.infinity,alignment:.leading)
                .fixedSize(horizontal:false,vertical:true).padding(.vertical,8)
            Divider()
            HStack {
                Picker("Resource",selection:$model.cpuPage) {
                    Text("GPU").tag(false)
                    Text("CPU").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:142)
                Spacer()
                Menu("Presets") {
                    Button("Split equally") { model.update { $0.balance(cpu:model.cpuPage) } }
                    ForEach(model.policy.apps) { app in
                        Button("Favor \(app.name) · 75%") { model.update { $0.set(app.id,75,cpu:model.cpuPage) } }
                    }
                }.fixedSize()
            }.padding(.vertical,10)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing:10) {
                        ForEach(Array(model.policy.apps.enumerated()),id:\.element.id) { i,item in
                            AppRow(model:model,app:item,color:palette[i]).id(item.id)
                        }
                    }.padding(.horizontal,2)
                }.frame(height:model.adding ? 200 : 308)
                .onAppear {
                    if let id = model.focusApp { proxy.scrollTo(id,anchor:.top) }
                }
            }
            if model.adding {
                VStack(spacing:8) {
                    HStack {
                        TextField("Workload name",text:$model.name).textFieldStyle(.roundedBorder)
                            .help("Enter a unique name for your script or adapter. You can copy its ID from the row menu after adding it.")
                        Button("Choose .app…") {
                            let picker = NSOpenPanel()
                            picker.allowedContentTypes = [.applicationBundle]
                            picker.directoryURL = URL(fileURLWithPath:"/Applications")
                            picker.allowsMultipleSelection = false
                            if picker.runModal() == .OK, let url = picker.url, let id = Bundle(url:url)?.bundleIdentifier {
                                model.name = url.deletingPathExtension().lastPathComponent
                                model.bundleID = id; model.source = .frontmost
                            }
                        }.help("Select a Mac app to request priority when it is frontmost or running. This does not install an adapter.")
                    }
                    HStack {
                        if model.bundleID != nil {
                            Picker("When",selection:$model.source) {
                                Text("Frontmost").tag(Source.frontmost)
                                Text("While open").tag(Source.running)
                            }.labelsHidden().frame(width:135)
                    .help("Frontmost requests priority while you use the app. While open keeps its request active in the background.")
                        } else { Text("SDK or command line").font(.caption).foregroundColor(muted) }
                        Spacer()
                        Button("Cancel") { model.adding = false; model.message = "" }
                        Button("Add") { if model.add(model.name,model.source,bundleID:model.bundleID) { model.adding = false } }
                            .disabled(model.name.trimmingCharacters(in:.whitespaces).isEmpty).buttonStyle(.borderedProminent)
                    .help("Add this workload and redistribute shares. You can adjust the split afterward.")
                    }
                }.padding(.top,10)
            } else {
                HStack {
                    Menu {
                        Button("Local AI server…") { model.showCatalog(true) }
                        Button("Watch installed Mac apps…") { model.includedAppsOpen = true }
                        Button("Script, adapter or app trigger…") {
                            model.name = ""
                            model.bundleID = nil
                            model.source = .client
                            model.adding = true
                        }.disabled(model.policy.apps.count >= 12)
                    } label: { Label("Add workload",systemImage:"plus") }.fixedSize()
                    Spacer()
                    Button("Thermal limits") { model.thermalOpen = true }.buttonStyle(.plain).foregroundColor(mint)
                        .help("Reduce GPU work in response to temperature or macOS thermal pressure.")
                }.padding(.top,12)
            }
            if !model.message.isEmpty { Text(model.message).font(.caption).foregroundColor(.orange).padding(.top,6) }
            Text("Priorities save automatically and total 100%. A maximum also applies when the app runs alone.")
                .font(.callout).foregroundColor(muted).fixedSize(horizontal:false,vertical:true).padding(.top,10)
            }
        }.padding(19).frame(width:432).background(Color(red:0.085,green:0.098,blue:0.13))
            .foregroundColor(.white).preferredColorScheme(.dark)
    }
}
