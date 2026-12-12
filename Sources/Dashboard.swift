import SwiftUI
import AppKit
import Charts

enum DashboardPage:String,CaseIterable {
    case overview = "Overview", applications = "Applications", performance = "Performance"
    case automation = "Automation", cooling = "Cooling", diagnostics = "Diagnostics"
    var icon:String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .applications: return "app.connected.to.app.below.fill"
        case .performance: return "chart.xyaxis.line"
        case .automation: return "bolt.circle"
        case .cooling: return "fanblades"
        case .diagnostics: return "stethoscope"
        }
    }
}

struct Dashboard:View {
    @ObservedObject var model:Controller

    var body:some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:7) {
                Label("Hot Load",systemImage:"waveform.path.ecg").font(.title2.bold()).padding(.bottom,18)
                ForEach(DashboardPage.allCases,id:\.self) { page in
                    Button {
                        model.dashboardPage = page
                    } label: {
                        Label(page.rawValue,systemImage:page.icon).font(.system(size:14,weight:.medium))
                            .frame(maxWidth:.infinity,alignment:.leading).padding(10)
                            .background(model.dashboardPage == page ? mint.opacity(0.15) : .clear,in:RoundedRectangle(cornerRadius:8))
                            .foregroundColor(model.dashboardPage == page ? mint : .primary)
                    }.buttonStyle(.plain).accessibilityAddTraits(model.dashboardPage == page ? .isSelected : [])
                }
                Spacer()
                Label(MenuActivity(model.snap).rawValue,systemImage:MenuActivity(model.snap).symbol).foregroundColor(mint)
                Text("Hot Load " + (Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""))
                    .foregroundColor(.secondary).font(.caption)
            }.padding(18).frame(width:218).background(.white.opacity(0.035))
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    Text(model.dashboardPage.rawValue).font(.system(size:27,weight:.bold))
                    if !model.message.isEmpty { Text(model.message).foregroundColor(.orange) }
                    switch model.dashboardPage {
                    case .overview:
                        OverviewPanel(model:model,desktop:true)
                    case .applications:
                        Picker("Edit priorities",selection:$model.cpuPage) {
                            Text("GPU").tag(false)
                            Text("CPU").tag(true)
                        }.pickerStyle(.segmented).frame(width:280)
                        ForEach(Array(model.policy.apps.enumerated()),id:\.element.id) { index,app in
                            AppRow(model:model,app:app,color:palette[index])
                        }
                        Button("Include installed apps…") { model.chooseIncludedApp() }
                        Connections(model:model)
                    case .performance:
                        MemoryPanel(model:model)
                        SessionPanel(model:model,desktop:true)
                    case .automation: AutomationPanel(model:model)
                    case .cooling:
                        HStack(alignment:.top,spacing:18) {
                            VStack(alignment:.leading) {
                                Text("Fan control").font(.headline)
                                ThermalPanel(model:model,boost:model.boost,fanPage:true)
                            }
                            VStack(alignment:.leading) {
                                Text("Thermal limits").font(.headline)
                                ThermalPanel(model:model,boost:model.boost,fanPage:false)
                            }
                        }
                    case .diagnostics:
                        Connections(model:model)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(26)
            }.id(model.dashboardPage)
        }.frame(minWidth:1110,minHeight:625)
            .background(Color(red:0.085,green:0.098,blue:0.13)).preferredColorScheme(.dark)
    }
}

extension AppDelegate {
    func showDashboard() {
        popover.performClose(nil)
        if dashboard == nil {
            let host = NSHostingController(rootView:Dashboard(model:controller))
            let window = NSWindow(contentViewController:host)
            window.title = "Hot Load"
            window.styleMask = [.titled,.closable,.resizable,.miniaturizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width:1150,height:745))
            window.center()
            window.setFrameAutosaveName("Hot Load Dashboard")
            dashboard = window
        }
        NSApp.activate(ignoringOtherApps:true)
        dashboard?.makeKeyAndOrderFront(nil)
    }
}
