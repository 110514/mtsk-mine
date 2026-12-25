import CoreGraphics
import Foundation

/// 首页抽屉（书架 / 发现 / 统计页共用）的交互状态机。
///
/// 原先抽屉的偏移、拖拽起点 / 锚点、方向锁定与松手结算散落在 `RootView` 里。
/// 这里只收敛「一次触摸从按下到松手」的过程状态：
/// - 方向判定、提交阈值与落点仍由纯策略 `BookshelfDrawerPolicy` 决定；
/// - 手势识别（`BookshelfHorizontalDrag`）、动画（`AppMotion.drawer`）与书籍行门禁
///   （`BookshelfSwipeGate`）仍由 `RootView` 驱动。
///
/// 纯值类型，不依赖 SwiftUI / UIKit，可在单元测试中直接按「按下 → 移动 → 松手」驱动。
struct BookshelfDrawerInteraction: Equatable {
    /// 一次拖拽结束后的处理结果。
    enum DragOutcome: Equatable {
        /// 未形成横向拖拽（纵向滑动、方向不允许或被门禁拦下），保持现状即可。
        case none
        /// 横向拖拽松手：抽屉应收敛到 `target`（0 或 `menuWidth`）。
        /// 拖拽标志已复位，调用方用 `AppMotion.drawer` 动画执行 `settle(at:)`。
        case settle(target: CGFloat)
    }

    /// 当前偏移：0 = 完全收起，`menuWidth` = 完全打开。
    private(set) var offset: CGFloat = 0
    /// 横向拖拽进行中：页面与遮罩据此暂停点击，标签栏透明度、页面推挤与抽屉视差直接跟手。
    private(set) var isDragging = false
    /// 当前菜单宽度，由布局（`GeometryReader` 宽度 / 旋转）通过 `sync(menuWidth:)` 同步。
    private(set) var menuWidth: CGFloat = 0

    private var dragStartOffset: CGFloat = 0
    private var dragAnchorX: CGFloat = 0
    private var axisDecision: BookshelfDrawerPolicy.AxisDecision = .undecided

    init(offset: CGFloat = 0, menuWidth: CGFloat = 0) {
        let width = max(menuWidth, 0)
        self.menuWidth = width
        self.offset = min(max(offset, 0), width)
    }

    // MARK: - 布局

    /// 同步菜单宽度（首次布局与窗口尺寸变化）：只把偏移收敛回新边界，不打断进行中的拖拽标志。
    mutating func sync(menuWidth: CGFloat) {
        let width = max(menuWidth, 0)
        self.menuWidth = width
        if offset > width { offset = width }
        if dragStartOffset > width { dragStartOffset = width }
    }

    // MARK: - 手势

    /// 识别器询问能否开始横向拖拽；方向主导性与门禁都交给 `BookshelfDrawerPolicy`。
    ///
    /// - Parameters:
    ///   - velocity: 识别器给出的速度，方向与主导性按它判定。
    ///   - isEditing: 书架编辑态下手势整体停用。
    ///   - isBlockedByRow: 书籍行正在左滑或已展开，本次触摸让给行操作。
    func canBegin(velocity: CGSize, isEditing: Bool, isBlockedByRow: Bool) -> Bool {
        guard !isEditing else { return false }
        return BookshelfDrawerPolicy.classifyDrawerDrag(
            drawerOffset: offset,
            translation: velocity,
            isBlockingDrawer: isBlockedByRow
        ) == .horizontal
    }

    /// 拖拽更新：首次明确方向后锁定轴向并记录起点 / 锚点，之后按相对锚点的位移 1:1
    /// 更新偏移（夹在 `0...menuWidth`）。纵向触摸或方向不允许时返回 `false`，偏移不变。
    @discardableResult
    mutating func dragChanged(_ value: BookshelfDragValue, isBlockedByRow: Bool) -> Bool {
        if axisDecision == .undecided {
            let decision = BookshelfDrawerPolicy.classifyDrawerDrag(
                drawerOffset: offset,
                translation: value.translation,
                isBlockingDrawer: isBlockedByRow
            )
            axisDecision = decision
            if decision == .horizontal {
                isDragging = true
                dragStartOffset = offset
                dragAnchorX = value.translation.width
            }
        }
        guard axisDecision == .horizontal, isDragging else { return false }
        let deltaX = value.translation.width - dragAnchorX
        offset = min(max(dragStartOffset + deltaX, 0), menuWidth)
        return true
    }

    /// 拖拽结束（松手或识别器取消）：清掉方向锁定；横向拖拽给出应收敛到的端点。
    mutating func dragEnded(_ value: BookshelfDragValue) -> DragOutcome {
        let wasHorizontal = axisDecision == .horizontal && isDragging
        let anchorX = dragAnchorX
        axisDecision = .undecided
        dragAnchorX = 0
        guard wasHorizontal else {
            isDragging = false
            return .none
        }
        return settleOutcome(
            translation: value.translation.width - anchorX,
            predicted: value.predictedEndTranslation.width - anchorX
        )
    }

    /// iOS 18 以下 SwiftUI `DragGesture` 被滚动视图接管、`onEnded` 不回调时的兜底：
    /// 清掉方向锁定，若已在横向拖拽则按当前偏移直接松手结算。
    mutating func dragCancelled() -> DragOutcome {
        axisDecision = .undecided
        dragAnchorX = 0
        guard isDragging else { return .none }
        let deltaX = offset - dragStartOffset
        return settleOutcome(translation: deltaX, predicted: deltaX)
    }

    /// 把松手落点写入偏移（在 `withAnimation(AppMotion.drawer(...))` 内调用）。
    mutating func settle(at target: CGFloat) {
        offset = min(max(target, 0), menuWidth)
        dragStartOffset = offset
    }

    /// 收起抽屉（点击遮罩、选择菜单项、切换标签页 / 进入子路由等）；调用方决定是否包动画。
    mutating func close() {
        offset = 0
        dragStartOffset = 0
        dragAnchorX = 0
        isDragging = false
        axisDecision = .undecided
    }

    private mutating func settleOutcome(translation: CGFloat, predicted: CGFloat) -> DragOutcome {
        let target = BookshelfDrawerPolicy.target(
            width: menuWidth,
            start: dragStartOffset,
            translation: translation,
            predicted: predicted
        )
        axisDecision = .undecided
        dragAnchorX = 0
        isDragging = false
        return .settle(target: target)
    }
}
