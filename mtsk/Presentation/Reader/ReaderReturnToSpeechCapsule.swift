import SwiftUI

/// 自由翻看时的底部胶囊（对标番茄小说的“原进度 | 从本页听”）：
/// 左边回到正在朗读的位置并继续跟随，右边从当前看到的这一页重新开始听。
/// 在线与本地阅读器共用同一个组件，定位方式由调用方决定。
struct ReaderReturnToSpeechCapsule: View {
    let onReturn: () -> Void
    let onListenFromHere: () -> Void
    var returnAccessibilityIdentifier = "reader.speech.returnToSpeech"
    var listenAccessibilityIdentifier = "reader.speech.listenFromPage"

    private let capsuleHeight: CGFloat = 32

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onReturn) {
                Label("原进度", systemImage: "arrow.uturn.backward")
                    .padding(.horizontal, 12)
                    .frame(height: capsuleHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(returnAccessibilityIdentifier)
            .accessibilityHint("跳到正在朗读的位置并继续跟随")

            Rectangle()
                .fill(Color.white.opacity(0.35))
                .frame(width: 1, height: 14)

            Button(action: onListenFromHere) {
                Label("从本页听", systemImage: "headphones")
                    .padding(.horizontal, 12)
                    .frame(height: capsuleHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(listenAccessibilityIdentifier)
            .accessibilityHint("从当前看到的这一页开始听")
        }
        .appChromeFont(size: 13, weight: .medium)
        .labelStyle(CompactSpeechLabelStyle())
        .foregroundStyle(.white)
        // iOS 26：深色调的玻璃（白字在浅色/带图案的页面上也看得清）；低版本是不透明深灰。
        .appGlass(
            in: Capsule(),
            tint: Color.black.opacity(0.5),
            fallback: Color(white: 0.16).opacity(0.94),
            interactive: true,
            opaqueFallback: Color(white: 0.16)
        )
        .shadow(color: .black.opacity(0.15), radius: 6, y: 1)
    }
}

/// 胶囊里图标和文字之间只留 4pt，比默认的 Label 紧凑。
struct CompactSpeechLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 12, weight: .medium))
            configuration.title
        }
    }
}
