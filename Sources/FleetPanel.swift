import SwiftUI
import AppKit

struct Capacity:Decodable {
    var gpu:Int?
    var jobs:Int?
    var cpuJobs:Int?
    var limited:Bool?
    var score:Int? {
        guard let gpu, let jobs, (0...100).contains(gpu), (0...12).contains(jobs), limited == false else { return nil }
        return gpu + 20*jobs
    }
}

@MainActor final class Fleet:ObservableObject {
    @Published var peers:[String] = UserDefaults.standard.stringArray(forKey:"trustedPeers") ?? []
    @Published var alias = ""
    @Published var samples = [String:Capacity]()
    @Published var busy = false
    @Published var message = ""
    @Published var measured:Date?
    var hosts:[String] { ["local"]+peers }
    var valid:Bool {
        alias.range(of:"^[a-zA-Z0-9][a-zA-Z0-9.-]{0,62}\\z",options:.regularExpression) != nil &&
            !hosts.contains(alias) && peers.count < 7
    }
    func save(_ values:[String]) {
        peers = values
        samples = [:]
        measured = nil
        alias = ""
        UserDefaults.standard.set(peers,forKey:"trustedPeers")
    }
    func refresh() {
        guard !busy, let url = Bundle.main.url(forResource:"fleet",withExtension:"py",subdirectory:"Adapters") else { return }
        let list = hosts
        busy = true
        samples = [:]
        message = ""
        measured = nil
        Task {
            let output = await Task.detached { try? SignedUpdate.run("/usr/bin/python3",["-I","-B","-S",url.path,"status"]+list) }.value
            busy = false
            guard let output, let result = try? JSONDecoder().decode([String:Capacity].self,from:output) else {
                message = "Check the command line tools and Python 3 on this Mac."
                return
            }
            samples = result
            measured = Date()
        }
    }
}

struct FleetPanel:View {
    @StateObject var fleet = Fleet()
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text("Trusted Macs").font(.title2.bold())
            Text("Add an existing SSH alias with key-based access and a verified host key. Refresh reads aggregate load and job counts once. The dashboard sends no prompts and opens no listening port. Requires Python 3 and a running Hot Load instance on each Mac.").foregroundColor(muted)
            HStack {
                TextField("SSH alias",text:$fleet.alias).frame(maxWidth:230)
                Button("Add trusted Mac") { fleet.save(fleet.peers+[fleet.alias]) }.disabled(!fleet.valid || fleet.busy)
                Spacer()
                Button(fleet.busy ? "Checking…" : "Refresh capacity") { fleet.refresh() }.disabled(fleet.busy || preview)
            }
            if let time = fleet.measured {
                Text("Snapshot · " + time.formatted(date:.abbreviated,time:.standard)).foregroundColor(muted)
            }
            if !fleet.message.isEmpty { Text(fleet.message).foregroundColor(.orange) }
            ForEach(fleet.hosts,id:\.self) { host in
                HStack {
                    Text(host == "local" ? "This Mac" : host).bold()
                    Spacer()
                    if let row = fleet.samples[host] {
                        if let jobs = row.jobs {
                            Text("GPU " + (row.gpu.map { "\($0)%" } ?? "—") + "    GPU jobs \(jobs)    CPU jobs \(row.cpuJobs ?? 0)").monospacedDigit()
                            if row.limited == true { Text("Limited").foregroundColor(.orange) }
                            if let score = row.score, score == fleet.samples.values.compactMap(\.score).min() {
                                Text("Lowest load").foregroundColor(mint)
                            }
                        } else { Text("Unavailable · check SSH and Hot Load").foregroundColor(.orange) }
                    } else { Text("Unchecked").foregroundColor(muted) }
                    if host != "local" {
                        Button("Remove") { fleet.save(fleet.peers.filter { $0 != host }) }.disabled(fleet.busy)
                    }
                }.surface()
            }
            Text("Route a request").font(.headline)
            Text("The optional fleet command chooses a fresh, unrestricted server from an explicit list. Supply only trusted endpoints serving the same model. Your input goes to one chosen Mac.").foregroundColor(muted)
            Text("python3 -B '/Applications/Hot Load.app/Contents/Resources/Adapters/fleet.py' choose " + fleet.hosts.joined(separator:" "))
                .font(.system(.body,design:.monospaced)).textSelection(.enabled).surface()
        }
    }
}
