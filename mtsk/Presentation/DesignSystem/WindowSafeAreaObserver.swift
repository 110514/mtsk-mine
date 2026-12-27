//
//  WindowSafeAreaObserver.swift
//  mtsk
//
//  读取「自己所在窗口」的真实安全区，并在旋转 / 外接屏 / 分屏 / iPad 多窗口重排时回写。
//

#if canImport(UIKit)
import SwiftUI
import UIKit

/// 上报**自己所在窗口**的安全区。
///
/// 为什么不用 `ReaderViewportLayout.currentWindowSafeAreaInsets()`：那是静态全局，取的是
/// 前台 keyWindow——iPad 分屏 / 多窗口下可能取到别的窗口；而且在 SwiftUI body 里直接读它
/// 不会触发重绘。挂在视图上的探针走 `ReaderViewportLayout.windowSafeAreaInsets(in:)`，
/// 口径与阅读页一致，值变化时才回调。
struct WindowSafeAreaObserver: UIViewRepresentable {
    let onChange: (UIEdgeInsets) -> Void

    func makeUIView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: ObserverView, context: Context) {
        uiView.onChange = onChange
        uiView.reportIfNeeded()
    }

    final class ObserverView: UIView {
        var onChange: ((UIEdgeInsets) -> Void)?
        private var lastReported: UIEdgeInsets?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reportIfNeeded()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            reportIfNeeded()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            reportIfNeeded()
        }

        override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
            super.traitCollectionDidChange(previousTraitCollection)
            reportIfNeeded()
        }

        func reportIfNeeded() {
            guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
            let insets = ReaderViewportLayout.windowSafeAreaInsets(in: self)
            guard insets != lastReported else { return }
            lastReported = insets
            // 回调可能写 SwiftUI 状态：跳到下一个 run loop，避免在布局过程中改状态。
            DispatchQueue.main.async { [weak self] in
                self?.onChange?(insets)
            }
        }
    }
}
#endif
