import SwiftUI

func degrees(_ v:Double?) -> String { v.map { String(format:"%.1f°C",$0) } ?? "—" }

extension Controller {
    var thermal: ThermalPolicy { policy.thermal ?? ThermalPolicy() }
    var fanSettings: BoostSettings { policy.boost ?? BoostSettings() }
    func thermalField<T>(_ key:WritableKeyPath<ThermalPolicy,T>) -> Binding<T> {
        Binding(get:{ self.thermal[keyPath:key] },set:{ value in
            var v = self.thermal
            v[keyPath:key] = value
            self.update { $0.thermal = v }
        })
    }
    func fanField<T>(_ key:WritableKeyPath<BoostSettings,T>) -> Binding<T> {
        Binding(get:{ self.fanSettings[keyPath:key] },set:{ value in
            var v = self.fanSettings
            v[keyPath:key] = value
            self.update { $0.boost = v }
        })
    }
}

struct ThermalBar: View {
    @ObservedObject var model:Controller
    @ObservedObject var boost:BoostSession
    var body:some View {
        let s = model.snap.cooling ?? CoolingStatus()
        Button {
            model.thermalOpen = true
            if boost.running { model.mainTab = .fans }
        } label: {
            HStack(spacing:7) {
                Image(systemName:"thermometer.medium").foregroundColor(mint)
                Text("Thermals").fontWeight(.semibold)
                Text(degrees(s.hardware.average)).foregroundColor(muted)
                    .frame(width:59,alignment:.trailing)
                if let rpm = s.hardware.fans.max() {
                    Image(systemName:"fanblades.fill").foregroundColor(boost.running ? mint : muted)
                    Text(String(rpm) + " RPM").foregroundColor(muted)
                        .frame(width:75,alignment:.leading).help("Measured speed of the fastest fan. Click to see all fans and their targets.")
                }
                Spacer(minLength:1)
                Text(s.scale < 100 ? "Pacing × \(s.scale)%" : s.pressure.rawValue)
                    .foregroundColor(s.scale < 100 || [.serious,.critical].contains(s.pressure) ? .orange : mint)
                Image(systemName:"chevron.right").font(.caption2).foregroundColor(muted)
            }.font(.system(size:12)).monospacedDigit().lineLimit(1)
                .frame(height:22).contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.top,10)
            .help("Open Thermals to inspect each fan, choose a cooling profile and see the hottest GPU reading.")
    }
}

struct CurvePlot: View {
    let low:Int, high:Int, start:Int, end:Int
    let value:Double?
    var body:some View {
        VStack(spacing:6) {
            Canvas { context,size in
                let x:(Double)->CGFloat = { t in 5 + min(1,max(0,(t-35)/65))*(size.width-10) }
                let y:(Double)->CGFloat = { pct in 6 + (1-pct/100)*(size.height-12) }
                for level in [0.0,50,100] {
                    var guide = Path()
                    guide.move(to:.init(x:0,y:y(level)))
                    guide.addLine(to:.init(x:size.width,y:y(level)))
                    context.stroke(guide,with:.color(.white.opacity(0.16)),style:.init(lineWidth:1,dash:[2,4]))
                }
                var curve = Path()
                let a = CGPoint(x:x(Double(start)),y:y(Double(low)))
                let b = CGPoint(x:x(Double(end)),y:y(Double(high)))
                curve.move(to:.init(x:x(35),y:low==100 ? a.y : y(0)))
                if low != 100 { curve.addLine(to:.init(x:a.x,y:y(0))) }
                curve.addLine(to:a); curve.addLine(to:b); curve.addLine(to:.init(x:x(100),y:b.y))
                var area = curve
                area.addLine(to:.init(x:x(100),y:y(0)))
                area.addLine(to:.init(x:x(35),y:y(0)))
                area.closeSubpath()
                context.fill(area,with:.linearGradient(Gradient(colors:[mint.opacity(0.2),mint.opacity(0.01)]),
                    startPoint:.zero,endPoint:.init(x:0,y:size.height)))
                context.stroke(curve,with:.color(mint),style:.init(lineWidth:2,lineCap:.round,lineJoin:.round))
                for p in [a,b] {
                    context.fill(Path(ellipseIn:CGRect(x:p.x-2.75,y:p.y-2.75,width:5.5,height:5.5)),with:.color(.white))
                }
                if let t = value {
                    var marker = Path()
                    marker.move(to:.init(x:x(t),y:0)); marker.addLine(to:.init(x:x(t),y:size.height))
                    context.stroke(marker,with:.color(.orange),style:.init(lineWidth:1.5,dash:[3,2]))
                    let fraction = min(1,max(0,(t-Double(start))/Double(end-start)))
                    let at = t < Double(start) && low != 100 ? 0 : Double(low) + fraction * Double(high-low)
                    let dot = Path(ellipseIn:CGRect(x:x(t)-4,y:y(at)-4,width:8,height:8))
                    context.fill(dot,with:.color(.orange))
                    context.stroke(dot,with:.color(.black.opacity(0.6)),lineWidth:1)
                }
            }.frame(height:58)
            HStack {
                Text("Start  \(start)°C · \(low)%")
                Spacer()
                Text("\(end)°C · \(high)%  " + (low == 100 ? "Floor" : "Peak"))
            }.font(.system(size:11)).monospacedDigit().foregroundColor(muted)
        }.help(low == 100 ? "Orange marks the current GPU temperature. The line shows how much of each worker’s target remains as the Mac heats up." :
            "Orange marks the current GPU temperature. The mint line shows a percentage of the fan’s speed range. The early-start option can move the start point by 5°C.")
    }
}

private struct ThermalReadings: View {
    let hw: HardwareSample
    let pressure: Pressure
    var warning: Bool { pressure == .serious || pressure == .critical }
    var body: some View {
        VStack(spacing:11) {
            HStack(spacing:0) {
                metric("GPU AVERAGE",degrees(hw.average))
                    .help("Mean of \(hw.channels) valid GPU temperature readings")
                metric("HOTTEST GPU",degrees(hw.hottest))
                    .help("The highest valid GPU sensor reading. Choose Hottest GPU on the curve to react to the warmest area.")
                metric("PRESSURE",pressure.rawValue,pressure == .unknown ? muted : warning ? .orange : mint)
                    .help("macOS reports heat stress across the Mac. Serious or critical pressure ends an active boost and can reduce workload targets.")
            }
            Divider()
            if hw.fanCount == 0 {
                Label("No fans reported on this Mac",systemImage:"info.circle")
                    .foregroundColor(muted).font(.system(size:12)).frame(maxWidth:.infinity,alignment:.leading)
            } else {
                VStack(spacing:6) {
                    HStack(spacing:0) {
                        Text("FAN").frame(width:60,alignment:.leading)
                        Text("LIVE RPM").frame(width:88,alignment:.trailing)
                        Text("TARGET").frame(width:93,alignment:.trailing)
                        Text("CONTROL").frame(maxWidth:.infinity,alignment:.trailing)
                    }.font(.system(size:10,weight:.semibold)).tracking(0.5).foregroundColor(muted)
                    let count = hw.fanCount ?? 2
                    if count > 2 {
                        ScrollView { VStack(spacing:5) { fanRows(count) } }.frame(height:47)
                    } else { fanRows(count) }
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius:13).fill(.white.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius:13).stroke(.white.opacity(0.07)))
    }
    func metric(_ title:String,_ value:String,_ color:Color = .primary) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).font(.system(size:10,weight:.semibold)).tracking(0.5).foregroundColor(muted)
            Text(value).font(.system(size:20,weight:.semibold,design:.rounded))
                .monospacedDigit().foregroundColor(color).lineLimit(1).minimumScaleFactor(0.84)
        }.frame(width:122,height:44,alignment:.leading)
    }
    func fanRows(_ count:Int) -> some View {
        ForEach(0..<count,id:\.self) { i in
            let actual = hw.fans.indices.contains(i) ? String(hw.fans[i]) : "—"
            let mode = hw.owner(i)
            HStack(spacing:0) {
                HStack(spacing:6) {
                    Image(systemName:"fanblades.fill").foregroundColor(muted)
                    Text("\(i+1)").fontWeight(.medium)
                }.frame(width:60,alignment:.leading)
                Text(actual).fontWeight(.semibold).frame(width:88,alignment:.trailing)
                Text(hw.target(i).map(String.init) ?? "—").foregroundColor(muted)
                    .frame(width:93,alignment:.trailing)
                HStack(spacing:5) {
                    Circle().fill(mode == nil ? muted : mode == "Automatic" ? mint : Color.orange)
                        .frame(width:5,height:5)
                    Text(mode ?? "Unknown").font(.system(size:12,weight:.medium))
                }.frame(maxWidth:.infinity,alignment:.trailing)
            }.lineLimit(1).font(.system(size:13)).monospacedDigit().frame(height:20)
                .help("Live RPM is measured speed. Target is the requested speed. Automatic means macOS is in control. After stopping boost, check that all fans return to Automatic.")
                .accessibilityElement(children:.ignore)
                .accessibilityLabel("Fan \(i+1), \(actual) RPM, target \(hw.target(i).map(String.init) ?? "unavailable"), \(mode ?? "unknown control")")
        }
    }
}

struct ThermalPanel: View {
    @ObservedObject var model:Controller
    @ObservedObject var boost:BoostSession
    var fanPage:Bool? = nil
    var isFans:Bool { fanPage ?? (model.mainTab == .fans) }
    var status:CoolingStatus { model.snap.cooling ?? CoolingStatus() }
    var hw:HardwareSample { status.hardware }
    var policy:ThermalPolicy { model.thermal }
    var fan:BoostSettings { model.fanSettings }
    var body: some View {
        VStack(alignment:.leading,spacing:isFans && fan.showCurve && fan.preset == .custom ? 8 : 13) {
            if isFans {
                HStack {
                    Label(boost.running ? "Fan boost active" : hw.fanModes?.contains(1) == true ? "Manual control detected" : hw.fanModes?.isEmpty == false && hw.fanModes?.allSatisfy({ $0 == 0 }) == true ? "macOS controls the fans" : "Fan monitoring",systemImage:"fanblades.fill").font(.headline)
                    Spacer()
                    if boost.running {
                        Button("Return to macOS") { boost.stop() }.buttonStyle(.borderedProminent).tint(.orange)
                    }
                }
            }
            if fanPage != false { ThermalReadings(hw:hw,pressure:status.pressure) }
            if isFans {
                #if ENABLE_FAN_BOOST
                fans
                #else
                caption("Install the Fan Boost edition to apply a fixed RPM or a temperature curve.")
                #endif
            } else { pacing }
            if !model.message.isEmpty { Text(model.message).font(.caption).foregroundColor(.orange) }
        }.frame(width:394,alignment:.leading)
    }
    func caption(_ text:String) -> some View {
        Text(text).font(.system(size:12)).foregroundColor(muted)
            .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
    }
    func field(_ title:String,_ value:Binding<Int>,_ range:ClosedRange<Int>,_ suffix:String,_ instruction:String) -> some View {
        HStack(spacing:8) {
            Text(title).font(.system(size:12))
            Spacer()
            Text(String(value.wrappedValue)+suffix).monospacedDigit()
                .font(.system(size:12,weight:.semibold)).frame(width:80,alignment:.trailing)
            Stepper(title,value:value,in:range).controlSize(.small).labelsHidden()
        }.frame(height:21).help(instruction)
    }
    func plot(_ label:String,_ low:Int,_ high:Int,_ start:Int,_ end:Int) -> some View {
        VStack(spacing:7) {
            HStack {
                Text(label).font(.system(size:12,weight:.semibold))
                Spacer()
                Circle().fill(.orange).frame(width:6,height:6)
                Picker("Temperature source",selection:model.thermalField(\.source)) {
                    ForEach(TemperatureSource.allCases,id:\.self) { item in Text(item.rawValue).tag(item) }
                }.labelsHidden().controlSize(.small).frame(width:121)
                    .help("Choose the GPU average for a steadier signal or the hottest reading for earlier intervention. Both curves use this setting.")
            }
            CurvePlot(low:low,high:high,start:start,end:end,value:hw.temperature(policy.source))
        }.padding(.horizontal,13).padding(.vertical,10)
            .background(RoundedRectangle(cornerRadius:11).fill(.white.opacity(0.045)))
    }
    @ViewBuilder var pacing: some View {
        ProfilePicker(label:"Workload pacing",selection:model.thermalField(\.profile))
        HStack {
            Text(status.reason).fontWeight(.medium)
            Spacer()
            Text("\(status.scale)% of target").foregroundColor(mint).monospacedDigit()
                .frame(width:119,alignment:.trailing)
        }.font(.system(size:13)).lineLimit(1).frame(height:18)
            .help("The percentage is applied to each eligible worker’s target after priorities are allocated.")
        if let c = policy.curve {
            plot("Workload target",100,c.floor,c.start,c.end)
        }
        if policy.profile == .monitor {
            caption("Monitoring leaves workload targets unchanged. Choose Auto to ease GPU work when macOS reports serious or critical thermal pressure.")
        } else {
            VStack(spacing:7) {
                if policy.profile == .custom {
                    field("Start reducing",model.thermalField(\.start),40...min(90,policy.end-5),"°C","Choose when to begin reducing the GPU time requested by cooperating workers.")
                    field("Reach minimum",model.thermalField(\.end),(policy.start+5)...100,"°C","At this temperature the curve reaches the minimum share set below.")
                    field("Minimum share of target",model.thermalField(\.floor),10...95,"%","This scales each workload’s target. For example, 50% of a 60% target leaves 30%. Thermal pressure can lower it further.")
                }
                field("Wait before recovery",model.thermalField(\.recovery),3...60," s","Choose how long to wait after cooling before restoring workload targets.")
                Toggle("Include protected apps",isOn:model.thermalField(\.includeProtected))
                    .font(.system(size:12)).frame(maxWidth:.infinity,alignment:.leading)
                    .help("Allow thermal pacing to reduce even apps marked Keep at full speed. Leave unchecked to keep them exempt.")
            }
            caption("macOS thermal pressure can reduce targets further. Recovery adds 5 points every 2 seconds. Off disables pacing.")
        }
        #if ENABLE_FAN_BOOST
        if boost.running { boostControls }
        #else
        caption("Fan monitoring is read-only in the standard edition.")
        #endif
    }
    #if ENABLE_FAN_BOOST
    private var fixed: Bool { boost.running ? boost.fixedRPM != nil : !fan.showCurve }
    private var entry: String { model.rpmDraft ?? fan.fixedRPM.map(String.init) ?? "" }
    private var parsed: Int? { BoostSettings.parseRPM(entry,in:hw.commonRPM) }
    private var dirty: Bool { parsed != fan.fixedRPM || model.rpmDraft != nil }
    private func saveRPM() {
        guard !boost.running, let rpm = parsed else { return }
        var saved = fan
        saved.fixedRPM = rpm
        saved.showCurve = false
        model.update { $0.boost = saved }
        if model.fanSettings.fixedRPM == rpm { model.rpmDraft = nil }
    }
    private func start() {
        guard blocked == nil, !boost.running else { return }
        if !fixed { boost.start(); return }
        guard let rpm = parsed else { return }
        if dirty { saveRPM() }
        guard model.fanSettings.fixedRPM == rpm else { return }
        boost.start(rpm:rpm)
    }
    var blocked: String? {
        if hw.fanCount == 0 { return "No controllable fans detected." }
        if hw.channels == 0 || hw.fans.isEmpty { return "Waiting for valid temperature and fan readings." }
        if ![Pressure.nominal,.fair].contains(status.pressure) { return "Unavailable at the current thermal pressure." }
        if !hw.canBoost { return "Check automatic mode and fan support." }
        if fixed && hw.commonRPM == nil { return "No shared RPM range is available." }
        if fixed && parsed == nil { return entry.isEmpty ? "Enter a target RPM" : "Enter a whole number in range" }
        return nil
    }
    func action(_ text:String,_ color:Color) -> some View {
        Text(text).font(.system(size:12,weight:.semibold)).foregroundColor(Color(white:0.07))
            .frame(minWidth:133,minHeight:31).background(RoundedRectangle(cornerRadius:8).fill(color))
            .contentShape(Rectangle())
    }
    var boostControls: some View {
        let normalStop = boost.status == "Fan boost off" || boost.status == "Off · returned to macOS"
        let message = normalStop ? blocked ?? (fixed ? "Hold until stopped" : "Run for 30 minutes") : boost.status
        let neutral = normalStop && (blocked == nil || (entry.isEmpty && hw.canBoost))
        return HStack(spacing:10) {
            VStack(alignment:.leading,spacing:4) {
                Text(message).foregroundColor(boost.running ? mint : neutral ? .primary : .orange)
                    .font(.system(size:12,weight:.semibold)).monospacedDigit()
                    .lineLimit(2).minimumScaleFactor(0.92).help(message)
                if !boost.running && neutral {
                    Text("Requires administrator approval").font(.system(size:11)).foregroundColor(muted)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
            if boost.running {
                Image(systemName:"fanblades.fill").foregroundColor(mint)
            } else {
                Button { start() } label: { action(fixed ? "Apply fixed RPM…" : "Start curve…",mint) }
                    .buttonStyle(.plain).disabled(blocked != nil).opacity(blocked == nil ? 1 : 0.5)
                    .help(blocked ?? (fixed ? "After approval, raise each fan to this RPM until stopped. Faster fans stay under macOS control." : "Authorize a 30-minute curve. Fans speed up only when the curve requests more cooling."))
            }
        }.frame(height:42).padding(.vertical,7).padding(.horizontal,12)
            .background(RoundedRectangle(cornerRadius:11).fill(.white.opacity(0.065)))
    }
    @ViewBuilder var fixedEditor: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Minimum speed for all fans").font(.system(size:13,weight:.semibold))
                Spacer()
                if let range = hw.commonRPM {
                    Text("\(String(range.lowerBound))–\(String(range.upperBound)) RPM").foregroundColor(muted)
                        .font(.system(size:12)).monospacedDigit()
                }
            }
            HStack(spacing:10) {
                TextField("Enter RPM",text:Binding(get:{ entry },set:{ model.rpmDraft = $0 }))
                    .textFieldStyle(.roundedBorder).font(.system(size:20,weight:.medium,design:.rounded))
                    .monospacedDigit().frame(width:138)
                    .accessibilityLabel("Target RPM").onSubmit { start() }
                    .help("Type a whole number in the range shared by all fans. Return applies the target after administrator approval.")
                Text("RPM").foregroundColor(muted)
                Spacer()
            }.disabled(boost.running)
            Group {
            if boost.running {
                caption("Return to macOS before editing. Measured RPM can vary slightly around the target.")
            } else if let rpm = parsed {
                let high = zip(hw.fans,hw.fanTargets ?? []).filter { max($0,$1) >= rpm }.count
                caption(high == hw.fans.count ?
                    "Already at or above this target. The hold waits for speeds to fall. It never slows a fan." :
                    high > 0 ? "Only slower fans will speed up. Faster fans stay with macOS." :
                    "Slower fans speed up. Faster fans stay under macOS control.")
            } else {
                caption("Enter a speed within the range above.")
            }
            }.frame(height:34,alignment:.topLeading)
        }.padding(14).background(RoundedRectangle(cornerRadius:12).fill(.white.opacity(0.055)))
    }
    var curveSummary: String {
        guard let degrees = hw.temperature(policy.source) else { return "Waiting for GPU temperature." }
        let percent = boost.running ? boost.requested : fan.percent(temperature:degrees,sustained:false)
        let targets = hw.curveTargets(percent)
        guard percent > 0 else { return "Below the start temperature. macOS keeps control." }
        guard !targets.isEmpty else { return "Fan targets are unavailable." }
        let value = Set(targets).count == 1 ? String(targets[0]) : targets.map(String.init).joined(separator:" / ")
        let label = boost.running ? "Request" : "Preview"
        let need = targets.indices.contains { targets[$0] > max(hw.fans[$0],hw.target($0) ?? 0)+35 }
        if boost.running { return "\(label) · \(value) RPM. Live speeds are shown above." }
        return "\(label) · \(value) RPM. " + (need ? "Start curve to raise fan speed." : "Current cooling already meets this request.")
    }
    @ViewBuilder var curveEditor: some View {
        ProfilePicker(label:"Fan profile",selection:model.fanField(\.preset))
        let c = fan.points
        plot("Fan speed · % of range",40,c.2,c.0,c.1)
        if fan.preset == .custom {
            VStack(spacing:4) {
                field("Begin boost",model.fanField(\.start),45...min(85,fan.full-5),"°C","When to begin requesting higher fan speeds.")
                field("Reach peak",model.fanField(\.full),(fan.start+5)...95,"°C","The requested speed increases until this temperature.")
                field("Peak boost",model.fanField(\.peak),60...100,"%","The maximum share of each fan’s range between its minimum and maximum RPM.")
            }
        }
        Toggle("Start 5°C earlier after 5 s at ≥80% GPU load",isOn:model.fanField(\.anticipate))
            .font(.system(size:12)).help("The preview uses the current temperature. Active curves smooth temperature changes and can start earlier under sustained load.")
        Text(curveSummary).font(.system(size:12)).foregroundColor(muted).monospacedDigit()
            .lineLimit(2,reservesSpace:true).frame(maxWidth:.infinity,alignment:.leading)
    }
    @ViewBuilder var fans: some View {
        HStack(spacing:4) {
            ForEach([false,true],id:\.self) { curve in
                Button { model.fanField(\.showCurve).wrappedValue = curve } label: {
                    Text(curve ? "Temperature curve" : "Fixed RPM").font(.system(size:12,weight:.semibold))
                        .frame(maxWidth:.infinity,minHeight:26)
                        .background(RoundedRectangle(cornerRadius:6).fill(.white.opacity(fixed != curve ? 0.16 : 0)))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(fixed != curve ? .isSelected : [])
                    .help(curve ? "Choose how fan speed rises with GPU temperature for up to 30 minutes." :
                          "Type one RPM for every fan. A hold runs until stopped or a safety condition ends it.")
            }
        }.padding(3).background(RoundedRectangle(cornerRadius:8).fill(.white.opacity(0.065)))
            .disabled(boost.running)
        if fixed { fixedEditor } else { curveEditor }
        boostControls
        if fixed {
            caption("Experimental. Holds end on Return to macOS, quit, sleep or a safety stop. Check for Automatic on every fan.")
        } else {
            caption("Experimental. Only raises speed. Use Return to macOS to end the curve. Check for Automatic above.")
        }
    }
    #endif
}
