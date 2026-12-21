import ActivityKit
import SwiftUI
import WidgetKit

@main
struct MeshWidgets: WidgetBundle {
    var body: some Widget { MeshActivityWidget() }
}

private extension ActivityViewContext where Attributes == MeshActivity {
    var display: MeshActivity.Presentation { .init(kind: attributes.kind, state: state, stale: isStale) }
}

@available(iOS 18.0, *)
private struct ActivityLayout<Full: View>: View {
    @Environment(\.activityFamily) private var family
    let display: MeshActivity.Presentation
    let full: Full
    var body: some View {
        if family == .small {
            VStack(alignment: .leading, spacing: 3) {
                Label(display.smallTitle, systemImage: display.symbol)
                    .font(.headline).foregroundStyle(display.stale ? .secondary : display.kind.bright)
                Text(display.smallDetail).font(.footnote).lineLimit(2).privacySensitive(display.kind == .talk)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else { full }
    }
}

private extension MeshActivity.Kind {
    var color: Color {
        switch self { // white text is readable on all of them
        case .help: Color(red: 0.75, green: 0.13, blue: 0.10)
        case .practice: Color(red: 0.62, green: 0.36, blue: 0)
        case .talk: Color(red: 0.05, green: 0.42, blue: 0.44)
        }
    }
    /// On the black of the Dynamic Island.
    var bright: Color {
        switch self {
        case .help: Color(red: 1, green: 0.45, blue: 0.40)
        case .practice: Color(red: 1, green: 0.70, blue: 0.30)
        case .talk: Color(red: 0.37, green: 0.82, blue: 0.81)
        }
    }
}

struct MeshActivityWidget: Widget {
    var body: some WidgetConfiguration {
        if #available(iOS 18.0, *) {
            return configuration.supplementalActivityFamilies([.small])
        } else {
            return configuration
        }
    }

    private var configuration: some WidgetConfiguration {
        ActivityConfiguration(for: MeshActivity.self) { c in
            Group {
                if #available(iOS 18.0, *) { ActivityLayout(display: c.display, full: full(c)) }
                else { full(c) }
            }.widgetURL(c.attributes.link)
        } dynamicIsland: { c in
            let tint = c.isStale ? Color.gray : c.attributes.kind.bright
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: c.display.symbol).font(.title2.bold()).foregroundStyle(tint).padding(.leading, 6).accessibilityHidden(true) }
                DynamicIslandExpandedRegion(.trailing) { number(c).font(.title2.bold()).foregroundStyle(tint).padding(.trailing, 6) }
                DynamicIslandExpandedRegion(.bottom) { words(c).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6) }
            } compactLeading: {
                Image(systemName: c.display.symbol).foregroundStyle(tint).accessibilityLabel(c.display.compactLabel)
            } compactTrailing: {
                number(c).foregroundStyle(tint)
            } minimal: {
                Image(systemName: c.display.symbol).foregroundStyle(tint).accessibilityLabel(c.display.compactLabel)
            }
            .widgetURL(c.attributes.link).keylineTint(tint)
        }
    }
    private func full(_ c: ActivityViewContext<MeshActivity>) -> some View {
        HStack(spacing: 14) {
            Image(systemName: c.display.symbol).font(.title2.bold()).frame(width: 40).accessibilityHidden(true)
            words(c)
            Spacer(minLength: 8)
            number(c).font(.title2.bold())
        }
        .foregroundStyle(.white).padding(16)
        .activityBackgroundTint(c.isStale ? Color(white: 0.23) : c.attributes.kind.color).activitySystemActionForegroundColor(.white)
    }
    private func words(_ c: ActivityViewContext<MeshActivity>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if c.attributes.kind == .practice { Text("PRACTICE").font(.caption.bold()) }
            Text(c.display.title).font(.headline).lineLimit(2)
            Text(c.display.detail).font(.subheadline).lineLimit(2)
        }
    }
    @ViewBuilder private func number(_ c: ActivityViewContext<MeshActivity>) -> some View {
        if c.isStale {
            Image(systemName: "iphone").accessibilityLabel(c.display.detail)
        } else if let p = c.display.phones {
            Label("\(p)", systemImage: "iphone").labelStyle(.titleAndIcon).accessibilityLabel(p == 1 ? "1 phone has it" : "\(p) phones have it")
        } else {
            Image(systemName: c.state.speaking ? "waveform" : "ear").accessibilityLabel(c.state.speaking ? "Talking" : "Listening")
        }
    }
}
