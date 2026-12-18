import SwiftUI

/// 夜阑主题下的外观设置：明暗（跟随系统 / 日间 / 夜间）。
struct YelanAppearanceSettings: View {
    @AppStorage(YelanAppearance.defaultsKey) private var appearance = YelanAppearance.system.rawValue

    var body: some View {
        Picker("夜阑明暗", selection: $appearance) {
            ForEach(YelanAppearance.allCases) { mode in
                Text(mode.title).tag(mode.rawValue)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("yelan.appearance")
        .accessibilityValue(YelanAppearance.stored(appearance).title)
    }
}
