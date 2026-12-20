import ActivityKit
import WidgetKit
import SwiftUI

@main
struct NetcattyWidgets: Widget {
    private let accent = Color(red: 1, green: 0.55, blue: 0.34)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NetcattyActivity.self) { context in
            HStack(spacing: 14) {
                Image(systemName: "terminal.fill").font(.title).foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Netcatty").font(.headline)
                    status(context.state)
                }
                Spacer()
                connectionCount(context.state)
            }
            .padding(16)
            .activityBackgroundTint(Color(white: 0.09))
            .foregroundStyle(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("Netcatty", systemImage: "terminal.fill").foregroundStyle(accent)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    connectionCount(context.state)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        status(context.state)
                        Spacer()
                        Text(context.attributes.started, style: .timer)
                            .monospacedDigit().multilineTextAlignment(.trailing).frame(width: 96)
                    }
                }
            } compactLeading: {
                Image(systemName: "terminal.fill").foregroundStyle(.mint)
            } compactTrailing: {
                Label(context.state.phase.rawValue, systemImage: context.state.phase.symbol)
                    .font(.caption2.bold()).foregroundStyle(accent)
            } minimal: {
                Image(systemName: context.state.phase.symbol).foregroundStyle(accent)
            }
            .keylineTint(accent)
        }
    }

    private func status(_ state: NetcattyActivity.ContentState) -> some View {
        Label(state.phase == .connected ? "SSH 已连接" : "Catty " + state.phase.rawValue,
              systemImage: state.phase.symbol)
            .font(.subheadline.weight(.medium)).foregroundStyle(accent)
    }

    private func connectionCount(_ state: NetcattyActivity.ContentState) -> some View {
        Label("\(state.connections)", systemImage: "rectangle.stack")
            .monospacedDigit().foregroundStyle(.mint)
    }
}
