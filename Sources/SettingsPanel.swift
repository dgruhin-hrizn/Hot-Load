import SwiftUI
import AppKit

struct SettingsPanel: View {
    @ObservedObject var model: Controller
    func section(_ title:String) -> some View {
        Text(title).font(.system(size:11,weight:.semibold)).tracking(0.7).foregroundColor(muted)
    }
    func row(_ title:String,_ icon:String,_ hint:String,_ action:@escaping ()->Void) -> some View {
        Button(action:action) {
            HStack(spacing:10) {
                Image(systemName:icon).frame(width:18).foregroundColor(mint)
                Text(title)
                Spacer()
                Image(systemName:"chevron.right").font(.caption2).foregroundColor(muted)
            }.frame(height:29).contentShape(Rectangle())
        }.buttonStyle(.plain).help(hint)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            MenuEditor(model:model)
            if !model.message.isEmpty { Text(model.message).font(.caption).foregroundColor(.orange) }
            section("DATA SOURCES & HELP").padding(.top,8)
            VStack(spacing:2) {
                row("Choose ComfyUI progress log…","waveform.path.ecg","Read new iteration estimates and pacing messages from a local server log.") { model.chooseRenderLog() }
                if !model.renderLog.path.isEmpty {
                    Button("Disconnect " + URL(fileURLWithPath:model.renderLog.path).lastPathComponent) { model.setRenderLog("") }.font(.caption)
                }
                row("Pacing diagnostics","stethoscope","Check which workers actually paused while jobs overlapped.") {
                    model.dashboardPage = .diagnostics
                    model.openDashboard?()
                }
                row("Open integration guide","book","Read the setup instructions bundled with the app.") {
                    if let file = Bundle.main.url(forResource:"Guide",withExtension:"txt") { NSWorkspace.shared.open(file) }
                }
                row("Privacy and permissions","hand.raised","See local files, network checks and removal instructions.") {
                    if let file = Bundle.main.url(forResource:"PRIVACY",withExtension:"md") {
                        NSWorkspace.shared.open([file],withApplicationAt:URL(fileURLWithPath:"/System/Applications/TextEdit.app"),configuration:NSWorkspace.OpenConfiguration())
                    }
                }
                row("Show settings folder","folder","Reveal policy.json and live coordinator status in Finder.") {
                    NSWorkspace.shared.open(model.store.root)
                }
            }
            Divider()
            HStack {
                Text("Hot Load " + (Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""))
                    .foregroundColor(muted).font(.caption)
                Spacer()
                Button("Quit Hot Load") { NSApp.terminate(nil) }.keyboardShortcut("q")
                    .help("Stop fan control first and check that every fan says Automatic before quitting.")
            }
        }.font(.system(size:13))
    }
}

struct MenuEditor: View {
    @ObservedObject var model:Controller
    private let rowHeight:CGFloat = 29

    var body:some View {
        let layout = MenuBarLayout(model.readout,snapshot:model.snap,cpuLoad:model.cpuLoad ?? model.cpuHistory.last)
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("Menu bar").font(.headline)
                Spacer()
                Text("\(Int(layout.statusItemWidth)) pt").monospacedDigit().foregroundColor(muted)
            }
            HStack(spacing:4) {
                ForEach(MenuReadout.Profile.allCases,id:\.self) { profile in
                    let preset = MenuReadout(profile)
                    let selected = model.readout == preset
                    Button { model.readout = preset } label: {
                        Text(profile.rawValue).fontWeight(.medium)
                            .frame(maxWidth:.infinity,minHeight:26)
                            .background(selected ? mint.opacity(0.16) : Color.clear,in:RoundedRectangle(cornerRadius:7))
                            .foregroundColor(selected ? mint : muted)
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    .help(preset.visible.map(\.rawValue).joined(separator:", ") + (preset.showsFans ? " · " + preset.fanMode.rawValue : ""))
                }
            }.padding(3).background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:9))
            let icon = layout.speeds.isEmpty ? NSImage(systemSymbolName:"cpu",accessibilityDescription:"Processor") ?? Rotor.image(0) : Rotor.image(0)
            Image(nsImage:layout.image(icon:icon)).frame(maxWidth:.infinity,minHeight:38)
                .background(.black.opacity(0.25),in:RoundedRectangle(cornerRadius:8))
                .accessibilityLabel(MenuReadout.details(model.snap,cpuLoad:model.cpuLoad))
            Text("Drag the handles to reorder. Close the panel to see changes.").font(.caption).foregroundColor(muted)
            VStack(spacing:0) {
                ForEach(model.readout.order,id:\.self) { metric in
                    metricRow(metric,layout:layout)
                }
            }
            Toggle("Animate fan",isOn:$model.animateFan).toggleStyle(.switch).controlSize(.small)
                .disabled(!model.readout.showsFans).help("Animation follows the fastest displayed fan and respects Reduce Motion.")
        }
    }

    private func metricRow(_ metric:MenuReadout.Metric,layout:MenuBarLayout) -> some View {
        let shown = !model.readout.hidden.contains(metric)
        let dragging = model.draggedMetric == metric
        return HStack(spacing:8) {
            Image(systemName:"line.3.horizontal").foregroundColor(muted)
                .frame(width:26,height:rowHeight).contentShape(Rectangle())
                .help("Drag up or down to move " + metric.rawValue)
                .gesture(DragGesture(minimumDistance:2,coordinateSpace:.global)
                    .onChanged { value in
                        model.draggedMetric = metric
                        model.dragOffset = value.translation.height
                    }.onEnded { value in
                        model.draggedMetric = nil
                        model.dragOffset = 0
                        model.readout.move(metric,by:Int((value.translation.height / rowHeight).rounded()))
                    })
            Toggle(metric.rawValue,isOn:Binding(get:{ shown },set:{ _ in model.readout.toggle(metric) }))
                .toggleStyle(.checkbox).disabled(shown && model.readout.visible.count == 1)
                .accessibilityAction(named:"Move up") { model.readout.move(metric,by:-1) }
                .accessibilityAction(named:"Move down") { model.readout.move(metric,by:1) }
            Spacer()
            if metric == .fans {
                Picker("Fan readings",selection:$model.readout.fanMode) {
                    ForEach(MenuReadout.FanMode.allCases,id:\.self) { mode in Text(mode.rawValue).tag(mode) }
                }.labelsHidden().frame(width:108).disabled(!shown)
            } else if metric == .activity {
                Menu {
                    ForEach(MenuActivity.allCases,id:\.self) { state in
                        Label(state.rawValue,systemImage:state.symbol)
                    }
                } label: { Label(layout.activity.rawValue,systemImage:layout.activity.symbol) }
                    .fixedSize().help("A half-filled circle means only some limits have a recent pause. The pause icon means all do. Hover over Hot Load to check each resource.")
            } else if metric == .temperature {
                Text(layout.pressure.rawValue + " pressure").font(.caption).foregroundColor(muted)
                    .help("Thermometer fill follows macOS thermal pressure. A triangle means critical pressure.")
            }
        }.frame(height:rowHeight)
            .background(dragging ? Color(white:0.22) : .clear,in:RoundedRectangle(cornerRadius:6))
            .offset(y:dragging ? model.dragOffset : 0).zIndex(dragging ? 1 : 0)
    }
}
