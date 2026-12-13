import AppKit
import SwiftUI

struct Installation {
    enum State:String {
        case open = "Open", installed = "Installed", cli = "CLI installed"
    }
    let state:State
    let url:URL
    var label:String { state.rawValue }
    static func find(_ id:String) -> Installation? {
        let names = ["blender":"Blender","omlx":"oMLX","ollama":"Ollama","lm-studio":"LM Studio","jan":"Jan",
                     "comfyui":"ComfyUI","draw-things":"Draw Things"]
        if let name = names[id] {
            for base in [URL(fileURLWithPath:"/Applications"),FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")] {
                let url = base.appendingPathComponent(name + ".app")
                if let bundle = Bundle(url:url), let identifier = bundle.bundleIdentifier {
                    let open = !NSRunningApplication.runningApplications(withBundleIdentifier:identifier).isEmpty
                    return Installation(state:open ? .open : .installed,url:url)
                }
            }
        }
        let tools = ["ffmpeg":"ffmpeg","handbrake":"HandBrakeCLI","llama":"llama-server","ollama":"ollama","whisper":"whisper-cli","mlx-lm":"mlx_lm.server","vllm":"vllm","strata":"strata"]
        if let tool = tools[id] {
            for base in ["/opt/homebrew/bin","/usr/local/bin"] {
                let url = URL(fileURLWithPath:base).appendingPathComponent(tool)
                if FileManager.default.isExecutableFile(atPath:url.path) { return Installation(state:.cli,url:url) }
            }
        }
        return nil
    }
}

extension Controller {
    func scanInstalled() {
        installations = Dictionary(uniqueKeysWithValues:engine.discovery.entries.compactMap { entry in
            Installation.find(entry.id).map { (entry.id,$0) }
        })
    }

    func clearConnectionTest(_ id:String) {
        testing.removeValue(forKey:id)?.cancel()
        reports[id] = nil
    }

    func testConnection(_ app:Workload) {
        let id = app.id
        guard !preview, policy.apps.contains(app) else { return }
        clearConnectionTest(id)
        let kind = EngineKind(rawValue:app.adapter ?? "")
        if app.source != .generation && (kind?.probePath == nil || app.port == nil) {
            let hint = engine.discovery.entries.first { $0.id == id }?.hint ?? "Start a job with the adapter enabled."
            reports[id] = ConnectionReport.local(app,snapshot:snap,hint:hint)
            return
        }
        let probe = connectionProbe
        testing[id] = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let report:ConnectionReport
            if app.source == .generation {
                report = await probe.omlx().1
            } else if let kind, let port = app.port {
                report = await probe.diagnose(kind,port:port)
            } else { return }
            guard !Task.isCancelled, let self else { return }
            self.testing[id] = nil
            self.reports[id] = report
        }
    }

    func copyRelay(_ app:Workload) {
        guard let port = app.port, let base = Bundle.main.resourceURL else { return }
        let path = base.appendingPathComponent("Adapters/relay.py").path.replacingOccurrences(of:"'",with:"'\\''")
        let listen = 19770 + (policy.apps.firstIndex(where:{$0.id == app.id}) ?? 0)
        let local = listen == port ? listen+100 : listen
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("python3 -B '\(path)' \(app.id) --upstream \(port) --listen \(local)",forType:.string)
        checks[app.id] = "Command copied. Run it in Terminal, then point your client at 127.0.0.1:\(local). Stop with Control-C."
    }
}

struct Connections: View {
    @ObservedObject var model:Controller
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("Find local engines").font(.title2.bold())
                Spacer()
                Button("Refresh") { model.scanInstalled() }
            }
            Text("Installed apps and command-line tools appear automatically. Add a trusted server to check its local port. Only workers with a pacing adapter can follow limits.")
                .foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
            ForEach(model.engine.discovery.entries) { entry in
                let app = model.policy.apps.first { $0.id == entry.id }
                VStack(alignment:.leading,spacing:8) {
                    HStack {
                        Text(entry.name).font(.headline)
                        if let installation = model.installations[entry.id] {
                            Button(installation.label) { NSWorkspace.shared.activateFileViewerSelecting([installation.url]) }
                                .buttonStyle(.link).help("Show in Finder")
                        }
                        if let port = app?.port ?? entry.port { Text(":\(String(port))").foregroundColor(.secondary) }
                        Spacer()
                        if let app {
                            ConnectionTestButton(model:model,app:app)
                            Menu("Manage") {
                                if app.port != nil {
                                    Button("Change port…") { model.editNumber(app,port:true) }
                                    Button("Copy relay command") { model.copyRelay(app) }
                                }
                                if entry.id == "omlx" {
                                    Button(app.source == .generation ? "Stop observing" : "Observe oMLX…") { model.toggleObservation(app) }
                                }
                                if entry.id == "comfyui" { Button("Choose progress log…") { model.chooseRenderLog() } }
                                Button("Remove from Hot Load") {
                                    model.update { $0.remove(app.id) }
                                    model.checks[app.id] = nil
                                }.disabled(model.policy.apps.count == 1)
                            }.fixedSize()
                        } else {
                            Button("Add") { model.update { $0.add(entry.workload) } }.disabled(model.policy.apps.count >= 12)
                        }
                    }
                    if let app {
                        if let base = Bundle.main.resourceURL, let launcher = Launcher(app.id,store:model.store,resources:base) {
                            LauncherControls(model:model,launcher:launcher)
                        }
                        if app.port != nil { RelayControls(model:model,app:app) }
                        Text("GPU · \(model.connection(app,cpu:false))     CPU · \(model.connection(app,cpu:true))").font(.callout)
                    }
                    ConnectionResult(model:model,id:entry.id)
                    Text(model.checks[entry.id] ?? entry.hint).foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                    if let url = Bundle.main.url(forResource:"Adapters",withExtension:"md") {
                        Button("Setup instructions") { NSWorkspace.shared.open([url],withApplicationAt:URL(fileURLWithPath:"/System/Applications/TextEdit.app"),configuration:NSWorkspace.OpenConfiguration()) }.buttonStyle(.link)
                    }
                }.surface()
            }
        }.onAppear { model.scanInstalled() }
    }
}


struct ConnectionTestButton:View {
    @ObservedObject var model:Controller
    let app:Workload
    var body:some View {
        Button(model.testing[app.id] != nil ? "Checking…" : model.reports[app.id] == nil ? "Test" : "Test again") {
            model.testConnection(app)
        }.disabled(model.testing[app.id] != nil || preview)
         .help("Check this connection without starting work or changing priorities.")
    }
}

struct ConnectionResult:View {
    @ObservedObject var model:Controller
    let id:String
    var body:some View {
        if let result = model.reports[id] {
            let color = result.level == .success ? mint : Color.orange
            VStack(alignment:.leading,spacing:5) {
                HStack {
                    Label(result.title,systemImage:result.level == .success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(color).font(.callout.bold())
                    Spacer()
                    Text(result.date,style:.time).font(.caption).foregroundColor(muted)
                    Button { model.clearConnectionTest(id) } label: { Image(systemName:"xmark.circle") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss test result")
                }
                if let endpoint = result.endpoint { Text(endpoint).font(.caption.monospaced()).textSelection(.enabled) }
                Text(result.action).font(.callout).fixedSize(horizontal:false,vertical:true)
            }.padding(10).background(color.opacity(0.08),in:RoundedRectangle(cornerRadius:9))
        }
    }
}

struct ConnectionDiagnostics:View {
    @ObservedObject var model:Controller
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Connection diagnostics").font(.headline)
                Spacer()
                Button("Manage connections") { model.dashboardPage = .applications }
            }
            Text("CPU and GPU status is live. Test checks one configured endpoint or adapter. Results show the time of the check.").foregroundColor(muted)
            ForEach(model.policy.apps) { app in
                Divider()
                HStack {
                    Text(app.name).font(.headline)
                    Spacer()
                    if app.id == "omlx" {
                        Button(app.source == .generation ? "Stop observing" : "Observe oMLX…") { model.toggleObservation(app) }
                    }
                    if app.port != nil && app.source != .generation {
                        Button("Change port…") { model.editNumber(app,port:true) }.disabled(model.relays[app.id] != nil)
                    }
                    ConnectionTestButton(model:model,app:app)
                }
                Text("GPU · \(model.connection(app,cpu:false))     CPU · \(model.connection(app,cpu:true))").font(.callout)
                ConnectionResult(model:model,id:app.id)
            }
        }.surface()
    }
}
