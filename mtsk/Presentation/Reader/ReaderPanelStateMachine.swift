import SwiftUI

/// 面板三段状态机：逻辑打开的面板（`active`）、实际挂在视图树里的面板（`rendered`）、
/// 是否处于展示态（`isVisible`）。
///
/// 在线与本地阅读器此前各维护一份相同的转换逻辑（手工同步清理时长就是证据），
/// 这里收敛为纯状态转换：动画事务仍由调用方用 `withAnimation` 包裹，面板的导航栈、
/// 业务副作用（目录重置、统计埋点等）留给各自页面。
///
/// 关面板时先只把 `isVisible` 置 false 播放退出过渡，等动画走完再用代次令牌确认
/// 期间没有重开，才卸载 `rendered`；直接摘除子树的话，退出过渡没有对象可演。
struct ReaderPanelTransitionState<Panel: Equatable> {
    private(set) var active: Panel?
    private(set) var rendered: Panel?
    private(set) var isVisible = false
    private(set) var transitionID = 0

    /// 退场后保留多久再卸载 `rendered`：与面板动画时长对齐，减弱动态效果时更短。
    static func cleanupDelayNanoseconds(reduceMotion: Bool) -> UInt64 {
        reduceMotion ? 120_000_000 : 320_000_000
    }

    /// 打开动画：已有面板在屏时切换用更短的 overlay 动画，否则用 chrome 面板动画。
    func openingAnimation(reduceMotion: Bool) -> Animation {
        rendered != nil && isVisible
            ? AppMotion.overlay(reduceMotion: reduceMotion)
            : AppMotion.panel(reduceMotion: reduceMotion)
    }

    mutating func applyOpen(_ target: Panel) {
        transitionID += 1
        active = target
        rendered = target
        isVisible = true
    }

    /// 开始退场。返回本次代次令牌，延迟清理时用它确认没有被新的打开覆盖。
    @discardableResult
    mutating func applyClose() -> Int {
        transitionID += 1
        isVisible = false
        active = nil
        return transitionID
    }

    func shouldRetireRendered(token: Int) -> Bool {
        token == transitionID && active == nil
    }

    mutating func retireRendered() {
        rendered = nil
    }

    /// 交互式退出已经完成（跟手拖动松手并滑出）：不等退场动画，直接全部清空。
    mutating func finishImmediately() {
        transitionID += 1
        isVisible = false
        active = nil
        rendered = nil
    }
}
