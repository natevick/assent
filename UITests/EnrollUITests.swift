import XCTest

@MainActor final class EnrollUITests: XCTestCase {
    func testEnrollsUnlocksAndDecides() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["BROKER_PREVIEW_URL"], let host = env["BROKER_PREVIEW_HOST"] else { throw XCTSkip("no preview server") }
        let app = XCUIApplication()
        app.launchEnvironment["BROKER_PREVIEW_URL"] = url
        app.launchEnvironment["BROKER_FACE"] = "hold"
        app.launch()
        forgetIfEnrolled(app)

        XCTAssertTrue(app.textFields["host"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["enroll"].isEnabled)
        type(app, "host", host)
        type(app, "label", "Simulator")
        type(app, "code", "ABCDE-FGHJK")
        app.buttons["enroll"].tap()
        XCTAssertTrue(app.staticTexts["problem"].waitForExistence(timeout: 10))
        attach(app, "refused")

        let field = app.textFields["code"]
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12))
        field.typeText(try await get("__code"))
        app.buttons["enroll"].tap()
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))

        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        app.buttons["unlock"].tap()
        XCTAssertTrue(app.staticTexts["Nothing waiting"].waitForExistence(timeout: 10))

        _ = try await get("__add?id=41")
        open(app, 41)
        XCTAssertEqual(app.staticTexts["commandText"].label, "git fetch --all")
        attach(app, "request")
        tapWhenEnabled(app.buttons["approve"])
        XCTAssertTrue(app.staticTexts["Approved #41"].waitForExistence(timeout: 10))

        _ = try await get("__add?id=42&root=1")
        open(app, 42)
        attach(app, "root")
        tapWhenEnabled(app.buttons["deny"])
        XCTAssertTrue(app.staticTexts["Denied #42"].waitForExistence(timeout: 10))

        _ = try await get("__add?id=43")
        open(app, 43)
        wait(app.buttons["approve"], "isEnabled == true")
        _ = try await get("__add?id=43&arg=--prune")
        wait(app.buttons["approve"], "isEnabled == false")
        XCTAssertTrue(app.staticTexts["notice"].label.contains("changed"))
        XCTAssertEqual(app.staticTexts["commandText"].label, "git fetch --all")
        attach(app, "changed")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        try await expectDecisions("41 approve\n42 deny\n")

        _ = try await get("__add?id=51")
        try await notify(app, 51, "Approve", shot: "notification")
        try await expectDecisions("41 approve\n42 deny\n51 approve\n")

        _ = try await get("__add?id=52")
        let old = try await get("__fp?id=52")
        _ = try await get("__add?id=52&arg=--prune")
        try await notify(app, 52, "Approve", fingerprint: old, shot: nil)
        XCTAssertTrue(springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Changed. Open the app.'")).firstMatch.waitForExistence(timeout: 15))
        attach(springboard, "stale")
        let replaced = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Changed. Open the app.'")).firstMatch
        replaced.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        if app.buttons["unlock"].waitForExistence(timeout: 3) { app.buttons["unlock"].tap() }
        XCTAssertTrue(app.staticTexts["commandText"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.navigationBars["#52"].exists)
        try await expectDecisions("41 approve\n42 deny\n51 approve\n")

        try await Task.sleep(for: .seconds(8))
        _ = try await get("__add?id=53")
        try await notify(app, 53, "Deny", shot: "long")
        try await expectDecisions("41 approve\n42 deny\n51 approve\n53 deny\n")

        _ = try await get("__add?id=54")
        try await notify(app, 54, "Open", shot: nil)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        if app.buttons["unlock"].waitForExistence(timeout: 5) { app.buttons["unlock"].tap() }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '54'")).firstMatch.waitForExistence(timeout: 10))
        attach(app, "opened")
        _ = try await get("__lock")
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["commandText"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["request-43"].exists)
    }

    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    private func notify(_ app: XCUIApplication, _ id: Int, _ action: String, fingerprint: String? = nil, shot: String?) async throws {
        XCUIDevice.shared.press(.home)
        let live = try await get("__fp?id=\(id)")
        _ = try await get("__wantpush?id=\(id)&fp=\(fingerprint ?? live)")
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Approval #\(id)")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 15))
        banner.press(forDuration: 1.2)
        let button = springboard.buttons[action].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        try await Task.sleep(for: .seconds(1))
        if let shot { attach(springboard, shot) }
        let command = springboard.staticTexts["cardCommand"].firstMatch
        XCTAssertTrue(command.waitForExistence(timeout: 5))
        XCTAssertTrue(command.isHittable)
        XCTAssertEqual(springboard.staticTexts["cardMore"].exists, id == 53)
        if id == 53 { XCTAssertGreaterThan(command.frame.height, 500) }
        button.tap()
    }

    private func expectDecisions(_ want: String) async throws {
        var got = ""
        for _ in 0..<20 {
            got = try await get("__decisions").split(separator: "\n").filter { !$0.hasPrefix("9") }.map { $0 + "\n" }.joined()
            if got == want { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertEqual(got, want)
    }

    private func get(_ path: String) async throws -> String {
        let base = ProcessInfo.processInfo.environment["BROKER_PREVIEW_URL"]!
        let (data, _) = try await URLSession.shared.data(from: URL(string: base + "/" + path)!)
        return String(decoding: data, as: UTF8.self)
    }

    private func open(_ app: XCUIApplication, _ id: Int) {
        let row = app.buttons["request-\(id)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.staticTexts["commandText"].waitForExistence(timeout: 10))
    }

    private func wait(_ element: XCUIElement, _ predicate: String) {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: predicate), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [done], timeout: 10), .completed)
    }

    private func tapWhenEnabled(_ element: XCUIElement) {
        wait(element, "isEnabled == true")
        element.tap()
    }

    private func forgetIfEnrolled(_ app: XCUIApplication) {
        let device = app.buttons["thisDevice"]
        guard device.waitForExistence(timeout: 3) else { return }
        device.tap()
        app.buttons["Forget this enrollment"].tap()
        app.buttons["Delete keys"].firstMatch.tap()
    }

    private func type(_ app: XCUIApplication, _ id: String, _ text: String) {
        app.textFields[id].tap()
        app.textFields[id].typeText(text)
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
