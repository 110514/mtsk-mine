import SwiftUI

/// 阅读器二级面板、底栏进度行与右下悬浮按钮共用的原生动效参数。
///
/// - 面板与进度行收放使用同一事务、同一弹簧，不在调用点手写曲线。
/// - 悬浮按钮只在阅读菜单可见且无卡片面板时出现，用右侧位移 + 淡出/缩放入场。
/// - 退场后卸载面板外壳的延时与关闭弹簧尾部对齐，避免提前摘壳截断弹簧。
enum ReaderPanelMotion {
    /// 面板打开（进度行同时向下收进工具栏）。
    static func open(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.26, dampingFraction: 0.84)
    }

    /// 面板关闭（进度行同时向上弹回）。
    static func close(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.22, dampingFraction: 0.90)
    }

    /// 右下悬浮按钮从右侧弹入（阅读菜单出现时）。
    static func floatingShow(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.30, dampingFraction: 0.78)
    }

    /// 右下悬浮按钮向右收走（卡片升起或收起阅读菜单时）。
    static func floatingHide(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.1) : .spring(response: 0.20, dampingFraction: 0.88)
    }

    /// 普通面板退场后卸载外壳的延时：覆盖 `close` 弹簧的落定尾部。
    static let retirementDelayNanoseconds: UInt64 = 380_000_000
    static let reducedRetirementDelayNanoseconds: UInt64 = 140_000_000

    /// 面板卡片底部压在工具栏后面的余量，吸收打开弹簧的轻微过冲，不露接缝。
    static let seamOverlap: CGFloat = 6

    /// 悬浮按钮隐藏时的右侧位移与缩放。
    static let floatingSlideDistance: CGFloat = 52
    static let floatingHiddenScale: CGFloat = 0.9
}
