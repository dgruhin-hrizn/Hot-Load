import SwiftUI
import AppKit

private final class SetupSelection: ObservableObject {
    @Published var selected = ""
    @Published var undo: SetupChange?
}

struct SetupAssistant: View {
    @ObservedObject var model: Controller
    @StateObject private var selection = SetupSelection()

    private var openApps:Set<String> {
        Set(model.installations.compactMap { $0.value.state == .open ? $0.key : nil })
    }
    private var choices: [Entry] {
        SetupPlan.choices(model.engine.discovery.entries,installed:Set(model.installations.keys),open:openApps,
                          policy:model.policy,snapshot:model.snap)
    }

    private func label(_ entry:Entry) -> String {
        var labels = [entry.name]
        let evidence = SetupPlan.evidence(entry.id,installed:Set(model.installations.keys),open:openApps,
                                          policy:model.policy,snapshot:model.snap)
        if let label = evidence.label ?? model.installations[entry.id]?.label { labels.append(label) }
        if model.policy.apps.contains(where: { $0.id == entry.id }) { labels.append("Added") }
        return labels.joined(separator:" · ")
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Label("Set up sharing",systemImage:"slider.horizontal.3").font(.title2.bold())
                Spacer()
                Button("Done") { model.setupOpen = false }.keyboardShortcut(.cancelAction)
            }
            Text("Connected workers appear first. Opening an app alone does not confirm it can be paced. Browsing starts no server scan.").foregroundColor(muted)
            if let entry = choices.first(where: { $0.id == selection.selected }) ?? choices.first {
                Picker("Application",selection:Binding(get:{entry.id},set:{selection.selected = $0})) {
                    ForEach(choices) { item in Text(label(item)).tag(item.id) }
                }
                .onAppear { if selection.selected.isEmpty { selection.selected = entry.id } }
                panel(SetupPlan(entry:entry,current:model.policy,snapshot:model.snap))
            } else {
                Text("The engine library is unavailable. You can still include a desktop app in Applications.")
            }
            if !model.message.isEmpty { Text(model.message).foregroundColor(.orange) }
            HStack {
                Button("Refresh installations") { model.scanInstalled() }
                Spacer()
                Button("Open activity") { model.setupOpen = false; model.dashboardPage = .activity }
                    .help("Compare recent scheduling changes, reported waits and performance.")
                Button("Open diagnostics") { model.setupOpen = false; model.dashboardPage = .diagnostics }
                    .help("Run a read-only check while your jobs overlap.")
            }
        }.padding(24).frame(width:600)
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didLaunchApplicationNotification)) { _ in
                if !preview { model.scanInstalled() }
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didTerminateApplicationNotification)) { _ in
                if !preview { model.scanInstalled() }
            }
            .background(Color(red:0.085,green:0.098,blue:0.13)).preferredColorScheme(.dark)
    }

    @ViewBuilder private func panel(_ plan:SetupPlan) -> some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text(plan.capability).font(.headline).foregroundColor(model.snap.clients.contains(plan.entry.id) || model.snap.cpuTargets[plan.entry.id] != nil ? mint : .primary)
                Spacer()
                if let install = model.installations[plan.entry.id] {
                    Text(install.label).font(.caption).foregroundColor(muted)
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([install.url])
                    }.buttonStyle(.link).help("Reveal the detected app or command without launching it.")
                }
            }
            ForEach(plan.resources,id:\.name) { resource in
                HStack {
                    Text(resource.name).font(.caption.bold()).frame(width:34,alignment:.leading)
                    Text(resource.evidence.summary).monospacedDigit()
                        .foregroundColor(resource.evidence.needsEvidence ? .orange : muted)
                }.help("Live evidence for this resource. A pause can remain visible for two seconds.")
            }
            Text(plan.guidance).fixedSize(horizontal:false,vertical:true)
            if model.snap.mode == .off {
                Text("Sharing is off. Choose a sharing mode on the dashboard to apply limits.").foregroundColor(.orange)
            }
            if let url = Bundle.main.url(forResource:"Adapters",withExtension:"md") {
                Button("Read adapter instructions") {
                    NSWorkspace.shared.open([url],withApplicationAt:URL(fileURLWithPath:"/System/Applications/TextEdit.app"),configuration:NSWorkspace.OpenConfiguration())
                }.buttonStyle(.link)
            }
        }.surface()
        if let app = plan.configured {
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Text("Added to Hot Load").font(.headline)
                    Spacer()
                    ConnectionTestButton(model:model,app:app)
                }
                ConnectionResult(model:model,id:app.id)
                Text("Saved priorities · CPU \(app.cpuShare)% · GPU \(app.weight)%").monospacedDigit()
                if let port = app.port {
                    Text("Server · 127.0.0.1:\(String(port))").monospacedDigit().foregroundColor(muted)
                }
                if let base = Bundle.main.resourceURL, let launcher = Launcher(app.id,store:model.store,resources:base) {
                    LauncherControls(model:model,launcher:launcher)
                }
                if app.port != nil {
                    RelayControls(model:model,app:app)
                    Button("Change port…") { model.editNumber(app,port:true) }
                        .disabled(model.relays[app.id] != nil)
                }
                if app.id == "omlx" {
                    Button(app.source == .generation ? "Stop observing" : "Observe oMLX…") { model.toggleObservation(app) }
                }
                if let message = model.checks[app.id] { Text(message).foregroundColor(muted) }
                HStack {
                    Button("Review priorities") { model.setupOpen = false; model.dashboardPage = .applications }
                    if let undo = selection.undo, undo.id == app.id,
                       undo.canUndo(model.policy,relayActive:model.relays[app.id] != nil) {
                        Button("Undo add") {
                            guard unchanged(undo.after) else { return }
                            model.update { $0 = undo.before }
                            if model.policy == undo.before { selection.undo = nil }
                        }.help("Remove this entry and restore the previous CPU and GPU priorities. Files and running apps remain unchanged.")
                    }
                }
            }
        } else if let preview = plan.preview {
            VStack(alignment:.leading,spacing:8) {
                Text("Preview saved priorities").font(.headline)
                Text("Adding an app rebalances both sets of priorities. Only busy workers share time.").foregroundColor(muted)
                ScrollView {
                    Grid(alignment:.leading,horizontalSpacing:18,verticalSpacing:5) {
                        GridRow { Text("Application"); Text("CPU"); Text("GPU") }.foregroundColor(muted)
                        ForEach(preview.apps) { app in
                            let old = plan.current.apps.first { $0.id == app.id }
                            GridRow {
                                Text(app.name).lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
                                Text(change(old?.cpuShare,app.cpuShare))
                                Text(change(old?.weight,app.weight))
                            }.foregroundColor(old == nil ? mint : .primary)
                        }
                    }.monospacedDigit().padding(.trailing,12)
                }.frame(height:min(190,CGFloat(preview.apps.count+1)*24))
                if plan.checksPort, let port = plan.entry.port {
                    Text("Adding this server enables checks at 127.0.0.1:\(String(port)). Only add a service you trust.").foregroundColor(.orange)
                }
                Button("Add " + plan.entry.name) {
                    guard unchanged(plan.current) else { return }
                    model.update { $0 = preview }
                    if model.policy == preview {
                        selection.undo = SetupChange(id:plan.entry.id,before:plan.current,after:preview)
                    }
                }
                    .buttonStyle(.borderedProminent)
                    .help("Apply the priorities above. No launcher or relay starts automatically.")
            }
        } else {
            Text("Hot Load supports up to 12 workloads. Remove one in Applications to make room.")
        }
    }

    private func unchanged(_ expected:Policy) -> Bool {
        guard model.policy == expected, model.store.read("policy.json",Policy.self) == expected else {
            model.message = "Saved settings changed. Review the current priorities before trying again."
            return false
        }
        return true
    }

    private func change(_ old:Int?,_ new:Int) -> String {
        old.map { "\($0)% → \(new)%" } ?? "New · \(new)%"
    }
}
