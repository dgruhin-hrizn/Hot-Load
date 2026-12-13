import Foundation

enum EngineKind: String, Codable {
    case llama, strata, ollama, studio, openai, vllm, client
}

struct Entry: Identifiable, Codable, Equatable {
    let id: String
    let name: String
    let kind: EngineKind
    let port: Int?
    let hint: String
    var workload: Workload {
        Workload(id:id, name:name, weight:1, source:.client,
                 adapter:kind.rawValue, port:port)
    }
    var valid: Bool {
        Policy(apps:[Workload(id:id,name:name,weight:100,source:.client)]).valid &&
        (kind == .client || port != nil) &&
        (1...65535).contains(port ?? 1) && hint.count <= 100 && name.count <= 40
    }
    static func catalog(_ store: Store) -> [Entry] {
        var entries = [Entry]()
        for url in [Bundle.main.url(forResource:"engines",withExtension:"json"), store.file("adapters.json")] {
            guard let url, let bytes = try? Data(contentsOf:url), bytes.count < 65536,
                let decoded = try? JSONDecoder().decode([Entry].self,from:bytes) else { continue }
            for e in decoded where e.valid && entries.count < 48 && !entries.contains(where: { $0.id == e.id }) {
                entries.append(e)
            }
        }
        return entries
    }
}

struct Signal: Equatable {
    var active = false
    var counter: Double?
    var rate: Double?
    var rateStamp: Double?
    var observed = true

    static func metrics(_ text: String, kind: EngineKind) -> Signal? {
        let vllm = kind == .vllm
        let running = vllm ? "vllm:num_requests_running" : "llamacpp:requests_processing"
        var busy: Double?, total: Double?, strata = false
        for line in text.split(separator:"\n") where !line.hasPrefix("#") {
            let name = line.prefix { $0 != "{" && $0 != " " && $0 != "\t" }
            if name.hasPrefix("strata:") { strata = true }
            guard name == running || (vllm && name == "vllm:generation_tokens_total") else { continue }
            let fields = line.dropFirst(name.count)
            let rest = fields.first == "{" ? fields.drop(while: { $0 != "}" }).dropFirst() : fields
            guard let field = rest.split(whereSeparator: { $0 == " " || $0 == "\t" }).first,
                let value = Double(field), value.isFinite, value >= 0 else { continue }
            if name == running { busy = (busy ?? 0) + value }
            else { total = (total ?? 0) + value }
        }
        guard let busy, strata == (kind == .strata) else { return nil }
        return Signal(active:busy > 0,counter:total)
    }
}

extension LocalProbe {
    func sample(_ kind:EngineKind, port:Int) async -> Signal? {
        switch kind {
        case .llama, .strata, .vllm:
            guard let bytes = await fetch(port,kind == .strata ? "metrics/prometheus" : "metrics"),
                  let text = String(data:bytes,encoding:.utf8) else { return nil }
            return Signal.metrics(text,kind:kind)
        case .ollama:
            guard let obj = await get(port,"api/version"), obj["version"] is String else { return nil }
        case .studio:
            guard let obj = await get(port,"api/v0/models"), obj["data"] is [JSON] else { return nil }
        case .openai:
            guard let obj = await get(port,"v1/models"), obj["data"] is [JSON] else { return nil }
        default: return nil
        }
        return Signal(observed:false)
    }
}

// Control state is updated on the main run loop. Only loopback reads run asynchronously.
final class Discovery {
    let entries: [Entry]
    private let probe = LocalProbe()
    private struct Endpoint: Equatable {
        let port: Int
        let kind: EngineKind
        let configured: Bool
    }
    private var endpoints = [String:Endpoint]()
    private var tasks = [String:Task<Void,Never>]()
    private var next = [String:Date]()
    private var samples = [String:(Date,Int,EngineKind,Signal)]()
    private var counters = [String:(Date,Double)]()
    var scanning = false
    init(_ store: Store) { entries = Entry.catalog(store) }

    func poll(_ policy: Policy, now: Date) {
        var work = policy.apps
        if scanning {
            work += entries.filter { e in !policy.apps.contains(where: { $0.id == e.id }) }.map(\.workload)
        }
        var current = [String:Endpoint]()
        for app in work {
            guard let port = app.port, let key = app.adapter, let kind = EngineKind(rawValue:key),
                kind != .client else { continue }
            current[app.id] = Endpoint(port:port,kind:kind,configured:policy.apps.contains { $0.id == app.id })
        }
        // A workload ID can be reused after removal, a port edit or a library
        // scan. Neither the old server's demand nor its cooldown carries over.
        for (id,old) in endpoints where current[id] != old {
            tasks.removeValue(forKey:id)?.cancel()
            next[id] = nil
            samples[id] = nil
            counters[id] = nil
        }
        endpoints = current
        for (id,endpoint) in current {
            guard tasks[id] == nil, now >= (next[id] ?? .distantPast) else { continue }
            let port = endpoint.port, kind = endpoint.kind
            let meter = [.llama,.strata,.vllm].contains(kind)
            next[id] = now.addingTimeInterval(endpoint.configured && meter ? 0.36 : 5)
            tasks[id] = Task { @MainActor in
                guard !Task.isCancelled else { return }
                let result = await self.probe.sample(kind,port:port)
                // A cancelled request must never clear its replacement's task.
                guard !Task.isCancelled else { return }
                self.tasks[id] = nil
                guard var sample = result else {
                    self.samples[id] = nil
                    self.counters[id] = nil
                    return
                }
                let time = Date()
                if let value = sample.counter, sample.active {
                    if let (then,old) = self.counters[id], let prior = self.samples[id],
                       prior.1 == port, prior.2 == kind, value >= old, time.timeIntervalSince(then) <= 2 {
                        let elapsed = time.timeIntervalSince(then)
                        if elapsed >= 0.75 {
                            if value > old {
                                sample.rate = (value-old)/elapsed
                                sample.rateStamp = time.timeIntervalSince1970
                            }
                            self.counters[id] = (time,value)
                        } else {
                            sample.rate = prior.3.rate
                            sample.rateStamp = prior.3.rateStamp
                        }
                    } else { self.counters[id] = (time,value) }
                } else { self.counters[id] = nil }
                self.samples[id] = (time,port,kind,sample)
            }
        }
    }
    func signal(_ app: Workload, now: Date) -> Signal? {
        guard let (date,port,kind,s) = samples[app.id], app.port == port, app.adapter == kind.rawValue,
              (0...(s.observed ? 2.0 : 7.0)).contains(now.timeIntervalSince(date)) else { return nil }
        return s
    }
    func detected(_ p: Policy, now: Date) -> [String] {
        let others = entries.filter { e in !p.apps.contains(where: { $0.id == e.id }) }.map(\.workload)
        return (p.apps + others).filter { signal($0,now:now) != nil }.map(\.id)
    }
}
