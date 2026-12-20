import SwiftUI

struct CattyLimits: View {
    @AppStorage("catty.maxIterations") private var maxIterations = 12
    @AppStorage("catty.timeout") private var timeout = 30

    var body: some View {
        Form {
            Section {
                Stepper(value: $maxIterations, in: 2...30) {
                    Text("最多 \(maxIterations) 步").monospacedDigit()
                }.accessibilityIdentifier("catty.maxIterations")
                Slider(value: Binding(get: { Double(maxIterations) }, set: { maxIterations = Int($0.rounded()) }),
                       in: 2...30, step: 1)
                    .accessibilityLabel("诊断步数上限").accessibilityValue("\(maxIterations) 步")
            } header: {
                Text("单次提问的诊断步数")
            } footer: {
                Text("可设为 2 到 30 步。Catty 根据每一步的结果决定下一步，信息足够时会提前回答。自选任务按所选主机和检查项计算步数。")
            }
            Section {
                Stepper(value: $timeout, in: 5...120) {
                    Text("每步 \(timeout) 秒").monospacedDigit()
                }.accessibilityIdentifier("catty.timeout")
                Slider(value: Binding(get: { Double(timeout) }, set: { timeout = Int($0.rounded()) }),
                       in: 5...120, step: 1)
                    .accessibilityLabel("单步超时").accessibilityValue("\(timeout) 秒")
            } header: {
                Text("单步执行超时")
            } footer: {
                Text("可设为 5 到 120 秒。这个时间用于等待单次命令返回。更改在下次提问时生效。")
            }
            Section {
                Button("恢复默认值") { maxIterations = 12; timeout = 30 }
                    .disabled(maxIterations == 12 && timeout == 30)
            } footer: {
                Text("默认最多 12 步，每步 30 秒。执行模式在各个 SSH 对话中单独选择。")
            }
        }
        .navigationTitle("Catty 排查设置").navigationBarTitleDisplayMode(.inline)
    }
}
