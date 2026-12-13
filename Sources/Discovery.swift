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
    var counters = [Int:Double]()
    var rate: Double?
    var rateStamp: Double?
    var observed = true

    private static func reading(_ fields: Substring) -> (Int, Double)? {
        var rest = fields
        if fields.first == "{" {
            var quoted = false, escaped = false
            for i in fields.indices {
                let c = fields[i]
                if escaped { escaped = false }
                else if quoted && c == "\\" { escaped = true }
                else if c == "\"" { quoted.toggle() }
                else if !quoted && c == "}" {
                    rest = fields[fields.index(after:i)...]
                    break
                }
            }
        }
        guard rest.first?.isWhitespace == true,
              let field = rest.split(maxSplits:1,whereSeparator: { $0.isWhitespace }).first,
              let value = Double(field), value.isFinite, value >= 0 else { return nil }
        // Only compare series within this process. Never retain model names.
        return (fields[..<rest.startIndex].hashValue, value)
    }

    static func metrics(_ text: String, kind: EngineKind) -> Signal? {
        let vllm = kind == .vllm
        let running = vllm ? "vllm:num_requests_running" : "llamacpp:requests_processing"
        var busy: Double?, strata = false, complete = true
        var counters = [Int:Double]()
        for line in text.split(separator:"\n") where !line.hasPrefix("#") {
            let name = line.prefix { $0 != "{" && $0 != " " && $0 != "\t" }
            if name.hasPrefix("strata:") { strata = true }
            guard name == running || (vllm && name == "vllm:generation_tokens_total") else { continue }
            guard let (key,value) = reading(line.dropFirst(name.count)) else {
                if name != running { complete = false }
                continue
            }
            if name == running { busy = (busy ?? 0) + value }
            else if counters.updateValue(value,forKey:key) != nil { complete = false }
        }
        guard let busy, strata == (kind == .strata) else { return nil }
        return Signal(active:busy > 0,counters:complete ? counters : [:])
    }
}

struct GenerationMeter {
    private var baseline = [Int:Double]()
    private var last = [Int:Double]()
    private var start = Date.distantPast
    private var previous = Date.distantPast
    private var rate: Double?

    mutating func update(_ sample: inout Signal, at time: Date) {
        let values = sample.active ? sample.counters : [:]
        let elapsed = time.timeIntervalSince(start)
        sample.rate = nil
        sample.rateStamp = nil
        defer { last = values; previous = time }
        // Check every scrape, even between rate updates. One worker's gains
        // can hide another worker restarting if only totals are compared.
        if values.isEmpty || time < previous || elapsed > 2 || values.count != last.count ||
            !values.allSatisfy({ $0.value >= (last[$0.key] ?? .infinity) }) {
            rate = nil
            baseline = values
            start = time
            return
        }
        if elapsed >= 0.75 {
            let delta = values.reduce(0.0) { $0 + ($1.value - baseline[$1.key]!) }
            let speed = delta / elapsed
            rate = speed.isFinite && speed > 0 ? speed : nil
            baseline = values
            start = time
        }
        if let rate {
            sample.rate = rate
            sample.rateStamp = start.timeIntervalSince1970
        }
    }
}

extension LocalProbe {
    func sample(_ kind:EngineKind, port:Int) async throws -> Signal {
        guard let path = kind.probePath else { throw ProbeFailure.incompatible }
        let bytes = try await fetch(port,path)
        switch kind {
        case .llama, .strata, .vllm:
            guard let text = String(data:bytes,encoding:.utf8),
                  let signal = Signal.metrics(text,kind:kind) else { throw ProbeFailure.metrics }
            return signal
        default:
            guard let obj = try? JSONSerialization.jsonObject(with:bytes) as? JSON else { throw ProbeFailure.malformed }
            guard kind == .ollama ? obj["version"] is String : obj["data"] is [JSON] else { throw ProbeFailure.incompatible }
            return Signal(observed:false)
        }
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
    private var counters = [String:GenerationMeter]()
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
                let result = try? await self.probe.sample(kind,port:port)
                // A cancelled request must never clear its replacement's task.
                guard !Task.isCancelled else { return }
                self.tasks[id] = nil
                guard var sample = result else {
                    self.samples[id] = nil
                    self.counters[id] = nil
                    return
                }
                let time = Date()
                if kind == .vllm {
                    self.counters[id,default:GenerationMeter()].update(&sample,at:time)
                }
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
