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
            section("MENU BAR")
            VStack(spacing:3) {
                Picker("Show",selection:$model.readout) {
                    ForEach(MenuReadout.allCases,id:\.self) { option in Text(option.rawValue).tag(option) }
                }.padding(.bottom,6)
                let hardware = model.snap.cooling?.hardware ?? HardwareSample()
                let columns = model.readout.columns(load:model.snap.load,cpuLoad:model.cpuLoad ?? model.cpuHistory.last,hardware:hardware)
                let icon = model.readout.showsFans && !hardware.fans.isEmpty ? Rotor.image(0) : NSImage(systemSymbolName:"cpu",accessibilityDescription:"Processor")!
                Image(nsImage:MenuBarLayout(columns).image(columns:columns,icon:icon))
                    .frame(maxWidth:.infinity,minHeight:40).background(.black.opacity(0.25),in:RoundedRectangle(cornerRadius:7))
                    .accessibilityLabel(MenuReadout.details(model.snap,cpuLoad:model.cpuLoad))
                Divider().padding(.vertical,4)
                Toggle("Animate fan",isOn:$model.animateFan).toggleStyle(.switch).controlSize(.small)
                    .frame(maxWidth:.infinity,alignment:.leading).disabled(!model.readout.showsFans)
                    .help("Animate the fan beside the RPM reading. macOS Reduce Motion keeps the icon still.")
            }.padding(12).background(RoundedRectangle(cornerRadius:12).fill(.white.opacity(0.055)))
            Text("Changes are saved immediately. The menu bar refreshes when you close this panel.")
                .font(.system(size:12)).foregroundColor(muted).fixedSize(horizontal:false,vertical:true)
            if !model.message.isEmpty { Text(model.message).font(.caption).foregroundColor(.orange) }
            section("DATA SOURCES & HELP").padding(.top,8)
            VStack(spacing:2) {
                row("Choose ComfyUI progress log…","waveform.path.ecg","Read new iteration estimates and pacing messages from a local server log.") { model.chooseRenderLog() }
                if !model.renderLog.path.isEmpty {
                    Button("Disconnect " + URL(fileURLWithPath:model.renderLog.path).lastPathComponent) { model.setRenderLog("") }.font(.caption)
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
