import SwiftUI
import AppKit

struct CatalogPanel: View {
    @ObservedObject var model: Controller
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Engine library").font(.system(size:19,weight:.semibold))
                Spacer()
                Button("Done") { model.showCatalog(false) }.keyboardShortcut(.defaultAction)
                    .help("Return to priorities. Added engines keep their configured checks. The extra library scan stops.")
            }
            Toggle("Check other local servers while this library is open",isOn:$model.scanLibrary)
                .font(.system(size:12))
                .help("Temporarily check registry ports on this Mac. Nothing is added automatically.")
            Text("Adding a server enables checks at its listed port on 127.0.0.1. An online server can be idle.")
                .font(.system(size:12)).foregroundColor(muted).fixedSize(horizontal:false,vertical:true)
            ScrollView {
                VStack(spacing:0) {
                    ForEach(model.engine.discovery.entries) { entry in
                        let app = model.policy.apps.first { $0.id == entry.id }
                        let found = model.snap.detected.contains(entry.id)
                        HStack(spacing:10) {
                            Circle().fill(found ? mint : Color.gray.opacity(0.5)).frame(width:7,height:7)
                            VStack(alignment:.leading,spacing:4) {
                                HStack {
                                    Text(entry.name).font(.system(size:14,weight:.medium))
                                    if let port = app?.port ?? entry.port {
                                        Text(":" + String(port)).font(.system(size:11,design:.monospaced)).foregroundColor(muted)
                                            .help("Match this port to the local server. Choose Added → Change port to correct it.")
                                    }
                                    if !found, let install = model.installations[entry.id] { Text(install.label).foregroundColor(mint).font(.caption) }
                                    if found { Text("Online").font(.caption).foregroundColor(mint).help("A local server responded. It may be idle.") }
                                }
                                ConnectionResult(model:model,id:entry.id)
                                Text(model.checks[entry.id] ?? entry.hint).font(.system(size:11)).foregroundColor(muted)
                                    .fixedSize(horizontal:false,vertical:true)
                            }
                            Spacer()
                            if let app {
                                Menu {
                                    Button("Test connection") { model.testConnection(app) }
                                    if app.port != nil { Button("Change port…") { model.editNumber(app,port:true) } }
                                    Button("Remove") { model.update { $0.remove(entry.id) } }.disabled(model.policy.apps.count == 1)
                                } label: { Text("Added") }.fixedSize()
                                    .help("Change the local port when available, or remove this entry. At least one workload must remain.")
                            } else {
                                Button("Add") { model.update { $0.add(entry.workload) } }
                                    .disabled(model.policy.apps.count >= 12)
                                    .help(entry.port == nil ? "Add this engine, then connect an adapter using its workload ID." :
                                        "Add this engine and check its listed local port. Only add a service you trust.")
                            }
                        }.padding(.vertical,11).padding(.trailing,6)
                        Divider()
                    }
                }
            }.frame(height:390)
            Text("An observed request reserves priority. Only a connected adapter can slow its own submissions.")
                .font(.caption).foregroundColor(muted).fixedSize(horizontal:false,vertical:true)
        }
    }
}

extension Controller {
    func showCatalog(_ show: Bool) {
        adding = false
        catalog = show
        scanLibrary = false
        if show { scanInstalled() }
    }
    func toggleObservation(_ app: Workload) {
        if app.source != .generation {
            let alert = NSAlert()
            alert.messageText = "Observe local oMLX generation?"
            alert.informativeText = "The coordinator will read the server port and API key from ~/.omlx/settings.json and call the activity endpoint on 127.0.0.1. Enable this only if you trust the local service on that port."
            alert.addButton(withTitle:"Enable")
            alert.addButton(withTitle:"Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        update { p in
            if let i = p.apps.firstIndex(where:{ $0.id == app.id }) {
                p.apps[i].source = app.source == .generation ? .client : .generation
            }
        }
    }
    func editNumber(_ app:Workload, port:Bool) {
        let dialog = NSAlert()
        dialog.messageText = port ? "Local port for " + app.name : app.name + " throughput goal"
        dialog.informativeText = port ? "Only the loopback address 127.0.0.1 is used." :
            "Enter tokens per second. Adaptive mode adjusts priorities while fresh measurements arrive. Enter 0 to clear."
        let field = NSTextField(frame:NSRect(x:0,y:0,width:230,height:24))
        field.stringValue = String(port ? (app.port ?? 8080) : (app.goal ?? 100))
        dialog.accessoryView = field
        dialog.window.initialFirstResponder = field
        dialog.addButton(withTitle:"Save")
        dialog.addButton(withTitle:"Cancel")
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        guard let value = Int(field.stringValue), (port ? 1...65535 : 0...100000).contains(value) else {
            message = port ? "Choose a port from 1 to 65535." : "Choose a goal from 0 to 100000."
            return
        }
        update { p in
            guard let i = p.apps.firstIndex(where:{ $0.id == app.id }) else { return }
            if port { p.apps[i].port = value } else { p.apps[i].goal = value == 0 ? nil : value }
        }
    }
}
