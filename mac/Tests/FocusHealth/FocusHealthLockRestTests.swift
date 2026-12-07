import Foundation
import XCTest

/// 锁屏默认休息与自然休息结算（`PresenceTracker` + `ReminderScheduler`，docs/focus-health/TECH_DESIGN.md §2）。
final class FocusHealthLockRestTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    // MARK: - 锁屏立刻算休息

    /// 锁屏后哪怕刚按完键（idle = 0）、别的 App 正在阻止熄屏（看视频），也立刻判成不在电脑前，
    /// 并且不再查 videoPlaying、不再累加「按用电脑的时间」的提醒。
    func testLockImmediatelyMarksAwayEvenWithZeroIdleAndVideoPlaying() {
        var tracker = PresenceTracker(now: at(0))
        let items = ReminderPreset.defaults()
        var runtime = Dictionary(uniqueKeysWithValues: items.map { ($0.id, ReminderRuntime(anchor: at(0))) })

        // 锁屏前工作 10 分钟。
        _ = ReminderScheduler.advance(
            items, runtime: &runtime,
            input: SchedulerInput(now: at(600), dt: 600, present: tracker.present, inWorkHours: true)
        )
        XCTAssertEqual(runtime["preset.break"]?.activeSeconds, 600)

        // 600s 时锁屏。
        XCTAssertNil(tracker.setScreenLocked(true, now: at(600)))
        XCTAssertFalse(tracker.present)
        XCTAssertEqual(tracker.awaySince, at(600))

        // 锁屏期间即使 idle 很小且有进程持有防熄屏断言，也不该算在电脑前，也不该跨进程问 powerd。
        var videoChecked = false
        for sec in stride(from: 601.0, through: 900.0, by: 1.0) {
            let span = tracker.tick(now: at(sec), screenLocked: true, sessionInactive: false,
                                    idleSeconds: 0.5, videoPlaying: { videoChecked = true; return true })
            XCTAssertNil(span)
            XCTAssertFalse(tracker.present)
            _ = ReminderScheduler.advance(
                items, runtime: &runtime,
                input: SchedulerInput(now: at(sec), dt: 1, present: tracker.present, inWorkHours: true)
            )
        }
        XCTAssertFalse(videoChecked)
        XCTAssertEqual(runtime["preset.break"]?.activeSeconds, 600)
        XCTAssertEqual(runtime["preset.eye"]?.activeSeconds, 600)
    }

    /// 锁屏期间在锁屏界面敲密码或碰鼠标会把 HID 空闲清零，但不能结束休息，也不能冲掉锁屏时长。
    func testInputOnLockScreenDoesNotShortenLockRestSpan() {
        var tracker = PresenceTracker(now: at(0))
        tracker.setScreenLocked(true, now: at(0))

        // 锁了 10 分钟，在 598s 敲密码让 idle 掉回 0.1s。
        XCTAssertNil(tracker.tick(now: at(598), screenLocked: true, sessionInactive: false,
                                  idleSeconds: 0.1, videoPlaying: { false }))
        XCTAssertFalse(tracker.present)
        XCTAssertEqual(tracker.awaySince, at(0))

        // 600s 解锁：结算完整 600 秒自然休息。
        let span = tracker.setScreenLocked(false, now: at(600))
        XCTAssertEqual(span, 600)
        XCTAssertTrue(tracker.present)
        XCTAssertNil(tracker.awaySince)

        let items = ReminderPreset.defaults()
        var runtime = Dictionary(uniqueKeysWithValues: items.map { ($0.id, ReminderRuntime(anchor: at(0))) })
        runtime["preset.break"]?.activeSeconds = 2400
        runtime["preset.water"]?.activeSeconds = 2400
        runtime["preset.stand"]?.activeSeconds = 2400
        runtime["preset.eye"]?.activeSeconds = 1000

        let reset = ReminderScheduler.applyAway(span: span ?? 0, items: items, runtime: &runtime, now: at(600))
        XCTAssertEqual(Set(reset), Set(["preset.water", "preset.stand", "preset.eye", "preset.break"]))
        XCTAssertEqual(runtime["preset.break"]?.activeSeconds, 0)
        XCTAssertEqual(runtime["preset.eye"]?.activeSeconds, 0)
    }

    /// 锁屏 3 分钟解锁：护眼（阈值 2 分钟）重置，整段休息 / 喝水 / 站立（阈值 5 分钟）不重置但保持锁屏前进度不推进。
    func testShortLockResetsOnlyItemsMeetingThresholdAndPausesOthers() {
        var tracker = PresenceTracker(now: at(0))
        let items = ReminderPreset.defaults()
        var runtime = Dictionary(uniqueKeysWithValues: items.map { ($0.id, ReminderRuntime(anchor: at(0))) })
        runtime["preset.eye"]?.activeSeconds = 900
        runtime["preset.break"]?.activeSeconds = 2700

        tracker.setScreenLocked(true, now: at(0))
        _ = ReminderScheduler.advance(
            items, runtime: &runtime,
            input: SchedulerInput(now: at(180), dt: 5, present: tracker.present, inWorkHours: true)
        )
        let span = tracker.setScreenLocked(false, now: at(180))
        XCTAssertEqual(span, 180)

        let reset = ReminderScheduler.applyAway(span: span ?? 0, items: items, runtime: &runtime, now: at(180))
        XCTAssertEqual(reset, ["preset.eye"])
        XCTAssertEqual(runtime["preset.eye"]?.activeSeconds, 0)
        XCTAssertEqual(runtime["preset.break"]?.activeSeconds, 2700)
    }

    /// Touch ID / Apple Watch 解锁不会清零 HID 空闲秒数：刚解锁时不能被旧的空闲秒数立刻再判成离开。
    func testTouchIDUnlockWithStaleIdleStaysPresentUntilNewIdleWindowElapses() {
        var tracker = PresenceTracker(now: at(0))
        tracker.setScreenLocked(true, now: at(0))
        XCTAssertEqual(tracker.setScreenLocked(false, now: at(600)), 600)

        // 解锁 1 秒后还没动键鼠，HID 空闲仍显示 601 秒：应保持在电脑前，不重复产生离开段。
        XCTAssertNil(tracker.tick(now: at(601), screenLocked: false, sessionInactive: false,
                                  idleSeconds: 601, videoPlaying: { false }))
        XCTAssertTrue(tracker.present)
        XCTAssertNil(tracker.awaySince)

        // 如果解锁后真的 2 分钟都没碰键鼠，才从解锁那一刻起算重新离开。
        XCTAssertNil(tracker.tick(now: at(720), screenLocked: false, sessionInactive: false,
                                  idleSeconds: 720, videoPlaying: { false }))
        XCTAssertFalse(tracker.present)
        XCTAssertEqual(tracker.awaySince, at(600))
    }

    // MARK: - 连续离开（空闲 + 锁屏 + 睡眠）合并结算

    /// 先空闲 4 分钟再自动锁屏 2 分钟，解锁时合成连续 6 分钟自然休息（满足 5 分钟阈值）。
    func testIdleFollowedByAutoLockCombinesIntoSingleRestSpan() {
        var tracker = PresenceTracker(now: at(0))
        // 120s 时满 2 分钟空闲 → awaySince 回溯到 0s。
        XCTAssertNil(tracker.tick(now: at(120), screenLocked: false, sessionInactive: false,
                                  idleSeconds: 120, videoPlaying: { false }))
        XCTAssertFalse(tracker.present)
        XCTAssertEqual(tracker.awaySince, at(0))

        // 240s 时自动锁屏：保留 0s 的 awaySince。
        XCTAssertNil(tracker.setScreenLocked(true, now: at(240)))
        XCTAssertEqual(tracker.awaySince, at(0))

        // 360s 时解锁：总计 360 秒（6 分钟）。
        XCTAssertEqual(tracker.setScreenLocked(false, now: at(360)), 360)
    }

    /// 睡眠后醒来仍在锁屏界面（如 Dark Wake / 掀盖未解锁）：保持休息，直到真正解锁再合并结算。
    func testWakeWhileStillLockedKeepsRestingUntilUnlock() {
        var tracker = PresenceTracker(now: at(0))
        XCTAssertNil(tracker.setSleeping(true, now: at(0)))
        XCTAssertFalse(tracker.present)
        XCTAssertEqual(tracker.awaySince, at(0))

        // 1800s 唤醒但屏幕锁着（先同步 screenLocked = true，再 setSleeping = false）。
        XCTAssertNil(tracker.setScreenLocked(true, now: at(1800)))
        XCTAssertNil(tracker.setSleeping(false, now: at(1800)))
        XCTAssertFalse(tracker.present)
        XCTAssertEqual(tracker.awaySince, at(0))

        // 1860s 解锁：结算完整 1860 秒。
        XCTAssertEqual(tracker.setScreenLocked(false, now: at(1860)), 1860)
        XCTAssertTrue(tracker.present)
    }

    /// 切换 macOS 用户期间同样立刻休息，切回时结算自然休息。
    func testFastUserSwitchTreatsSessionInactiveAsRest() {
        var tracker = PresenceTracker(now: at(0))
        XCTAssertNil(tracker.setSessionInactive(true, now: at(0)))
        XCTAssertFalse(tracker.present)
        XCTAssertNil(tracker.tick(now: at(300), screenLocked: false, sessionInactive: true,
                                  idleSeconds: 0, videoPlaying: { true }))
        XCTAssertFalse(tracker.present)
        XCTAssertEqual(tracker.setSessionInactive(false, now: at(420)), 420)
        XCTAssertTrue(tracker.present)
    }

    /// 未锁屏时看视频依然算在电脑前（不回归原有行为）。
    func testUnlockedVideoPlayingStillCountsAsPresent() {
        var tracker = PresenceTracker(now: at(0))
        XCTAssertNil(tracker.tick(now: at(300), screenLocked: false, sessionInactive: false,
                                  idleSeconds: 300, videoPlaying: { true }))
        XCTAssertTrue(tracker.present)
        XCTAssertNil(tracker.awaySince)
    }

    /// 按实际时间的休息画面项，在锁屏（present = false）期间不会白白消耗掉提前 1 分钟的预告标记。
    func testWallClockRestItemDoesNotConsumeWarningWhileAway() {
        let item = ReminderItem(id: "wall.rest", intervalMinutes: 10, clock: .wall, style: .rest,
                                restSeconds: 300, awayCounts: false)
        var runtime: [String: ReminderRuntime] = [item.id: ReminderRuntime(anchor: at(0))]

        // 距离到点剩 30 秒，但屏幕锁着（present = false）：不发预告、不置 warned。
        let whileLocked = ReminderScheduler.advance(
            [item], runtime: &runtime,
            input: SchedulerInput(now: at(570), dt: 1, present: false, inWorkHours: true)
        )
        XCTAssertTrue(whileLocked.isEmpty)
        XCTAssertEqual(runtime[item.id]?.warned, false)

        // 解锁回来还剩 20 秒：正常发出预告。
        let afterUnlock = ReminderScheduler.advance(
            [item], runtime: &runtime,
            input: SchedulerInput(now: at(580), dt: 1, present: true, inWorkHours: true)
        )
        XCTAssertEqual(afterUnlock, [.warn(item.id)])
        XCTAssertEqual(runtime[item.id]?.warned, true)
    }
}
