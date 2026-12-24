import AppKit

/// 在跑的 App 的 bundle id，给会议检测用（docs/meeting/TECH_DESIGN.md §10「会议检测」）。
///
/// `NSWorkspace.runningApplications` 每轮主循环都给一批新对象，读一次 `bundleIdentifier` 就要向系统查一次：
/// 160 多个进程查一遍约 10 毫秒，会议检测每拍查两遍，以前占 Baobox 待机 CPU 的六分之一。
/// 改成只在名单变了时重查：监听 `runningApplications`（纯后台进程起来 / 退出也会通知，钉钉的 Tblive 这类靠它）。
@MainActor
final class MeetingRunningApps {
    private var observation: NSKeyValueObservation?
    private var cached: [String] = []
    private var readAt: Date?
    /// 名单刚变过：这个时候之前读到的都不算数，每次重查 —— 刚起来的 App 可能还读不到 bundle id。
    private var settlingUntil = Date.distantPast

    private static let settleWindow: TimeInterval = 5
    /// 没收到通知也隔这么久重查一次（兜底）。
    private static let maxAge: TimeInterval = 60

    func start() {
        guard observation == nil else { return }
        observation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            // 名单由 AppKit 在主线程更新：当场作废，同一轮里接着来的检测就用新名单。万一不在主线程，回去再动状态。
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.invalidate() }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.invalidate() } }
            }
        }
    }

    func stop() {
        observation?.invalidate()
        observation = nil
        cached = []
        readAt = nil
    }

    func bundleIDs(at now: Date) -> [String] {
        if let readAt, readAt >= settlingUntil {
            let age = now.timeIntervalSince(readAt)
            if age >= 0, age < Self.maxAge { return cached }
        }
        cached = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        readAt = now
        return cached
    }

    /// 名单变了（或调用方知道刚有 App 起来）：下次重查。
    func invalidate() {
        readAt = nil
        settlingUntil = Date().addingTimeInterval(Self.settleWindow)
    }
}
