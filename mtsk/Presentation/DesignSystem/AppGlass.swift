import SwiftUI

/// iOS 26 「Liquid Glass」的统一入口。
///
/// 部署目标仍是 iOS 15：iOS 26 及以上用系统玻璃（可带主色），更低版本退回纯色/材质，
/// 版面尺寸完全一致，只有质感不同。各处只调这里的修饰符，不直接写 `glassEffect`，
/// 这样低版本兜底和以后统一调整都只改一处。
private struct AppGlassModifier<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    let tint: Color?
    let fallback: Color?
    let interactive: Bool
    let opaqueFallback: Color?

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            if let opaqueFallback {
                content.background(shape.fill(opaqueFallback))
            } else if let fallback {
                content.background {
                    ZStack {
                        Color(.secondarySystemBackground)
                        fallback
                    }
                    .compositingGroup()
                    .clipShape(shape)
                }
            } else {
                content.background(shape.fill(Color(.secondarySystemBackground)))
            }
        } else if #available(iOS 26.0, *) {
            if let tint {
                content.glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
            } else {
                content.glassEffect(.regular.interactive(interactive), in: shape)
            }
        } else if let fallback {
            content.background(shape.fill(fallback))
        } else {
            content.background(shape.fill(.ultraThinMaterial))
        }
    }
}

extension View {
    /// 给视图加上玻璃背景。
    /// - Parameters:
    ///   - shape: 玻璃的形状（胶囊、圆角矩形等）。
    ///   - tint: 彩色玻璃的主色；为 nil 时是普通玻璃。
    ///   - fallback: iOS 26 以下使用的填充色；为 nil 时用超薄材质。
    ///   - interactive: 按下时有系统的光效反馈（用于可点击的控件）。
    ///   - opaqueFallback: 开启「降低透明度」时使用的不透明实底；为 nil 时使用 `fallback` 叠在不透明系统次级底色上（无 `fallback` 则仅用系统次级底色）。
    func appGlass<S: Shape>(
        in shape: S,
        tint: Color? = nil,
        fallback: Color? = nil,
        interactive: Bool = false,
        opaqueFallback: Color? = nil
    ) -> some View {
        modifier(
            AppGlassModifier(
                shape: shape,
                tint: tint,
                fallback: fallback,
                interactive: interactive,
                opaqueFallback: opaqueFallback
            )
        )
    }
}

/// 把相邻的玻璃元素放进同一个容器：iOS 26 上它们会共享采样、靠近时融合；低版本或降低透明度时原样排版。
struct AppGlassGroup<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            GlassEffectContainer(spacing: spacing, content: content)
        } else {
            content()
        }
    }
}
