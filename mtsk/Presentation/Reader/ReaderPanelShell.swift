import SwiftUI

/// 在线与本地阅读器共用的底部面板外壳：标题栏 + 滚动内容区 + 高度预算 + 进出场滑移。
///
/// 高度走 `ReaderPanelLayoutPolicy`：内容区按理想高度截断，装不下时内部滚动，
/// 标题栏（44pt）永远留位且不被内容盖住。面板打开期间整块外壳留在视图树里，
/// 靠偏移滑出而不是直接摘除，保证退出过渡有对象可演。
struct ReaderPanelShell<Content: View>: View {
    let title: String
    var backTitle: String? = nil
    var onBack: (() -> Void)? = nil
    let onClose: () -> Void
    var trailingAccessory: AnyView? = nil
    /// 内容区理想高度（不含 44pt 标题栏）。
    let idealContentHeight: CGFloat
    let isVisible: Bool
    let reduceMotion: Bool
    var horizontalInsets: EdgeInsets = EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
    var safeBottomInset: CGFloat = 0
    /// 底部主工具栏高度：面板需要停在工具栏上方时传它，贴屏幕底部时传 0。
    var toolbarHeight: CGFloat = 0
    /// 卡片底边再上抬的距离。
    var bottomOffset: CGFloat = 0
    let animation: Animation
    var cardAccessibilityIdentifier: String? = nil
    var contentAccessibilityIdentifier: String? = "reader.panel.content"
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { proxy in
            let allocation = ReaderPanelLayoutPolicy.allocate(
                idealContentHeight: idealContentHeight,
                containerHeight: proxy.size.height,
                safeBottom: safeBottomInset,
                toolbarHeight: toolbarHeight,
                chromeReserve: 44
            )
            movingPanel(height: allocation.outerHeight) {
                VStack(spacing: 0) {
                    ReaderToolbarPanelHeader(
                        title: title,
                        backTitle: backTitle,
                        onBack: onBack,
                        trailingAccessory: trailingAccessory,
                        onClose: onClose
                    )
                    ScrollView(.vertical, showsIndicators: true) {
                        content()
                            .frame(maxWidth: .infinity, alignment: .top)
                    }
                    .frame(height: allocation.contentHeight, alignment: .top)
                    .clipped()
                    .optionalAccessibilityIdentifier(contentAccessibilityIdentifier)
                }
                .modifier(InkPanelCardShell())
                .optionalAccessibilityIdentifier(cardAccessibilityIdentifier)
                .padding(.leading, horizontalInsets.leading)
                .padding(.trailing, horizontalInsets.trailing)
                .padding(.bottom, bottomOffset)
            }
            .animation(animation, value: allocation.outerHeight)
            .clipped()
        }
        .ignoresSafeArea(edges: .bottom)
        .transition(reduceMotion ? .opacity : .offset(y: idealContentHeight + 44 + bottomOffset + safeBottomInset + 32))
    }

    private func movingPanel<PanelContent: View>(height: CGFloat, @ViewBuilder content: () -> PanelContent) -> some View {
        content()
            .frame(height: height, alignment: .top)
            .offset(y: isVisible || reduceMotion ? 0 : height + safeBottomInset)
            .opacity(reduceMotion && !isVisible ? 0 : 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
    }
}
