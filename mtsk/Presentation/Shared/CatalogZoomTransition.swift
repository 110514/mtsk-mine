import SwiftUI

/// 每个呈现目录的页面持有独立命名空间，底栏和播放器工具行从环境中取用。
private struct CatalogZoomNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

private extension EnvironmentValues {
    var catalogZoomNamespace: Namespace.ID? {
        get { self[CatalogZoomNamespaceKey.self] }
        set { self[CatalogZoomNamespaceKey.self] = newValue }
    }
}

private struct CatalogZoomSource: ViewModifier {
    let enabled: Bool
    @Environment(\.catalogZoomNamespace) private var namespace

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled, let namespace {
            content.appZoomSource(id: namespace, in: namespace, cornerRadius: 12)
        } else {
            content
        }
    }
}

private struct CatalogZoomTransition<Catalog: View>: ViewModifier {
    enum Presentation {
        case playerSheet
        case readerCover(onDismiss: () -> Void)
    }

    @Namespace private var namespace
    @Binding var isPresented: Bool
    let presentation: Presentation
    let catalog: () -> Catalog

    private var destination: some View {
        catalog().appZoomDestination(id: namespace, in: namespace)
    }

    /// 阅读器本身已经是全屏页；缩放返回时不能再露出 cover 的默认白底。
    @ViewBuilder
    private var readerCoverDestination: some View {
        if #available(iOS 16.4, *) {
            destination.presentationBackground(Color.clear)
        } else {
            destination
        }
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        switch presentation {
        case .playerSheet:
            content
                .environment(\.catalogZoomNamespace, namespace)
                .sheet(isPresented: $isPresented) { destination }
        case .readerCover(let onDismiss):
            // 旧系统仍在阅读器内部渲染目录覆盖层，不再额外挂一个全屏呈现。
            if AppZoomTransition.isSupported {
                content
                    .environment(\.catalogZoomNamespace, namespace)
                    .fullScreenCover(isPresented: $isPresented, onDismiss: onDismiss) { readerCoverDestination }
            } else {
                content
            }
        }
    }
}

extension View {
    func catalogZoomSource(enabled: Bool = true) -> some View {
        modifier(CatalogZoomSource(enabled: enabled))
    }

    func playerCatalogSheet<Catalog: View>(
        isPresented: Binding<Bool>, @ViewBuilder catalog: @escaping () -> Catalog
    ) -> some View {
        modifier(CatalogZoomTransition(isPresented: isPresented, presentation: .playerSheet, catalog: catalog))
    }

    func readerCatalogCover<Catalog: View>(
        isPresented: Binding<Bool>, onDismiss: @escaping () -> Void,
        @ViewBuilder catalog: @escaping () -> Catalog
    ) -> some View {
        modifier(CatalogZoomTransition(isPresented: isPresented, presentation: .readerCover(onDismiss: onDismiss), catalog: catalog))
    }
}
