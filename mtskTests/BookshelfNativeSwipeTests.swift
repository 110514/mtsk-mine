import SwiftUI
import UIKit
import XCTest
@testable import mtsk

final class BookshelfNativeSwipeTests: XCTestCase {
    @MainActor
    func testCompactActionsKeepFullBookHeightAndHitArea() throws {
        let row = NativeShelfRow(session: BookshelfSwipeSession(), rowHeight: 108, isPinned: true,
                                 onPin: {}, onDetail: {}, onDelete: {}, row: AnyView(Text("书名")))
        let controller = NativeShelfRow.Controller(row)
        let table = try XCTUnwrap(controller.view as? UITableView)
        table.frame = CGRect(x: 0, y: 0, width: 390, height: 108)
        table.layoutIfNeeded()
        let index = IndexPath(row: 0, section: 0)
        let cell = try XCTUnwrap(table.cellForRow(at: index))
        cell.layoutIfNeeded()
        if #available(iOS 26.0, *) {
            XCTAssertEqual(table.rowHeight, AppRowSwipeActions.rowHeight)
        } else {
            XCTAssertEqual(table.rowHeight, 108)
        }
        XCTAssertEqual(cell.frame.midY, table.bounds.midY, accuracy: 0.5)
        XCTAssertEqual(cell.contentView.frame.height, 108, accuracy: 0.5)
        for y in [table.bounds.minY + 4, table.bounds.midY, table.bounds.maxY - 4] {
            let point = CGPoint(x: 32, y: y)
            XCTAssertEqual(table.indexPathForRow(at: point), index)
            XCTAssertTrue(cell.point(inside: cell.convert(point, from: table), with: nil))
        }
        let config = try XCTUnwrap(controller.tableView(table, trailingSwipeActionsConfigurationForRowAt: index))
        XCTAssertEqual(config.actions.last?.title, String(localized: "取消置顶"))
    }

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
