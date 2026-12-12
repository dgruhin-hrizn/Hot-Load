import SwiftUI
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

@MainActor final class Updates:ObservableObject {
    static let shared = Updates()
    @Published var message = ""
    @Published var available = false
    @Published var checking = false
    private var pending:(directory:URL,version:String)?
    #if ENABLE_FAN_BOOST
    private let boost = true
    #else
    private let boost = false
    #endif
    func discard() {
        if let pending { try? FileManager.default.removeItem(at:pending.directory) }
        pending = nil
        if message.contains("installs on idle quit") { message = "" }
    }
    var managedByBrew:Bool {
        ["/opt/homebrew","/usr/local"].contains {
            FileManager.default.fileExists(atPath:$0 + "/Caskroom/hot-load/.metadata")
        }
    }
    private var enabled:Bool {
        !managedByBrew && UserDefaults.standard.bool(forKey:"dailyUpdates") && UserDefaults.standard.bool(forKey:"signedUpdates")
    }
    func finish(_ model:Controller) {
        guard let pending else { return }
        defer { discard() }
        let app = Bundle.main.bundleURL
        guard enabled, !preview, !model.boost.running, model.relays.isEmpty, model.snap.targets.isEmpty,
              model.snap.cpuTargets.isEmpty, app.path == "/Applications/Hot Load.app",
              let current = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String,
              Checks.newer(pending.version,than:current) else { return }
        do {
            let candidate = pending.directory.appendingPathComponent("Hot Load.app")
            try SignedUpdate.install(app,candidate:candidate,current:current,next:pending.version,boost:boost)
        } catch UpdateError.rollbackFailed {
            self.pending = nil
            let alert = NSAlert()
            alert.messageText = "Hot Load couldn't restore the previous version."
            alert.informativeText = "The previous app was preserved in " + pending.directory.path
            alert.runModal()
        } catch { NSLog("Hot Load update deferred. Existing installation retained.") }
    }
    func check(manual:Bool = false) {
        let defaults = UserDefaults.standard
        guard !preview, !checking, manual || (defaults.bool(forKey:"dailyUpdates") &&
            Date().timeIntervalSince1970 - defaults.double(forKey:"lastUpdateCheck") > 86400) else { return }
        checking = true
        Task {
            defer { checking = false }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForResource = 12
            config.httpShouldSetCookies = false
            config.urlCredentialStorage = nil
            let session = URLSession(configuration:config,delegate:LocalProbe(),delegateQueue:nil)
            defer { session.finishTasksAndInvalidate() }
            do {
                let url = URL(string:"https://api.github.com/repos/dgruhin-hrizn/Hot-Load/releases/latest")!
                let (data,response) = try await session.data(from:url)
                struct Asset:Decodable { let name:String; let digest:String?; let size:Int }
                struct Release:Decodable { let tag_name:String; let assets:[Asset] }
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      let current = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String else {
                    throw URLError(.badServerResponse)
                }
                let release = try JSONDecoder().decode(Release.self,from:data)
                let tag = release.tag_name
                if let pending, tag != "v" + pending.version && tag != pending.version { discard() }
                available = Checks.newer(tag,than:current)
                message = available ? "Update available · " + tag : "No newer stable release"
                if enabled && available && Bundle.main.bundleURL.path == "/Applications/Hot Load.app" {
                    let version = String(tag.drop(while:{$0=="v"}))
                    let file = "Hot-Load-" + version + (boost ? "-Fan-Boost" : "") + "-macOS-arm64.zip"
                    guard let asset = release.assets.first(where:{$0.name==file}), let digest = asset.digest,
                          asset.size > 0, asset.size < 32000000,
                          let address = URL(string:"https://github.com/dgruhin-hrizn/Hot-Load/releases/download/" + tag + "/" + file)
                        else { throw UpdateError.invalid }
                    let edition = boost
                    let transfer = URLSession(configuration:config)
                    defer { transfer.finishTasksAndInvalidate() }
                    let (zip,response) = try await transfer.download(from:address)
                    defer { try? FileManager.default.removeItem(at:zip) }
                    guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else { throw UpdateError.invalid }
                    let folder = try FileManager.default.url(for:.itemReplacementDirectory,in:.userDomainMask,appropriateFor:Bundle.main.bundleURL,create:true)
                    do {
                        _ = try await Task.detached { try SignedUpdate.extract(zip,digest:digest,directory:folder,version:version,boost:edition) }.value
                        guard enabled else { try? FileManager.default.removeItem(at:folder); return }
                        discard()
                        pending = (folder,version)
                        message = version + " verified · installs on idle quit"
                    } catch {
                        try? FileManager.default.removeItem(at:folder)
                        throw error
                    }
                }
            } catch { message = "Couldn’t check GitHub. Try again later." }
            if defaults.bool(forKey:"dailyUpdates") { defaults.set(Date().timeIntervalSince1970,forKey:"lastUpdateCheck") }
        }
    }
}

final class UtilityState:ObservableObject {
    @Published var login = SMAppService.mainApp.status
    @Published var result = ""
    @Published var busy = false
}

struct Utilities:View {
    @ObservedObject var model:Controller
    @ObservedObject var updates = Updates.shared
    @AppStorage("dailyUpdates") var daily = false
    @AppStorage("signedUpdates") var signedUpdates = false
    @StateObject var control = UtilityState()
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("System & maintenance").font(.headline)
            HStack {
                Button(control.login == .enabled ? "Remove from login" : control.login == .requiresApproval ? "Approve in System Settings…" : "Launch at login") {
                    Task { @MainActor in
                        do {
                            if control.login == .enabled { try await SMAppService.mainApp.unregister() }
                            else if control.login == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                            else { try SMAppService.mainApp.register() }
                        } catch { model.message = error.localizedDescription }
                        control.login = SMAppService.mainApp.status
                    }
                }
                Toggle("Check GitHub daily",isOn:$daily).onChange(of:daily) { _,enabled in if enabled { updates.check() } else { signedUpdates = false; updates.discard() } }
                Button("Check now") { updates.check(manual:true) }.disabled(updates.checking)
                if updates.available {
                    Link("View release",destination:URL(string:"https://github.com/dgruhin-hrizn/Hot-Load/releases/latest")!)
                }
                Text(updates.checking ? "Checking…" : updates.message).foregroundColor(muted)
            }
            if daily && updates.managedByBrew {
                Text("Homebrew manages this installation. Use brew upgrade --cask hot-load.").foregroundColor(muted)
            } else if daily {
                Toggle("Install verified updates on idle quit · direct downloads only",isOn:$signedUpdates)
                    .help("Manual installations in Applications only. Leave off for Homebrew. Requires idle workers, no fan override and no managed relay.")
                    .onChange(of:signedUpdates) { _,on in if on { updates.check(manual:true) } else { updates.discard() } }
            }
            HStack {
                Button("Export priorities…") { save(false) }
                Button("Import priorities…") { restore() }
                Button("Save anonymous report…") { save(true) }
            }
            Text("Priorities include workload IDs, limits, goals, sharing and thermal settings. Reports contain counts and mode only. Both stay on your Mac until you share them.").foregroundColor(muted)
            Divider()
            HStack {
                Button("Benchmark scheduler") {
                    control.busy = true
                    Task {
                        control.result = await Task.detached { (try? Checks.benchmark()) ?? "Scheduler check failed" }.value
                        control.busy = false
                    }
                }.disabled(control.busy)
                Text(control.result.isEmpty ? "Simulate competition in isolation. No GPU work or fan changes." : control.result).monospacedDigit()
            }
        }.surface().onAppear { control.login = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in control.login = SMAppService.mainApp.status }
    }
    func save(_ report:Bool) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = report ? "Hot Load Report.json" : "Hot Load Priorities.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let counts:[String:Any] = ["mode":model.snap.mode.rawValue,"configured":model.policy.apps.count,
                "cooperating":model.snap.clients.count,"gpu":model.snap.targets.count,"cpu":model.snap.cpuTargets.count,
                "reportingPauses":model.snap.gpuPauseMS?.count ?? 0,"rules":model.automation.rules.count]
            let data = try report ? JSONSerialization.data(withJSONObject:counts,options:.prettyPrinted) :
                JSONEncoder().encode(Checks.profile(model.policy))
            try data.write(to:url,options:.atomic)
        } catch { model.message = error.localizedDescription }
    }
    func restore() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 65536 else { throw CocoaError(.fileReadTooLarge) }
            let saved = try Checks.restore(Data(contentsOf:url),to:model.policy)
            let alert = NSAlert()
            alert.messageText = "Replace scheduling and thermal preferences?"
            alert.informativeText = "Sharing · " + saved.mode.rawValue + "\n" + saved.apps.map { "\($0.name) · GPU \($0.weight)% · CPU \($0.cpuShare)%" }.joined(separator:"\n")
            alert.addButton(withTitle:"Import")
            alert.addButton(withTitle:"Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                model.update { $0 = Preset.custom.apply(to:$0,favorite:nil,saved:saved) }
            }
        } catch { model.message = "Choose a valid profile matching the current workload IDs." }
    }
}
