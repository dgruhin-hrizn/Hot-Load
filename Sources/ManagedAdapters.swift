import SwiftUI
import AppKit

final class RelaySession {
    let process = Process()
    let control = Pipe()
    let output = Pipe()
    let port:Int
    init(port:Int) { self.port = port }
    func close() { try? control.fileHandleForWriting.close() }
    deinit { close() }
}

extension Controller {
    func disconnect(_ id:String) {
        relays.removeValue(forKey:id)?.close()
        relayURLs[id] = nil
        checks[id] = "Relay stopped. Restore the original server URL in your client."
    }

    func connect(_ app:Workload) {
        let id = app.id
        guard relays[id] == nil, let port = app.port, let base = Bundle.main.resourceURL else { return }
        let paths = ["/opt/homebrew/bin/python3","/usr/local/bin/python3","/usr/bin/python3"]
        guard let python = paths.first(where:FileManager.default.isExecutableFile) else {
            checks[id] = "Install Python 3.9 or newer, then retry."
            return
        }
        let folder = base.appendingPathComponent("Adapters")
        let session = RelaySession(port:port)
        let task = session.process
        task.executableURL = URL(fileURLWithPath:python)
        task.currentDirectoryURL = folder
        task.arguments = ["-I","-S","-B","-c","import sys,runpy;sys.path.insert(0,sys.argv.pop(1));runpy.run_module('relay',run_name='__main__')",
                          folder.path,id,"--upstream",String(port),"--listen","0","--managed","--root",store.root.path]
        task.standardInput = session.control
        task.standardOutput = session.output
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { [weak self,weak session] _ in
            DispatchQueue.main.async {
                guard let self, let session, self.relays[id] === session else { return }
                self.relays[id] = nil
                self.relayURLs[id] = nil
                self.checks[id] = "Relay exited. Check Python 3.9+ and retry."
            }
        }
        do {
            try task.run()
            relays[id] = session
            checks[id] = "Starting a local relay…"
            let handle = session.output.fileHandleForReading
            DispatchQueue.global().async { [weak self,weak session] in
                let line = String(decoding:handle.availableData,as:UTF8.self)
                DispatchQueue.main.async {
                    guard let self, let session, self.relays[id] === session,
                          let raw = line.split(separator:" ").dropFirst().first,
                          let url = URL(string:String(raw)), url.host == "127.0.0.1", let number = url.port else { return }
                    self.relayURLs[id] = "http://127.0.0.1:" + String(number)
                    self.checks[id] = "Use this base URL in your client. Keep any /v1 suffix. Restore the original before quitting."
                }
            }
        } catch { checks[id] = error.localizedDescription }
    }
}

struct RelayControls:View {
    @ObservedObject var model:Controller
    let app:Workload
    var body:some View {
        HStack {
            if model.relays[app.id] != nil {
                if let endpoint = model.relayURLs[app.id] {
                    Text(endpoint).monospaced().textSelection(.enabled)
                    Button("Copy URL") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(endpoint,forType:.string)
                    }
                }
                Button("Stop relay") { model.disconnect(app.id) }
            } else {
                Button("Start relay") { model.connect(app) }
                    .help("Use the bundled Python relay on a temporary loopback port. No server files are changed.")
                Text("Signals requests only · Python 3.9+ · stops at quit").font(.caption).foregroundColor(muted)
            }
        }
    }
}

struct LauncherControls:View {
    @ObservedObject var model:Controller
    let launcher:Launcher
    var body:some View {
        HStack {
            if launcher.installed {
                Label("Verified launcher",systemImage:"checkmark.seal").foregroundColor(mint)
                Button("Copy command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("'" + launcher.url.path.replacingOccurrences(of:"'",with:"'\\''") + "' ",forType:.string)
                    model.checks[launcher.id] = "Paste in Terminal and append the tool’s arguments for a new job."
                }
                Button("Remove launcher") { modify(false) }
            } else {
                Button("Install CPU launcher") { modify(true) }
                Text("New CLI jobs only · requires Python 3 and the selected tool").font(.caption)
            }
        }
    }
    func modify(_ install:Bool) {
        do {
            if install { try launcher.install() } else { try launcher.remove() }
            model.checks[launcher.id] = install ? "Ready. Copy the command, then append the tool’s arguments." : "Launcher removed."
        } catch { model.checks[launcher.id] = error.localizedDescription }
    }
}
