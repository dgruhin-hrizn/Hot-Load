import SwiftUI
import UniformTypeIdentifiers

private struct ActivityTrack: Identifiable {
    var id:String { title + (lane?.id ?? metricID ?? "") + unit }
    let title:String
    let unit:String
    let tint:Color
    let lane:ActivityTimeline.Lane?
    let values:[Double?]
    let ceiling:Double
    let markers:Bool
    let metricID:String?
    init(_ title:String,_ unit:String,_ tint:Color,_ values:[Double?],max fixed:Double? = nil,
         lane:ActivityTimeline.Lane? = nil, markers:Bool = false, metricID:String? = nil) {
        self.title = title; self.unit = unit; self.tint = tint; self.values = values
        self.lane = lane; self.markers = markers; self.metricID = metricID
        ceiling = fixed ?? max(1,(values.compactMap { $0 }.max() ?? 1)*1.12)
    }
    func reading(_ index:Int?) -> String {
        guard let index, let v = values[index] else { return "—" }
        return String(format:unit == "%" || unit == " RPM" ? "%.0f" : "%.1f",v) + unit
    }
}

private struct ActivityWindow {
    var frames = [ActivityTimeline.Frame]()
    var tracks = [ActivityTrack]()
    var start = Date.distantPast
    var end = Date.distantPast
    var span:Double { max(1,end.timeIntervalSince(start)) }
    func position(_ time:Date) -> Double { time.timeIntervalSince(start)/span }
    func nearest(_ date:Date) -> Int? {
        guard let index = frames.indices.min(by:{ abs(frames[$0].time.timeIntervalSince(date)) < abs(frames[$1].time.timeIntervalSince(date)) }),
              abs(frames[index].time.timeIntervalSince(date)) <= 0.8 else { return nil }
        return index
    }
    init() {}
    init(_ data:ActivityTimeline, minutes:Int) {
        guard let latest = data.frames.last else { return }
        end = latest.time
        let cutoff = end.addingTimeInterval(-Double(minutes*60))
        frames = data.frames.filter { $0.time >= cutoff }
        start = min(frames[0].time,end.addingTimeInterval(-10))
        tracks = [
            ActivityTrack("CPU load","%",palette[0],frames.map { $0.cpu.map(Double.init) },max:100),
            ActivityTrack("GPU load","%",mint,frames.map { $0.gpu.map(Double.init) },max:100),
            ActivityTrack("GPU average"," °C",.orange,frames.map(\.temperature),max:120)
        ]
        let fans = frames.map { $0.fans.count }.max() ?? 0
        for n in 0..<max(fans,1) {
            let values = frames.map { $0.fans.indices.contains(n) ? Double($0.fans[n]) : nil }
            tracks.append(ActivityTrack(fans > 1 ? "Fan \(n+1)" : "Fan"," RPM",.cyan,values))
        }
        let lanes = Set(frames.flatMap { $0.decisions.keys })
        let apps = Set(lanes.map(\.id)).union(frames.flatMap { $0.rates.keys }).union(frames.flatMap { $0.steps.keys })
        for (i,id) in apps.sorted().enumerated() {
            let name = data.names[id] ?? id
            let tint = [Color.indigo,Color.pink,Color.yellow,Color.cyan][i%4]
            for lane in lanes.filter({ $0.id == id }).sorted(by:ActivityTimeline.ordered) {
                tracks.append(ActivityTrack(name+" · "+lane.resource,"%",tint,
                    frames.map { $0.decisions[lane].map { Double($0.percent) } },max:100,lane:lane))
            }
            if frames.contains(where:{ $0.rates[id] != nil }) {
                tracks.append(ActivityTrack(name+" · Tokens"," tok/s",tint,frames.map { $0.rates[id] },metricID:id))
            }
            for estimated in [false,true] {
                let values:[Double?] = frames.map { $0.steps[id]?.estimated == estimated ? $0.steps[id]?.seconds : nil }
                if values.contains(where:{ $0 != nil }) {
                    tracks.append(ActivityTrack(name + (estimated ? " · Estimate" : " · Step"),estimated ? " s/it est." : " s/step",tint,values,markers:true,metricID:id))
                }
            }
        }
    }
}

private final class ActivityControls:ObservableObject {
    @Published var minutes = 5
    @Published var hover:Date?
    @Published var pin:Date? {
        didSet { change = nil }
    }
    @Published var change:ActivityTimeline.Event?
    func select(_ event:ActivityTimeline.Event) {
        pin = event.time
        change = event
    }
    @Published var window = ActivityWindow()
    @Published var count = 6
    init(_ data:ActivityTimeline) {
        window = ActivityWindow(data,minutes:5)
        if preview && args.contains("--results"), let event = data.events.last(where:{ $0.prior != nil }) {
            select(event)
        }
    }
}

struct ActivityPanel:View {
    @ObservedObject var model:Controller
    @StateObject private var controls:ActivityControls
    private let showInspector:()->Void
    init(model:Controller,showInspector:@escaping ()->Void) {
        self.showInspector = showInspector
        self.model = model
        _controls = StateObject(wrappedValue:ActivityControls(model.timeline))
    }
    private var data:ActivityTimeline { model.timeline }
    private var focus:Date { controls.pin ?? controls.hover ?? controls.window.end }
    private var index:Int? {
        if let change = controls.change {
            guard let stamp = data.sampleTime(for:change) else { return nil }
            return controls.window.frames.firstIndex { $0.time == stamp }
        }
        return controls.window.nearest(focus)
    }
    private var selected:ActivityTimeline.Frame? { index.map { controls.window.frames[$0] } }
    private let left:CGFloat = 155
    private let right:CGFloat = 122
    private let height:CGFloat = 40
    private func refresh() {
        controls.window = ActivityWindow(data,minutes:controls.minutes)
        if let change = controls.change, !data.events.contains(where:{ $0.id == change.id && $0.time == change.time }) {
            controls.pin = nil
        }
        if let hover = controls.hover, hover < controls.window.start || hover > controls.window.end { controls.hover = nil }
        if let pin = controls.pin, pin < controls.window.start || pin > controls.window.end { controls.pin = nil }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label(controls.pin == nil ? (controls.hover == nil ? "Live" : "Inspecting") : "Pinned",systemImage:controls.pin == nil ? "waveform" : "pin.fill")
                    .foregroundColor(mint).frame(width:90,alignment:.leading)
                Text("Rolling history").foregroundColor(muted).help("Up to 15 minutes in memory. No recording is saved unless you export.")
                if controls.pin != nil { Button("Go live") { controls.pin = nil; controls.hover = nil } }
                Spacer()
                Picker("Window",selection:$controls.minutes) {
                    ForEach([1,5,15],id:\.self) { Text("\($0) min").tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width:198).accessibilityLabel("Time range")
                Button("Clear") {
                    model.timeline.clear(); controls.hover = nil; controls.pin = nil; refresh()
                }.help("Clear only this in-memory timeline. New samples continue automatically.")
                Button("Export…",action:save).disabled(data.frames.isEmpty)
                    .help("Save all available Activity samples, up to 15 minutes. Workers are numbered.")
            }
            if controls.window.frames.isEmpty {
                Text("Waiting for the next scheduler sample…").foregroundColor(muted)
            } else {
                if let change = controls.change { eventDetail(change) }
                plot
                inspector
                changes
            }
        }
        .onChange(of:data.frames.last?.time,initial:true) { refresh() }
        .onChange(of:controls.minutes) { controls.hover = nil; controls.pin = nil; refresh() }
    }

    private func eventDetail(_ event:ActivityTimeline.Event) -> some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Image(systemName:"pin.fill").foregroundColor(mint)
                Text(event.time.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3))))
                    .monospacedDigit()
                if let lane = event.lane {
                    Text((data.names[lane.id] ?? lane.id) + " · " + lane.resource).bold()
                }
                Text(event.label)
            }
            if let frame = selected {
                let delay = Int((frame.time.timeIntervalSince(event.time)*1000).rounded())
                Text(delay == 0 ? "Readings captured at this change." :
                     "Readings captured \(delay) ms later, while this change still applied.")
                    .font(.callout).foregroundColor(muted)
            } else {
                Text("This change fell between readings. No matching graph sample was recorded.")
                    .font(.callout).foregroundColor(.orange)
            }
        }.surface(mint)
    }

    private var plot:some View {
        let chart = controls.window
        let xFraction = chart.position(controls.change == nil ? focus : (selected?.time ?? focus))
        return VStack(alignment:.leading,spacing:7) {
            HStack {
                Text("SYSTEM & WORKERS")
                Spacer()
                Text("Hover to inspect · Click to pin")
                Spacer()
                Text((selected?.time ?? focus).formatted(date:.omitted,time:.standard)).monospacedDigit()
            }.font(.caption.bold()).foregroundColor(muted)
            let cursor = index
            ZStack {
                VStack(spacing:0) {
                    ForEach(controls.window.tracks) { track in
                        HStack(spacing:0) {
                            HStack(spacing:7) {
                                Circle().fill(track.tint).frame(width:7,height:7)
                                Text(track.title).lineLimit(1).help(track.title)
                            }.frame(width:left,alignment:.leading)
                            Spacer()
                            Text(track.reading(cursor)).monospacedDigit().bold().frame(width:right,alignment:.trailing)
                        }.frame(height:height)
                    }
                }
                GeometryReader { geo in
                    let width = max(1,geo.size.width)
                    Canvas { ctx,size in
                        for (n,track) in chart.tracks.enumerated() {
                            let base = CGFloat(n+1)*height
                            let area = CGRect(x:0,y:base-height+2,width:width,height:height-4)
                            ctx.fill(Path(roundedRect:area,cornerRadius:4),with:.color(.white.opacity(0.035)))
                            var path = Path()
                            var connected = false
                            var lastY:CGFloat = 0
                            for (i,frame) in chart.frames.enumerated() {
                                guard let value = track.values[i] else { connected = false; continue }
                                let x = width*chart.position(frame.time)
                                let y = base-6-(height-12)*min(1,max(0,value/track.ceiling))
                                let point = CGPoint(x:x,y:y)
                                if !connected || frame.gap || track.markers {
                                    path.move(to:point)
                                    ctx.fill(Path(ellipseIn:CGRect(x:x-2,y:y-2,width:4,height:4)),with:.color(track.tint))
                                } else {
                                    if track.lane != nil { path.addLine(to:CGPoint(x:x,y:lastY)) }
                                    path.addLine(to:point)
                                }
                                if let lane = track.lane,frame.waits[lane] != nil {
                                    ctx.fill(Path(CGRect(x:x-1,y:base-5,width:2,height:3)),with:.color(mint))
                                }
                                lastY = y; connected = true
                            }
                            ctx.stroke(path,with:.color(track.tint),lineWidth:1.7)
                        }
                        let x = width*xFraction
                        ctx.fill(Path(CGRect(x:x-0.75,y:0,width:1.5,height:size.height)),with:.color(.white.opacity(0.8)))
                    }.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        if case .active(let p) = phase { controls.hover = time(p.x,width) } else { controls.hover = nil }
                    }.onTapGesture { p in controls.pin = time(p.x,width) }
                }.padding(.leading,left).padding(.trailing,right)
            }.frame(height:height*CGFloat(controls.window.tracks.count))
            HStack {
                Text(controls.window.start.formatted(date:.omitted,time:.standard))
                Spacer()
                Text("Mint marks · Recent pause")
                Spacer()
                Text(controls.window.end.formatted(date:.omitted,time:.standard))
            }.padding(.leading,left).padding(.trailing,right).font(.caption.monospacedDigit()).foregroundColor(muted)
        }.surface()
    }

    private func time(_ x:CGFloat,_ width:CGFloat)->Date {
        controls.window.start.addingTimeInterval(controls.window.span*min(1,max(0,x/width)))
    }
    private var inspector:some View {
        VStack(alignment:.leading,spacing:6) {
            if let frame = selected {
                if frame.omittedEarlierReadings {
                    Text("Some readings preceded a GPU change or sampling gap. See Performance for their original times.")
                        .font(.callout).foregroundColor(muted).fixedSize(horizontal:false,vertical:true)
                }
                if frame.decisions.isEmpty { Text("No active targets at this sample.").foregroundColor(muted) }
                ForEach(frame.decisions.keys.sorted(by:ActivityTimeline.ordered),id:\.self) { key in
                    HStack {
                        Text((data.names[key.id] ?? key.id)+" · "+key.resource).bold()
                        Text(frame.decisions[key]?.label ?? "").foregroundColor(muted)
                        Spacer()
                        if let wait = frame.waits[key] {
                            Text(String(format:"%.1f ms recent pause",wait)).foregroundColor(mint)
                        } else if let d = frame.decisions[key], !d.observing && d.percent < 100 {
                            Text("Pause unconfirmed").foregroundColor(.orange)
                        }
                    }
                }
                ForEach(frame.references.keys.sorted(),id:\.self) { id in
                    if let rate = frame.rates[id],let solo = frame.references[id] {
                        Text((data.names[id] ?? id) + String(format:" · %.1f tok/s · %.0f%% of learned solo rate",rate,100*rate/solo))
                    }
                }
            } else if controls.change == nil { Text("No sample here. Move to a recorded point.").foregroundColor(muted) }
            Text("Worker percentages show targets or reservations. Recent waits can repeat for two seconds. Dashes mean no reading.").font(.caption).foregroundColor(muted)
        }
    }
    private var changes:some View {
        let start = controls.window.start, end = controls.window.end
        let events = data.events.reversed().filter { $0.time >= start && $0.time <= end }
        return VStack(alignment:.leading,spacing:9) {
            HStack {
                Label("Scheduling changes",systemImage:"clock.arrow.circlepath").font(.headline)
                Spacer()
                if events.count > controls.count { Button("Show more") { controls.count += 20 } }
            }
            Text("Select a change to inspect its target and the first matching reading.").font(.caption).foregroundColor(muted)
            if events.isEmpty { Text("No changes in this window.").foregroundColor(muted) }
            if let cutoff = data.truncated,cutoff >= controls.window.start { Text("Event limit reached. Earlier changes omitted.").foregroundColor(.orange) }
            ForEach(events.prefix(controls.count)) { event in
                Button {
                    controls.select(event)
                    showInspector()
                } label: {
                    HStack {
                        Text(event.time.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3)))).monospacedDigit().foregroundColor(muted)
                        if let lane = event.lane {
                            Text((data.names[lane.id] ?? lane.id)+" · "+lane.resource).bold()
                        }
                        Text(event.label)
                        Spacer()
                        Image(systemName:controls.change?.id == event.id ? "pin.fill" : "scope").foregroundColor(mint)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("Show the exact change. Readings appear only if captured while the change applied.")
            }
        }.surface()
    }
    private func save() {
        let text = data.export
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Hot Load Activity.txt"
        panel.message = "All retained samples and changes, up to 15 minutes. Workers are numbered. Timing patterns may be recognizable."
        guard panel.runModal() == .OK,let url = panel.url else { return }
        do { try text.write(to:url,atomically:true,encoding:.utf8) }
        catch { model.message = error.localizedDescription }
    }
}
