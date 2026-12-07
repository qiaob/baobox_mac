import Foundation

/// 「人在不在电脑前」的状态机（docs/focus-health/TECH_DESIGN.md §2）：纯 Foundation，可单测。
///
/// 在电脑前 = 屏幕没锁、当前登录会话在控制台上、系统没睡，且（键鼠空闲不到 2 分钟，或在看视频）。
/// 锁屏 / 切换用户 / 系统睡眠立刻算离开（默认休息）：不再累加「按用电脑的时间」的提醒，也不弹提醒；
/// 解锁 / 切回 / 醒来后，把整段连续离开时长交给调用方套用自然休息（`ReminderScheduler.applyAway`）。
struct PresenceTracker {
    /// 键鼠空闲达到这么久算离开（看视频除外）。
    static let idleThreshold: TimeInterval = 120
    /// 仅因键鼠空闲离开时，回来要看到近期键鼠活动才结算自然休息。
    static let returnInputThreshold: TimeInterval = 5

    private(set) var present: Bool
    private(set) var screenLocked: Bool
    private(set) var sessionInactive: Bool
    private(set) var sleeping: Bool
    /// 当前这段连续离开（锁屏 / 睡眠 / 切走用户 / 键鼠空闲）的起始时刻；在电脑前时为 nil。
    private(set) var awaySince: Date?
    /// 最近一次从锁屏 / 睡眠 / 切走用户回到电脑前的时刻：
    /// Touch ID / Apple Watch 解锁不会产生键鼠 HID 事件，空闲秒数仍很大；从回到桌面这一刻起封顶有效空闲，
    /// 避免刚解锁就被旧的空闲秒数立刻判回离开并重复结算自然休息。
    private var lastReturnAt: Date?

    init(screenLocked: Bool = false, sessionInactive: Bool = false, now: Date = Date()) {
        self.screenLocked = screenLocked
        self.sessionInactive = sessionInactive
        self.sleeping = false
        let unavailable = screenLocked || sessionInactive
        self.present = !unavailable
        self.awaySince = unavailable ? now : nil
    }

    /// 屏幕锁着、切走了 macOS 用户或系统睡眠：一律算离开（默认休息），不受「看视频」与锁屏界面按键影响。
    var isUnavailable: Bool { screenLocked || sessionInactive || sleeping }

    /// 锁屏 / 解锁变化。返回非 nil 表示一段离开刚结束、需要按该时长套用自然休息。
    @discardableResult
    mutating func setScreenLocked(_ locked: Bool, now: Date) -> TimeInterval? {
        guard screenLocked != locked else { return nil }
        let wasUnavailable = isUnavailable
        screenLocked = locked
        return finishUnavailableTransition(wasUnavailable: wasUnavailable, now: now)
    }

    /// 切换 macOS 登录用户（`sessionDidResignActive` / `sessionDidBecomeActive`）。
    @discardableResult
    mutating func setSessionInactive(_ inactive: Bool, now: Date) -> TimeInterval? {
        guard sessionInactive != inactive else { return nil }
        let wasUnavailable = isUnavailable
        sessionInactive = inactive
        return finishUnavailableTransition(wasUnavailable: wasUnavailable, now: now)
    }

    /// 系统睡眠 / 唤醒。
    @discardableResult
    mutating func setSleeping(_ sleeping: Bool, now: Date) -> TimeInterval? {
        guard self.sleeping != sleeping else { return nil }
        let wasUnavailable = isUnavailable
        self.sleeping = sleeping
        return finishUnavailableTransition(wasUnavailable: wasUnavailable, now: now)
    }

    /// 每秒心跳调用：同步锁屏与会话状态（兜底分布式通知遗漏），并结合键鼠空闲与看视频判定在不在电脑前。
    /// `videoPlaying` 懒求值：锁屏或键鼠活跃时不跨进程查 powerd。
    /// 返回非 nil 表示一段离开刚结束、需要按该时长套用自然休息。
    @discardableResult
    mutating func tick(now: Date, screenLocked: Bool, sessionInactive: Bool,
                       idleSeconds: TimeInterval, videoPlaying: () -> Bool) -> TimeInterval? {
        var settled: TimeInterval?
        if let span = setScreenLocked(screenLocked, now: now) { settled = span }
        if let span = setSessionInactive(sessionInactive, now: now) { settled = max(settled ?? 0, span) }

        if isUnavailable {
            present = false
            if awaySince == nil { awaySince = now }
            return settled
        }

        let clampedIdle = max(0, idleSeconds)
        let effectiveIdle: TimeInterval
        if let returned = lastReturnAt {
            effectiveIdle = min(clampedIdle, max(0, now.timeIntervalSince(returned)))
        } else {
            effectiveIdle = clampedIdle
        }

        var isPresent = effectiveIdle < Self.idleThreshold
        if !isPresent { isPresent = videoPlaying() }

        if !isPresent {
            if awaySince == nil {
                awaySince = now.addingTimeInterval(-effectiveIdle)
            }
            present = false
            return settled
        }

        present = true
        if let start = awaySince, effectiveIdle < Self.returnInputThreshold {
            awaySince = nil
            let span = max(0, now.timeIntervalSince(start))
            return settled.map { max($0, span) } ?? span
        }
        return settled
    }

    private mutating func finishUnavailableTransition(wasUnavailable: Bool, now: Date) -> TimeInterval? {
        if isUnavailable {
            present = false
            if awaySince == nil { awaySince = now }
            return nil
        }
        guard wasUnavailable else { return nil }
        lastReturnAt = now
        present = true
        guard let start = awaySince else { return nil }
        awaySince = nil
        return max(0, now.timeIntervalSince(start))
    }
}
