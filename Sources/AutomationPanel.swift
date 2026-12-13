import SwiftUI

extension Controller {
    func saveRules(_ rules:[Rule]) {
        do {
            try store.write(rules,"rules.json")
            automation.rules = rules
            automation.lastCheck = .distantPast
            message = ""
            refresh()
        } catch { message = error.localizedDescription }
    }

    func choosePreset(_ preset:Preset) {
        draft.preset = preset
        if preset == .interactive || preset == .rendering {
            let preferred = preset == .interactive ? "omlx" : "comfyui"
            draft.favorite = policy.apps.first(where:{$0.id == preferred})?.id ?? policy.apps.first?.id
        }
    }
}

struct AutomationPanel:View {
    @ObservedObject var model:Controller
    private var rule:Rule { model.draft }
    private var needsApp:Bool { rule.trigger == .open || rule.trigger == .active }
    private var candidates:[Workload] { model.policy.apps.filter { rule.trigger != .open || $0.bundleID != nil } }
    private var invalid:Bool {
        if needsApp { return !candidates.contains(where:{$0.id == rule.workload}) }
        return rule.trigger == .schedule && rule.start == rule.end
    }

    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text("Apply a profile now or make it temporary with a rule. Temporary changes end when the condition clears. The first matching rule wins. Sharing mode Off suspends rules.")
                .foregroundColor(.secondary)
            VStack(alignment:.leading,spacing:12) {
                Picker("Profile",selection:Binding(get:{rule.preset},set:model.choosePreset)) {
                    ForEach(Preset.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                switch rule.preset {
                case .interactive,.rendering:
                    Picker("Favor at 75% on CPU and GPU",selection:$model.draft.favorite) {
                        ForEach(model.policy.apps) { Text($0.name).tag(Optional($0.id)) }
                    }
                case .custom: Text("Capture the current priorities, caps, protection, goals and thermal preferences when you add this rule.")
                case .quiet: Text("Slow cooperating GPU jobs as the Mac heats up. Fan ownership stays with the current controller.")
                case .balanced: Text("Divide CPU and GPU priority equally, keeping your existing limits.")
                case .full: Text("Temporarily disable all workload limits, including heat and memory pacing. Fan control is independent.")
                }
                if rule.preset != .custom {
                    Button("Apply now") {
                        model.update { $0 = rule.preset.apply(to:$0,favorite:rule.favorite,saved:nil) }
                    }.help("Replace the saved priorities or sharing mode. Matching rules still take precedence.")
                }
                Divider()
                Picker("When",selection:$model.draft.trigger) {
                    ForEach(Trigger.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                if needsApp {
                    if candidates.isEmpty { Text("Include an installed Mac app in Applications first.").foregroundColor(.orange) }
                    else {
                        Picker("Application",selection:$model.draft.workload) {
                            Text("Choose…").tag("")
                            ForEach(candidates) { Text($0.name).tag($0.id) }
                        }
                    }
                } else if rule.trigger == .schedule {
                    HStack {
                        Stepper("Start \(rule.start):00",value:$model.draft.start,in:0...23)
                        Stepper("End \(rule.end):00",value:$model.draft.end,in:0...23)
                    }
                }
                Button("Add rule") {
                    var saved = rule
                    saved.id = UUID()
                    saved.saved = rule.preset == .custom ? Checks.profile(model.policy) : nil
                    model.saveRules(model.automation.rules + [saved])
                }.disabled(invalid).buttonStyle(.borderedProminent)
            }.surface()
            VStack(alignment:.leading,spacing:8) {
                Toggle("Learn a relative token goal in Adaptive mode",isOn:Binding(get:{model.policy.relativeGoal != nil},set:{ flag in
                    model.update { $0.relativeGoal = flag ? 80 : nil }
                }))
                if let goal = model.policy.relativeGoal {
                    Stepper("Aim for \(goal)% of solo speed",value:Binding(get:{goal},set:{ n in model.update { $0.relativeGoal = n } }),in:10...100,step:5)
                    if model.policy.mode != .adaptive {
                        Button("Enable Adaptive mode") { model.update { $0.mode = .adaptive } }
                    }
                    if model.snap.mode == .adaptive && model.snap.learning == nil {
                        Text("Waiting for a connected worker without a manual goal.").foregroundColor(muted)
                    }
                    ForEach(model.policy.apps) { app in
                        if let state = model.snap.learning?[app.id] {
                            HStack {
                                Text(app.name).bold()
                                Text(state.message).monospacedDigit()
                                Spacer()
                                if let reference = model.snap.references?[app.id] {
                                    Text("Solo \(reference.formatted()) tok/s").foregroundColor(mint)
                                }
                            }
                        } else if let manual = app.goal {
                            Text("\(app.name) · Manual goal \(manual) tok/s").foregroundColor(muted)
                        }
                    }
                }
                Text("Requires eight stable solo samples tagged by the adapter for the same model, engine and phase. Manual goals take priority. Other workers keep their saved split.").foregroundColor(.secondary)
            }.surface()
            Text("Rules").font(.title2.bold())
            if model.automation.rules.isEmpty { Text("No automatic overrides. Your saved priorities apply.").foregroundColor(.secondary) }
            ForEach(model.automation.rules) { item in
                HStack {
                    Toggle("",isOn:Binding(get:{item.enabled},set:{ enabled in
                        var rules = model.automation.rules
                        if let index = rules.firstIndex(where:{$0.id == item.id}) { rules[index].enabled = enabled }
                        model.saveRules(rules)
                    })).labelsHidden().toggleStyle(.switch)
                    VStack(alignment:.leading) {
                        Text(item.preset.rawValue + ([Preset.interactive,.rendering].contains(item.preset) ? " · " + (item.favorite ?? "") : "")).bold()
                        Text(item.trigger.rawValue + (item.trigger == .schedule ? " · \(item.start):00 – \(item.end):00" : [.active,.open].contains(item.trigger) ? " · \(item.workload)" : ""))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if model.automation.current?.id == item.id { Text("Active").foregroundColor(mint) }
                    Button("Move first") { model.saveRules([item] + model.automation.rules.filter { $0.id != item.id }) }
                    Button("Remove") { model.saveRules(model.automation.rules.filter { $0.id != item.id }) }
                }.surface()
            }
        }
    }
}
