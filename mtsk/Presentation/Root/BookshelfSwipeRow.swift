import SwiftUI
import UIKit

/// 每个书架只允许一行展开。外层 ScrollView 开始滚动时，结束当前行的系统编辑状态。
@MainActor
final class BookshelfSwipeSession: NSObject, ObservableObject {
    private weak var activeTable: UITableView?
    private weak var outerPan: UIPanGestureRecognizer?

    func begin(_ table: UITableView) {
        guard table !== activeTable else { return }
        close(animated: true)
        activeTable = table
        BookshelfSwipeGate.isBlockingDrawer = true
        var ancestor = table.superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView {
                outerPan = scroll.panGestureRecognizer
                outerPan?.addTarget(self, action: #selector(scrollBegan(_:)))
                break
            }
            ancestor = view.superview
        }
    }

    @objc private func scrollBegan(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { close(animated: true) }
    }

    func end(_ table: UITableView) {
        // 前一行的关闭动画可能在下一行展开后才结束。
        guard table === activeTable else { return }
        outerPan?.removeTarget(self, action: #selector(scrollBegan(_:)))
        outerPan = nil
        activeTable = nil
        BookshelfSwipeGate.isBlockingDrawer = false
        BookshelfSwipeGate.noteHorizontalDragEnded()
    }

    func close(animated: Bool) {
        guard let table = activeTable else { return }
        end(table)
        table.setEditing(false, animated: animated)
    }

    func tap(_ action: () -> Void) {
        if activeTable != nil {
            close(animated: true)
            return
        }
        guard !BookshelfSwipeGate.isDrawerDragging, !BookshelfSwipeGate.shouldSuppressTap() else { return }
        action()
    }
}

/// 保持 LazyVGrid 的分列与懒加载。每个可见格子只承载一行，左滑完全由 UITableView 处理。
struct BookshelfSwipeRow<Content: View>: View {
    let session: BookshelfSwipeSession
    let rowHeight: CGFloat
    let isPinned: Bool
    let onPin: () -> Void
    let onDetail: () -> Void
    let onDelete: () -> Void
    let onTap: () -> Void
    let onTapCover: (() -> Void)?
    @ViewBuilder let content: ((_ coverAction: (() -> Void)?) -> Content)

    var body: some View {
        let book = content(onTapCover.map { action in { session.tap(action) } })
            .background(ShelfListAppearanceKind.active.hasTransparentBackground ? Color.clear : InkPaper.pageCanvas)
            .contentShape(Rectangle())
            .onTapGesture { session.tap(onTap) }
        NativeShelfRow(session: session, rowHeight: rowHeight, isPinned: isPinned,
                       onPin: onPin, onDetail: onDetail, onDelete: onDelete, row: AnyView(book))
            .frame(maxWidth: .infinity)
            .frame(height: rowHeight)
    }
}

struct NativeShelfRow: UIViewControllerRepresentable {
    let session: BookshelfSwipeSession
    let rowHeight: CGFloat
    let isPinned: Bool
    let onPin: () -> Void
    let onDetail: () -> Void
    let onDelete: () -> Void
    let row: AnyView

    func makeUIViewController(context: Context) -> Controller { Controller(self) }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(self)
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.detach()
    }

    /// 表格只有一本书，上下留白也属于同一行，允许从封面顶部或底部起滑。
    private final class BookTable: UITableView {
        override func indexPathForRow(at point: CGPoint) -> IndexPath? {
            guard bounds.contains(point), contentInset.top > 0 else {
                return super.indexPathForRow(at: point)
            }
            return super.indexPathForRow(at: CGPoint(x: point.x, y: bounds.midY))
        }
    }

    /// 仅扩大书籍内容的纵向范围，横向位置仍由系统左滑动画控制。
    private final class BookCell: UITableViewCell {
        var bookHeight: CGFloat = 0

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bookHeight > bounds.height else { return }
            var frame = contentView.frame
            frame.origin.y = bounds.midY - bookHeight / 2
            frame.size.height = bookHeight
            contentView.frame = frame
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            super.point(inside: point, with: event) || contentView.frame.contains(point)
        }
    }

    final class Controller: UIViewController, UITableViewDataSource, UITableViewDelegate {
        private var parentRow: NativeShelfRow
        private let table = BookTable(frame: .zero, style: .plain)
        private let cell = BookCell(style: .default, reuseIdentifier: nil)
        private var legacyHost: UIHostingController<AnyView>?

        init(_ row: NativeShelfRow) {
            parentRow = row
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func loadView() {
            view = table
            table.backgroundColor = .clear
            table.separatorStyle = .none
            table.contentInsetAdjustmentBehavior = .never
            table.cellLayoutMarginsFollowReadableWidth = false
            table.insetsContentViewsToSafeArea = false
            table.estimatedRowHeight = 0
            table.scrollsToTop = false
            // 只禁用表格自身的滚动 pan，保留 UIKit 的行操作识别器。
            table.panGestureRecognizer.isEnabled = false
            table.delaysContentTouches = false
            table.dataSource = self
            table.delegate = self
            cell.backgroundColor = .clear
            cell.clipsToBounds = false
            cell.selectionStyle = .none
            cell.preservesSuperviewLayoutMargins = false
            cell.layoutMargins = .zero
            update(parentRow)
        }

        func update(_ row: NativeShelfRow) {
            parentRow = row
            guard isViewLoaded else { return }
            // iOS 26 的原生胶囊沿用书源行高，旧系统的矩形操作仍铺满整行。
            let height: CGFloat
            if #available(iOS 26.0, *) {
                height = min(row.rowHeight, AppRowSwipeActions.rowHeight)
            } else {
                height = row.rowHeight
            }
            if table.rowHeight != height || cell.bookHeight != row.rowHeight {
                let inset = (row.rowHeight - height) / 2
                table.rowHeight = height
                table.contentInset = UIEdgeInsets(top: inset, left: 0, bottom: inset, right: 0)
                table.contentOffset = CGPoint(x: 0, y: -inset)
                cell.bookHeight = row.rowHeight
                cell.setNeedsLayout()
            }
            // 更新书籍信息时不 reloadData，避免打断正在进行的原生左滑。
            if #available(iOS 16.0, *) {
                cell.contentConfiguration = UIHostingConfiguration { row.row }.margins(.all, 0)
            } else if let legacyHost {
                legacyHost.rootView = row.row
            } else {
                let host = UIHostingController(rootView: row.row)
                addChild(host)
                host.view.backgroundColor = .clear
                host.view.frame = cell.contentView.bounds
                host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                cell.contentView.addSubview(host.view)
                host.didMove(toParent: self)
                legacyHost = host
            }
        }

        func detach() {
            parentRow.session.end(table)
            table.delegate = nil
            table.dataSource = nil
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            parentRow.session.end(table)
            table.setEditing(false, animated: false)
        }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell { cell }

        func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
            !BookshelfSwipeGate.isDrawerDragging
        }

        func tableView(_ tableView: UITableView, willBeginEditingRowAt indexPath: IndexPath) {
            parentRow.session.begin(tableView)
        }

        func tableView(_ tableView: UITableView, didEndEditingRowAt indexPath: IndexPath?) {
            parentRow.session.end(tableView)
        }

        func tableView(_ tableView: UITableView,
                       trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
            guard !BookshelfSwipeGate.isDrawerDragging else { return nil }
            return AppRowSwipeActions.configuration(
                isPinned: parentRow.isPinned, middleTitle: String(localized: "详情"),
                onDelete: parentRow.onDelete, onMiddle: parentRow.onDetail, onPin: parentRow.onPin
            )
        }
    }
}

/// 书架行与负一屏抽屉手势的互斥门禁：
/// 1. 书籍行在横向拖动或已展开时，`isBlockingDrawer = true`，右滑收起行不会顺带拉出负一屏；
/// 2. 抽屉在拖动时，`isDrawerDragging = true`，书籍行不响应左滑或点击；
/// 3. 横向拖动刚结束的短暂窗口内抑制 `onTapGesture` 误触打开书籍。
@MainActor
enum BookshelfSwipeGate {
    static var isBlockingDrawer = false
    static var isDrawerDragging = false
    private static var lastHorizontalDragEndedAt: TimeInterval = 0

    static func noteHorizontalDragEnded() {
        lastHorizontalDragEndedAt = ProcessInfo.processInfo.systemUptime
    }

    static func shouldSuppressTap(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        now - lastHorizontalDragEndedAt < 0.15
    }
}

/// 书架置顶记录：按置顶先后保存书籍 ID，最近置顶的排在最前。
enum BookshelfPinStore {
    static let key = "bs_pinnedBookIDs"

    static func load(_ defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    static func toggle(_ bookID: String, in ids: [String]) -> [String] {
        var next = ids.filter { $0 != bookID }
        if next.count == ids.count { next.insert(bookID, at: 0) }
        return next
    }

    /// 置顶的书按置顶顺序排在前面，其余保持原有排序。
    static func applying(_ pinned: [String], to items: [BookshelfItemViewData]) -> [BookshelfItemViewData] {
        guard !pinned.isEmpty else { return items }
        let rank = Dictionary(pinned.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let top = items.filter { rank[$0.bookID] != nil }.sorted { rank[$0.bookID]! < rank[$1.bookID]! }
        return top + items.filter { rank[$0.bookID] == nil }
    }
}
