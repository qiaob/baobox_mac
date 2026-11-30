import Foundation
import XCTest

/// 自动弹出借剪贴板连续拷出非文字时的暂停（docs/selection-translate/DESIGN.md §2.1）。
final class SelectionBorrowPauseTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private let page = SelectionBorrowPause.Key(pid: 10, window: "Sheet")
    private let otherPage = SelectionBorrowPause.Key(pid: 10, window: "Certified Refurbished Products")

    private func paused(at date: Date) -> SelectionBorrowPause {
        var pause = SelectionBorrowPause()
        for _ in 0..<SelectionBorrowPause.limit { _ = pause.recordNotText(page, cursor: .other, now: date) }
        return pause
    }

    func testPausesOnTheThirdStrikeInARow() {
        var pause = SelectionBorrowPause()
        XCTAssertFalse(pause.recordNotText(page, cursor: .other, now: start))
        XCTAssertFalse(pause.recordNotText(page, cursor: .other, now: start))
        XCTAssertFalse(pause.isPaused(page, cursor: .other, now: start))
        XCTAssertTrue(pause.recordNotText(page, cursor: .other, now: start))
        XCTAssertTrue(pause.isPaused(page, cursor: .other, now: start))
        XCTAssertFalse(pause.recordNotText(page, cursor: .other, now: start), "只在刚停的那一次报")
    }

    func testOtherWindowsAndAppsAreNotPaused() {
        let pause = paused(at: start)
        XCTAssertFalse(pause.isPaused(otherPage, cursor: .other, now: start), "换一个网页照常弹")
        XCTAssertFalse(pause.isPaused(.init(pid: 11, window: "Sheet"), cursor: .other, now: start))
    }

    func testResumesAfterFiveMinutesAndCountsAfresh() {
        var pause = paused(at: start)
        XCTAssertTrue(pause.isPaused(page, cursor: .other, now: start.addingTimeInterval(299)))
        let later = start.addingTimeInterval(300)
        XCTAssertFalse(pause.isPaused(page, cursor: .other, now: later))
        XCTAssertFalse(pause.recordNotText(page, cursor: .other, now: later), "重新从 1 数")
        XCTAssertFalse(pause.isPaused(page, cursor: .other, now: later))
    }

    func testTextClearsTheWholeApp() {
        var pause = paused(at: start)
        XCTAssertTrue(pause.hasEntries(pid: 10))
        pause.recordText(pid: 10)
        XCTAssertFalse(pause.hasEntries(pid: 10))
        XCTAssertFalse(pause.isPaused(page, cursor: .other, now: start))
    }

    func testIBeamIsNeverPausedNorCounted() {
        var pause = paused(at: start)
        XCTAssertFalse(pause.isPaused(page, cursor: .iBeam, now: start), "选文字不受暂停影响")
        pause = SelectionBorrowPause()
        for _ in 0..<5 { XCTAssertFalse(pause.recordNotText(page, cursor: .iBeam, now: start)) }
        XCTAssertFalse(pause.hasEntries(pid: 10))
    }

    func testUnknownCursorPausesForThirtySecondsOnly() {
        var pause = SelectionBorrowPause()
        for _ in 0..<SelectionBorrowPause.limit { _ = pause.recordNotText(page, cursor: .unknown, now: start) }
        XCTAssertTrue(pause.isPaused(page, cursor: .unknown, now: start.addingTimeInterval(29)))
        XCTAssertFalse(pause.isPaused(page, cursor: .unknown, now: start.addingTimeInterval(30)))
    }
}
