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
                    Text(verbatim: context.state.hostName ?? "Netcatty").lineLimit(1).font(.headline)
                    status(context.state)
                    preview(context.state)
                }
                Spacer()
                connectionCount(context.state)
            }
            .padding(16)
            .widgetURL(context.state.destination)
            .activityBackgroundTint(Color(white: 0.09))
            .foregroundStyle(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.state.hostName ?? "Netcatty", systemImage: "terminal.fill").lineLimit(1).foregroundStyle(accent)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    connectionCount(context.state)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            status(context.state)
                            Spacer()
                            Text(context.attributes.started, style: .timer)
                                .monospacedDigit().multilineTextAlignment(.trailing).frame(width: 96)
                        }
                        preview(context.state)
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
            .widgetURL(context.state.destination)
            .keylineTint(accent)
        }
    }

    @ViewBuilder private func preview(_ state: NetcattyActivity.ContentState) -> some View {
        if let preview = state.preview, !preview.isEmpty {
            Text(verbatim: preview).font(.caption).lineLimit(2).foregroundStyle(.secondary)
        }
    }

    private func status(_ state: NetcattyActivity.ContentState) -> some View {
        Label(state.phase == .connected ? "已连接" : "Catty " + state.phase.rawValue,
              systemImage: state.phase.symbol)
            .font(.subheadline.weight(.medium)).foregroundStyle(accent)
    }

    private func connectionCount(_ state: NetcattyActivity.ContentState) -> some View {
        Label("\(state.connections)", systemImage: "rectangle.stack")
            .monospacedDigit().foregroundStyle(.mint)
    }
}
