import XCTest

/// Walks through the app with the demo project, exporting once, and keeps a screenshot of every step.
final class ScreensTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testEnglish() { walk(language: "en") }
    func testArabic() { walk(language: "ar") }

    private func walk(language: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-demoProject", "-appLanguage", language]
        app.launch()
        func shot(_ name: String) {
            let a = XCTAttachment(screenshot: app.screenshot())
            a.name = "\(language)-\(name)"
            a.lifetime = .keepAlways
            add(a)
        }
        let project = app.buttons["project"].firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 20))
        shot("home")
        project.tap()
        XCTAssertTrue(app.buttons["play"].waitForExistence(timeout: 10))
        sleep(1)
        shot("editor")

        for tool in ["edit", "enhance", "noise", "filters", "equalizer", "effects"] {
            let b = app.buttons["tool.\(tool)"]
            var swipes = 0
            while !isOnScreen(b, app), swipes < 6 { swipeToolbar(app, rtl: language == "ar"); swipes += 1 }
            b.tap()
            XCTAssertTrue(app.buttons["panel.done"].waitForExistence(timeout: 5), tool)
            sleep(1)
            if tool == "filters" { app.buttons["preset.deepVoice"].tap(); sleep(1) }
            shot(tool)
            app.buttons["panel.done"].tap()
            sleep(1)
        }
        app.buttons["play"].tap()
        sleep(2)
        shot("playing")
        app.buttons["play"].tap()

        app.buttons["export"].tap()
        let start = app.buttons["startExport"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        shot("export")
        for _ in 0..<4 where !isOnScreen(start, app) { app.swipeUp() }
        start.tap()
        XCTAssertTrue(app.buttons["share"].waitForExistence(timeout: 60))
        shot("exported")
    }

    /// `isHittable` reports a test failure, not false, for buttons scrolled out of view.
    private func isOnScreen(_ e: XCUIElement, _ app: XCUIApplication) -> Bool {
        let f = e.frame
        return !f.isEmpty && app.frame.contains(CGPoint(x: f.midX, y: f.midY))
    }

    private func swipeToolbar(_ app: XCUIApplication, rtl: Bool) {
        let y = app.buttons["tool.import"].frame.midY / app.frame.height
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: rtl ? 0.2 : 0.8, dy: y))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: rtl ? 0.7 : 0.3, dy: y))
        from.press(forDuration: 0.05, thenDragTo: to)
    }
}
