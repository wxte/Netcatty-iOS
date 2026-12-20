import ActivityKit
import WidgetKit
import SwiftUI

private typealias Snapshot = NetcattyActivity.ContentState

@main
struct NetcattyWidgets: Widget {
    private let accent = Color(red: 0.24, green: 0.83, blue: 0.64)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NetcattyActivity.self) { context in
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    icon(context.state, stale: context.isStale)
                    heading(context.state, stale: context.isStale)
                    Spacer(minLength: 0)
                    accessory(context.state, stale: context.isStale)
                }
                ActivityDetails(state: context.state, stale: context.isStale)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .widgetURL(context.state.destination)
            .activityBackgroundTint(Color(white: 0.09))
            .foregroundStyle(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 5) {
                            icon(context.state, stale: context.isStale)
                            Text("Netcatty").font(.caption.bold())
                        }.fixedSize()
                        icon(context.state, stale: context.isStale)
                    }.dynamicTypeSize(...DynamicTypeSize.xLarge)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    accessory(context.state, stale: context.isStale)
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 5) {
                        heading(context.state, stale: context.isStale)
                        ActivityDetails(state: context.state, stale: context.isStale)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                }
            } compactLeading: {
                Image(systemName: context.state.phase == .connected ? "terminal.fill" : "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(context.isStale ? Color.gray : Color.mint)
                    .dynamicTypeSize(...DynamicTypeSize.large)
                    .accessibilityLabel(context.state.phase == .connected ? "Netcatty" : "Catty")
            } compactTrailing: {
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: context.isStale ? "待更新" : context.state.compactStatus)
                        .font(.caption2.bold()).monospacedDigit().lineLimit(1).fixedSize()
                    icon(context.state, stale: context.isStale).font(.caption)
                }
                .dynamicTypeSize(...DynamicTypeSize.large)
                .foregroundStyle(context.isStale ? Color.gray : accent)
                .accessibilityLabel(spoken(context.state, stale: context.isStale))
            } minimal: {
                icon(context.state, stale: context.isStale)
                    .font(.caption.weight(.semibold))
                    .dynamicTypeSize(...DynamicTypeSize.large)
                    .accessibilityLabel(spoken(context.state, stale: context.isStale))
            }
            .widgetURL(context.state.destination)
            .keylineTint(accent)
        }
    }

    private func spoken(_ state: Snapshot, stale: Bool) -> String {
        if stale { return "状态待更新" }
        return state.phase == .connected ? "已连接 \(state.connections) 个会话" : state.status
    }

    private func icon(_ state: Snapshot, stale: Bool) -> some View {
        Image(systemName: stale ? "clock" : state.phase.symbol)
            .foregroundStyle(stale ? Color.gray : accent)
    }

    private func heading(_ state: Snapshot, stale: Bool) -> some View {
        Text(verbatim: stale ? "状态待更新" : state.status)
            .font(.headline).lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1)
    }

    @ViewBuilder private func accessory(_ state: Snapshot, stale: Bool) -> some View {
        if !stale, state.phase == .working, let start = state.workStarted {
            Text(start, style: .timer)
                .font(.caption.weight(.semibold)).monospacedDigit()
                .multilineTextAlignment(.trailing).lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: 78, alignment: .trailing).foregroundStyle(.mint)
        } else if !stale, state.connections > 0 {
            HStack(spacing: 4) {
                Image(systemName: "rectangle.stack").imageScale(.small)
                Text(verbatim: String(state.connections)).monospacedDigit()
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(.mint)
            .lineLimit(1).minimumScaleFactor(0.75)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("已连接 \(state.connections) 个会话")
        }
    }
}

private struct ActivityDetails: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let state: Snapshot
    let stale: Bool

    var body: some View {
        if stale {
            Text("打开 Netcatty 查看最新状态").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        } else {
            if let host = state.hostName, !host.isEmpty {
                Text(verbatim: host).font(.subheadline).lineLimit(1).truncationMode(.middle)
                    .privacySensitive()
            }
            if (state.phase == .working || state.phase == .approval), let step = state.detail {
                Text(verbatim: step).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            } else if state.phase == .finished, let preview = state.preview, !preview.isEmpty {
                Text(verbatim: preview).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? 1 : 2).privacySensitive()
            }
        }
    }
}
