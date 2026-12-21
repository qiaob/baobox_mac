import XCTest

final class SystemPermissionNamingTests: XCTestCase {
    private func era(_ major: Int, _ minor: Int, _ patch: Int = 0) -> AccessibilityPermissionEra {
        AccessibilityPermissionEra(OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch))
    }

    func testEraByVersion() {
        XCTAssertEqual(era(14, 0), .accessibility)
        XCTAssertEqual(era(15, 7), .accessibility)
        XCTAssertEqual(era(26, 0), .accessibility)
        XCTAssertEqual(era(26, 9, 9), .accessibility)
        XCTAssertEqual(era(27, 0), .deviceControl)
        XCTAssertEqual(era(27, 2, 1), .deviceControl)
        XCTAssertEqual(era(27, 3), .protectionOverride)
        XCTAssertEqual(era(27, 10), .protectionOverride)
        XCTAssertEqual(era(28, 0), .protectionOverride)
    }

    private func plan(_ source: AccessibilityRequestSource, _ era: AccessibilityPermissionEra,
                      promptedBefore: Bool) -> [Bool] {
        let plan = AccessibilityRequestPlan(source: source, era: era, promptedBefore: promptedBefore)
        // 27.2 及以前每次都请求；27.3 起每次启动只请求一次。
        XCTAssertEqual(plan.promptsSystem, era != .protectionOverride || !promptedBefore)
        return [plan.opensSettings, plan.showsGuide]
    }

    func testBeforeOverrideKeepsSystemPromptFlow() {
        for era in [AccessibilityPermissionEra.accessibility, .deviceControl] {
            for prompted in [false, true] {
                XCTAssertEqual(plan(.passive, era, promptedBefore: prompted), [false, false])
                XCTAssertEqual(plan(.buttonOpeningSettings, era, promptedBefore: prompted), [true, false])
            }
            XCTAssertEqual(plan(.button, era, promptedBefore: false), [false, false])
            XCTAssertEqual(plan(.button, era, promptedBefore: true), [true, false])
        }
    }

    func testOverrideAlwaysShowsGuideAndButtonsOpenSettings() {
        for prompted in [false, true] {
            XCTAssertEqual(plan(.passive, .protectionOverride, promptedBefore: prompted), [false, true])
            XCTAssertEqual(plan(.button, .protectionOverride, promptedBefore: prompted), [true, true])
            XCTAssertEqual(plan(.buttonOpeningSettings, .protectionOverride, promptedBefore: prompted), [true, true])
        }
    }
}
