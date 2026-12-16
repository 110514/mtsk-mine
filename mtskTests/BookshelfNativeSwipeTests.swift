import SwiftUI
import UIKit
import XCTest
@testable import mtsk

final class BookshelfNativeSwipeTests: XCTestCase {
    @MainActor
    func testNativeSwipeActionsAndDrawer() throws {
        let session = BookshelfSwipeSession()
        let row = NativeShelfRow(session: session, rowHeight: 108, isPinned: false,
                                 onPin: {}, onDetail: {}, onDelete: {}, row: AnyView(Text("书名")))
        let controller = NativeShelfRow.Controller(row)
        let table = try XCTUnwrap(controller.view as? UITableView)
        let index = IndexPath(row: 0, section: 0)
        let config = try XCTUnwrap(controller.tableView(table, trailingSwipeActionsConfigurationForRowAt: index))
        XCTAssertFalse(config.performsFirstActionWithFullSwipe)
        XCTAssertEqual(config.actions.map(\.style), [.destructive, .normal, .normal])
        XCTAssertEqual(config.actions.compactMap(\.title), [String(localized: "删除"), String(localized: "详情"), String(localized: "置顶")])
        BookshelfSwipeGate.isDrawerDragging = true
        defer { BookshelfSwipeGate.isDrawerDragging = false }
        XCTAssertNil(controller.tableView(table, trailingSwipeActionsConfigurationForRowAt: index))
    }

    @MainActor
    func testDelayedEndOfPreviousRowDoesNotReleaseDrawerOrOpenBook() {
        let session = BookshelfSwipeSession()
        let first = UITableView()
        let second = UITableView()
        session.begin(first)
        session.begin(second)
        session.end(first)
        XCTAssertTrue(BookshelfSwipeGate.isBlockingDrawer)
        session.tap { XCTFail("展开时点击应只收起操作按钮") }
        XCTAssertFalse(BookshelfSwipeGate.isBlockingDrawer)
    }
}
