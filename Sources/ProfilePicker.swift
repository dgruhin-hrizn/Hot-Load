import SwiftUI

// Give each choice its own hover and VoiceOver help, even when it isn't selected.
protocol GuidedChoice: CaseIterable, Hashable, RawRepresentable where RawValue == String {
    var instruction: String { get }
}

extension Mode: GuidedChoice {
    var instruction: String {
        switch self {
        case .auto: return "Start here. Active apps share idle capacity. A single cooperating app gets its full budget up to its maximum."
        case .adaptive: return "Set a token goal in an app’s ••• menu. With live rate data, the coordinator adjusts priorities to help it meet the goal."
        case .off: return "Release workload limits and keep monitoring. Use Fans → Return to macOS separately to end a fan session."
        }
    }
}
extension CoolingProfile: GuidedChoice {
    var instruction: String {
        switch self {
        case .monitor: return "Show live temperatures and fan speeds without slowing any work."
        case .automatic: return "Let macOS thermal pressure trigger workload limits. This also works on fanless Macs."
        case .quiet: return "Begin reducing work at 60°C and reach 40% of the normal target at 80°C."
        case .sustained: return "Allow more throughput during long jobs. Reduction starts at 75°C and reaches 65% of the normal target at 90°C."
        case .custom: return "Set when to start reducing work, when to reach the minimum and how much of each target to keep."
        }
    }
}
extension FanPreset: GuidedChoice {
    var instruction: String {
        let range = BoostSettings(preset:self).points
        switch self {
        case .custom: return "Choose the start temperature, peak temperature and maximum share of each fan’s RPM range. Choose Start curve to apply it."
        default: return "The curve starts at \(range.0)°C and reaches peak speed at \(range.1)°C. Choose Start curve to apply it."
        }
    }
}

struct ProfilePicker<Choice: GuidedChoice>: View {
    let label: String
    @Binding var selection: Choice
    var body: some View {
        let items = Array(Choice.allCases)
        HStack(spacing:2) {
            ForEach(items,id:\.self) { option in
                let selected = selection == option
                Button { if !selected { selection = option } } label: {
                    Text(option.rawValue)
                        .font(.system(size:12,weight:selected ? .semibold : .medium))
                        .foregroundColor(selected ? .white : Color(white:0.78))
                        .lineLimit(1).minimumScaleFactor(0.9)
                        .frame(maxWidth:.infinity,minHeight:25)
                        .background(RoundedRectangle(cornerRadius:6)
                            .fill(.white.opacity(selected ? 0.145 : 0)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(option.instruction)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(3).background(RoundedRectangle(cornerRadius:8).fill(.white.opacity(0.065)))
            .accessibilityElement(children:.contain).accessibilityLabel(label)
    }
}
