import SwiftUI
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

@MainActor final class Updates:ObservableObject {
    static let shared = Updates()
    @Published var message = ""
    @Published var available = false
    @Published var checking = false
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
                struct Release:Decodable { let tag_name:String }
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      let current = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String else {
                    throw URLError(.badServerResponse)
                }
                let tag = try JSONDecoder().decode(Release.self,from:data).tag_name
                available = Checks.newer(tag,than:current)
                message = available ? "Update available · " + tag : "No newer stable release"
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
                Toggle("Check GitHub daily",isOn:$daily).onChange(of:daily) { _,enabled in if enabled { updates.check() } }
                Button("Check now") { updates.check(manual:true) }.disabled(updates.checking)
                if updates.available {
                    Link("View release",destination:URL(string:"https://github.com/dgruhin-hrizn/Hot-Load/releases/latest")!)
                }
                Text(updates.checking ? "Checking…" : updates.message).foregroundColor(muted)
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
