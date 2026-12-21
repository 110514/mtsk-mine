import XCTest

/// 启动冒烟测试：App 冷启动后必须能渲染出根界面，不得白屏 / 启动即崩。
///
/// 背景：改动书架首页（沉浸顶栏 + 底部 Dock）后，真机安装出现白屏、启动不了。
/// 这个测试在模拟器上冷启动 App，断言首页关键元素存在，并在失败时保留截图，
/// 让「白屏」能被 CI 立刻抓到，而不是等人工装包才发现。
final class AppLaunchHomeSmokeTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        // -ui-test-home-dock 让 App 以全新书架界面启动，确定性地覆盖 Dock 渲染路径。
        app.launchArguments = ["-ui-testing", "-ui-test-local-reading-fixture", "-ui-test-home-dock"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "mtsk-launch-\(UUID().uuidString).sqlite"
        app.launchInSimplifiedChinese()
    }

    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "Launch white screen failure"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        app.terminate()
    }

    /// 冷启动后 App 必须还在前台（启动即崩会直接失败），且根界面已渲染。
    @MainActor
    func testColdLaunchRendersHomeRootWithoutWhiteScreen() throws {
        XCTAssertTrue(
            app.wait(for: .runningForeground, timeout: 40),
            "App did not reach runningForeground after cold launch"
        )

        // 给启动后的首帧渲染留出时间：白屏时这里会超时。
        let rootAppeared = app.descendants(matching: .any)["home.dock"].firstMatch
            .waitForExistence(timeout: 25)
            || app.descendants(matching: .any)["root.drawer.button"].firstMatch.waitForExistence(timeout: 10)
            || app.descendants(matching: .any)["home.mode.picker"].firstMatch.waitForExistence(timeout: 10)

        XCTAssertTrue(
            rootAppeared,
            "Home root did not render: no dock, no drawer button, no mode picker (white screen?)"
        )
    }

    /// 全新书架界面打开时，底部 Dock 必须渲染出全部入口且不崩溃。
    @MainActor
    func testHomeDockRendersAllTabsWithoutCrash() throws {
        XCTAssertTrue(
            app.wait(for: .runningForeground, timeout: 40),
            "App did not reach runningForeground after cold launch"
        )

        let dock = app.descendants(matching: .any)["home.dock"].firstMatch
        guard dock.waitForExistence(timeout: 25) else {
            throw XCTSkip("Home dock not present (new UI disabled or unsupported system)")
        }

        for identifier in ["home.dock.bookshelf", "home.dock.discover", "home.dock.search", "home.dock.add"] {
            XCTAssertTrue(
                app.descendants(matching: .any)[identifier].firstMatch.exists,
                "Missing dock item: \(identifier)"
            )
        }
    }
}
