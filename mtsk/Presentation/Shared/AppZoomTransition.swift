import SwiftUI

/// 原生 API 从 iOS 18 可用。应用统一从 iOS 26 启用，呈现方式和转场修饰符共用此判断。
enum AppZoomTransition {
    static var isSupported: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }
}

extension View {
    /// 跨视图导航时，来源和目标共用所在页面的命名空间及同一类型的标识。
    @ViewBuilder
    func appZoomSource<ID: Hashable>(id: ID, in namespace: Namespace.ID, cornerRadius: CGFloat? = nil) -> some View {
        if #available(iOS 18.0, *), AppZoomTransition.isSupported {
            if let cornerRadius {
                matchedTransitionSource(id: id, in: namespace) { configuration in
                    configuration.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                }
            } else {
                matchedTransitionSource(id: id, in: namespace)
            }
        } else {
            self
        }
    }

    /// 挂在导航目标、sheet 或 fullScreenCover 的根视图上。
    @ViewBuilder
    func appZoomDestination<ID: Hashable>(id: ID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *), AppZoomTransition.isSupported {
            navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            self
        }
    }
}

/// 标签和目标由同一个 NavigationLink 持有时，每个链接独立配对，无需向父视图传递标识。
struct AppZoomLink<Destination: View, Label: View>: View {
    var cornerRadius: CGFloat? = nil
    @ViewBuilder let destination: () -> Destination
    @ViewBuilder let label: () -> Label
    @Namespace private var namespace

    var body: some View {
        NavigationLink {
            destination().appZoomDestination(id: namespace, in: namespace)
        } label: {
            label().appZoomSource(id: namespace, in: namespace, cornerRadius: cornerRadius)
        }
    }
}
