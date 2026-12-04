import XCTest

@MainActor final class TabsUITests: XCTestCase {
    private static var enrolled = false
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testFiltersAndSearchNarrowActivity() async throws {
        try await start()
        _ = try await get("__activity")
        tab("Activity")
        let names = ["allowed", "denied", "grant", "timeout"]
        for name in names { XCTAssertTrue(row(name).waitForExistence(timeout: 10), name) }
        XCTAssertTrue(app.staticTexts["row-raw"].exists)
        attach(app, "activity")
        for (filter, name) in [("allowed", "allowed"), ("denied", "denied"), ("grants", "grant"), ("timeouts", "timeout")] {
            app.buttons["filter-\(filter)"].tap()
            XCTAssertTrue(row(name).waitForExistence(timeout: 5), filter)
            for other in names where other != name { XCTAssertTrue(row(other).waitForNonExistence(timeout: 5), "\(filter) shows \(other)") }
            XCTAssertFalse(app.staticTexts["row-raw"].exists)
        }
        app.buttons["filter-all"].tap()
        XCTAssertTrue(row("denied").waitForExistence(timeout: 5))
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("row-grant")
        XCTAssertTrue(row("allowed").waitForNonExistence(timeout: 5))
        XCTAssertTrue(row("grant").exists)
        XCTAssertFalse(app.staticTexts["row-raw"].exists)
    }

    func testDismissedAlertStaysAndTheBadgeDrops() async throws {
        try await start()
        _ = try await get("__alerts")
        let sent = try await get("__frames?type=alerts.dismiss")
        tab("Activity")
        try await badge(4)
        app.buttons["filter-alerts"].tap()
        let alert = app.staticTexts["alert-a1"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertEqual(alert.label, "**Deploy** failed, see https://evil.example/x and [this](https://evil.example/y)")
        XCTAssertEqual(app.links.matching(NSPredicate(format: "label CONTAINS 'evil'")).count, 0)
        attach(app, "alerts")
        reveal(app.buttons["dismiss-a1"])
        app.buttons["dismiss-a1"].tap()
        XCTAssertTrue(app.staticTexts["read-a1"].waitForExistence(timeout: 10))
        XCTAssertTrue(alert.exists)
        XCTAssertTrue(app.buttons["dismiss-a1"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["dismiss-a2"].exists)
        try await badge(3)
        let after = try await get("__frames?type=alerts.dismiss")
        XCTAssertEqual(after, sent + "{\"id\":\"a1\"}\n")
    }

    func testDeviceCodeLinksOnlyToAWS() async throws {
        try await start()
        _ = try await get("__alerts")
        tab("Activity")
        app.buttons["filter-alerts"].tap()
        XCTAssertTrue(app.staticTexts["code-c1"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["code-c1"].label, "ABCD-EFGH")
        let link = app.descendants(matching: .any)["codeLink-c1"].firstMatch
        XCTAssertTrue(link.exists)
        XCTAssertTrue([.link, .button].contains(link.elementType))
        XCTAssertTrue(app.staticTexts["code-c2"].exists)
        XCTAssertTrue(app.staticTexts["codeText-c2"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["codeLink-c2"].exists)
    }

    func testModeAsksBeforeWeakening() async throws {
        try await start()
        let sent = try await get("__frames?type=mode.set")
        tab("Settings")
        app.segmentedControls.buttons["1h"].tap()
        app.buttons["mode-bypass"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        attach(app, "bypass")
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5))
        try await Task.sleep(for: .seconds(1))
        try await expectModes(sent)

        app.buttons["mode-bypass"].tap()
        app.alerts.buttons["Start bypass"].tap()
        try await expectModes(sent + "{\"duration\":\"1h\",\"mode\":\"bypass\"}\n")
        wait(app.staticTexts["mode"].firstMatch, "label CONTAINS 'BYPASS '")
        attach(app, "settings")

        wait(app.buttons["mode-normal"], "isEnabled == true")
        app.buttons["mode-normal"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5))
        try await Task.sleep(for: .seconds(1))
        try await expectModes(sent + "{\"duration\":\"1h\",\"mode\":\"bypass\"}\n")

        app.buttons["mode-normal"].tap()
        app.alerts.buttons["Set normal"].tap()
        try await expectModes(sent + "{\"duration\":\"1h\",\"mode\":\"bypass\"}\n{\"mode\":\"normal\"}\n")
        wait(app.staticTexts["mode"].firstMatch, "label ENDSWITH 'NORMAL'")

        wait(app.buttons["mode-lockdown"], "isEnabled == true")
        app.buttons["mode-lockdown"].tap()
        try await expectModes(sent + "{\"duration\":\"1h\",\"mode\":\"bypass\"}\n{\"mode\":\"normal\"}\n{\"mode\":\"lockdown\"}\n")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        wait(app.staticTexts["mode"].firstMatch, "label ENDSWITH 'LOCKDOWN'")
    }

    func testSettingsShowsNotificationsDeviceAndAbout() async throws {
        try await start()
        tab("Settings")
        wait(app.staticTexts["notificationState"], "label ENDSWITH 'On'")
        let version = try await get("__version")
        let about = app.staticTexts["aboutVersion"]
        reveal(app.staticTexts["settingsDeviceID"])
        let device = try await get("__device")
        XCTAssertFalse(version.isEmpty || device.isEmpty)
        XCTAssertTrue(app.staticTexts["settingsDeviceID"].label.hasSuffix(device))
        reveal(about)
        wait(about, "label ENDSWITH '\(version)'")
        attach(app, "about")
        app.swipeDown()
        reveal(app.buttons["notificationSettings"])
        app.buttons["notificationSettings"].tap()
        let preferences = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        XCTAssertTrue(preferences.wait(for: .runningForeground, timeout: 10))
        preferences.terminate()
        app.activate()
        reveal(app.buttons["lock"])
        app.buttons["lock"].tap()
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.firstMatch.exists)
    }

    func testForgetInSettingsReturnsToEnroll() async throws {
        try await start()
        tab("Settings")
        reveal(app.buttons["settingsDevice"])
        app.buttons["settingsDevice"].tap()
        XCTAssertTrue(app.buttons["Forget this enrollment"].waitForExistence(timeout: 5))
        app.buttons["Forget this enrollment"].tap()
        Self.enrolled = false
        app.buttons["Delete keys"].firstMatch.tap()
        XCTAssertTrue(app.textFields["host"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.firstMatch.exists)
    }

    func testNotificationOpenLeavesActivityForTheRequest() async throws {
        try await start()
        _ = try await get("__add?id=61")
        tab("Activity")
        XCTAssertTrue(app.buttons["filter-alerts"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        let live = try await get("__fp?id=61")
        _ = try await get("__wantpush?id=61&fp=\(live)")
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Approval #61'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 20))
        banner.press(forDuration: 1.2)
        let open = springboard.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        let command = app.staticTexts["commandText"]
        XCTAssertTrue(command.waitForExistence(timeout: 15))
        XCTAssertTrue(command.isHittable)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '61'")).firstMatch.exists)
        attach(app, "from-activity")
        _ = try await get("__remove?id=61")
    }

    func testServerLockHidesEveryTab() async throws {
        try await start()
        _ = try await get("__activity")
        _ = try await get("__alerts")
        tab("Activity")
        XCTAssertTrue(row("allowed").waitForExistence(timeout: 10))
        app.buttons["filter-alerts"].tap()
        XCTAssertTrue(app.staticTexts["alert-a2"].waitForExistence(timeout: 10))
        tab("Settings")
        XCTAssertTrue(app.buttons["mode-bypass"].waitForExistence(timeout: 5))
        _ = try await get("__lock")
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.tabBars.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["filter-alerts"].exists)
        XCTAssertFalse(row("allowed").exists)
        XCTAssertFalse(app.staticTexts["alert-a2"].exists)
        XCTAssertFalse(app.buttons["mode-bypass"].exists)
        XCTAssertFalse(app.staticTexts["aboutVersion"].exists)
        attach(app, "locked")
        app.buttons["thisDevice"].tap()
        XCTAssertTrue(app.buttons["Forget this enrollment"].waitForExistence(timeout: 5))
    }

    func testDigitsOnlyAlertOpensAlertsNotARequest() async throws {
        try await start()
        _ = try await get("__add?id=62")
        _ = try await get("__list?alerts=62")
        XCUIDevice.shared.press(.home)
        let note = try await alert("62", "Digits alert")
        note.press(forDuration: 1.2)
        let open = springboard.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        XCTAssertFalse(springboard.buttons["Approve"].exists)
        XCTAssertFalse(springboard.buttons["Deny"].exists)
        attach(springboard, "alert-actions")
        open.tap()
        try openedAlerts()
        XCTAssertTrue(app.staticTexts["alert-62"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["commandText"].exists)
        attach(app, "digits-alert")
        _ = try await get("__remove?id=62")
    }

    func testDeviceCodeNotificationOpensAlerts() async throws {
        try await start()
        _ = try await get("__list?codes=code1")
        XCUIDevice.shared.press(.home)
        try await push("devicecode", "code1", "Code note", category: "BROKER_DEVICECODE")
        banner("Code note").tap()
        try openedAlerts()
        XCTAssertTrue(app.staticTexts["code-code1"].waitForExistence(timeout: 10))
    }

    func testDismissedAlertsNotificationGoesAndAnotherStays() async throws {
        try await start()
        _ = try await get("__list?alerts=gone1,keep1")
        tab("Activity")
        app.buttons["filter-alerts"].tap()
        XCTAssertTrue(app.staticTexts["alert-gone1"].waitForExistence(timeout: 10))
        for (id, title) in [("keep1", "Keep note"), ("gone1", "Gone note")] {
            _ = try await alert(id, title)
            try await Task.sleep(for: .seconds(7))
        }
        try await expectCenter(["Gone note": true], "before")
        reveal(app.buttons["dismiss-gone1"])
        app.buttons["dismiss-gone1"].tap()
        XCTAssertTrue(app.staticTexts["read-gone1"].waitForExistence(timeout: 10))
        try await Task.sleep(for: .seconds(9))
        try await expectCenter(["Gone note": false, "Keep note": true], "after")
    }

    func testAlertTappedWhileLockedOpensAfterUnlock() async throws {
        try await start()
        _ = try await get("__list?alerts=locked1")
        _ = try await get("__lock")
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 30))
        XCUIDevice.shared.press(.home)
        _ = try await get("__add?id=63")
        let live = try await get("__fp?id=63")
        _ = try await get("__wantpush?id=63&fp=\(live)")
        XCTAssertTrue(banner("Approval #63").waitForExistence(timeout: 20))
        banner("Approval #63").tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        _ = try await alert("locked1", "Locked note")
        banner("Locked note").tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["filter-alerts"].exists)
        app.buttons["unlock"].tap()
        try openedAlerts()
        XCTAssertTrue(app.staticTexts["alert-locked1"].waitForExistence(timeout: 10))
        _ = try await get("__remove?id=63")
    }

    func testLateAlertsFrameAfterReconnectKeepsNotifications() async throws {
        try await start()
        _ = try await get("__list?alerts=late1")
        tab("Activity")
        app.buttons["filter-alerts"].tap()
        XCTAssertTrue(app.staticTexts["alert-late1"].waitForExistence(timeout: 10))
        _ = try await alert("late1", "Late note")
        try await Task.sleep(for: .seconds(7))
        _ = try await get("__down")
        try await Task.sleep(for: .seconds(2))
        _ = try await get("__up?hold=3000")
        try await Task.sleep(for: .seconds(8))
        try await expectCenter(["Late note": true], "late")
    }

    private func session(_ alerts: String, _ query: String = "", read: String = "") async throws {
        try await start()
        _ = try await get("__sessions?" + query)
        _ = try await get("__list?alerts=\(alerts)&read=\(read)")
        tab("Activity")
        app.buttons["filter-alerts"].tap()
    }

    private func form(_ alert: String) {
        let button = app.buttons["start-\(alert)"]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        wait(button, "isEnabled == true")
        button.tap()
        XCTAssertTrue(app.buttons["sessionStart"].waitForExistence(timeout: 10))
    }

    private func pressStart() {
        wait(app.buttons["sessionStart"], "isEnabled == true")
        app.buttons["sessionStart"].tap()
    }

    private func text(_ id: String) -> XCUIElement { app.staticTexts[id].firstMatch }

    private func alertAction(_ title: String, _ name: String) {
        banner(title).press(forDuration: 1.2)
        let action = springboard.buttons[name].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 10))
        action.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    }

    private func calls() async throws -> [[String]] {
        try await get("__argv").split(separator: "\n").map { try JSONDecoder().decode([String].self, from: Data($0.utf8)) }
    }

    func testAlertStartsASessionAndShowsIt() async throws {
        try await session("go1")
        form("go1")
        XCTAssertTrue(text("sessionWhere").waitForExistence(timeout: 10))
        XCTAssertEqual(text("sessionWhere").label, "natevick (local) · /home/natevick/app")
        let editor = app.textViews["sessionMessage"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue((editor.value as? String)?.hasPrefix("Norm alert go1 (") == true)
        editor.tap()
        editor.typeText("EDITED ")
        let typed = editor.value as? String ?? ""
        XCTAssertTrue(typed.contains("EDITED"), typed)
        attach(app, "session-form")
        pressStart()
        XCTAssertTrue(text("sessionOutcome").waitForExistence(timeout: 15))
        XCTAssertEqual(text("sessionOutcome").label, "Started.")
        XCTAssertEqual(text("sessionSentName").label, "alert-go1")
        let made = try await calls()
        XCTAssertEqual(made.count, 3)
        XCTAssertEqual(made.last, ["agent", "prompt", "w7:p1", typed.trimmingCharacters(in: .whitespacesAndNewlines)])
        XCTAssertTrue(made[0].contains("/home/natevick/app") && made[0].contains("alert-go1"))
        app.buttons["sessionShow"].tap()
        wait(text("sessionShown"), "label == 'Rex has it.'")
        XCTAssertEqual(text("sessionSentName").label, "alert-go1")
        let posts = try await get("__posts")
        XCTAssertEqual(posts, "1 1")
        attach(app, "session-shown")
        app.buttons["sessionClose"].tap()
        XCTAssertTrue(text("sessionOutcome").waitForNonExistence(timeout: 5))
    }

    func testDoubleTapStartsOnce() async throws {
        try await session("dbl1", "env=BW_FAKE_CREATE_DELAY_MS%3D3000")
        form("dbl1")
        wait(app.buttons["sessionStart"], "isEnabled == true")
        app.buttons["sessionStart"].doubleTap()
        XCTAssertTrue(text("sessionOutcome").waitForExistence(timeout: 20))
        let posts = try await get("__posts")
        XCTAssertEqual(posts, "1 0")
        let count = try await calls().filter { $0.contains("create") }.count
        XCTAssertEqual(count, 1)
    }

    func testDoubleTapShowsOnce() async throws {
        try await session("dbl2", "hold=3000")
        form("dbl2")
        pressStart()
        XCTAssertTrue(app.buttons["sessionShow"].waitForExistence(timeout: 15))
        app.buttons["sessionShow"].doubleTap()
        wait(text("sessionShown"), "label == 'Asked. Switch to Rex now.'")
        wait(text("sessionShown"), "label == 'Rex has it.'")
        let posts = try await get("__posts")
        XCTAssertEqual(posts, "1 1")
    }

    func testOpeningTheFormSendsNothing() async throws {
        try await session("open1")
        form("open1")
        try await Task.sleep(for: .seconds(4))
        app.buttons["sessionClose"].tap()
        XCUIDevice.shared.press(.home)
        _ = try await alert("open1", "Open note")
        alertAction("Open note", "Start session")
        XCTAssertTrue(app.buttons["sessionStart"].waitForExistence(timeout: 15))
        try await Task.sleep(for: .seconds(4))
        app.buttons["sessionClose"].tap()
        XCUIDevice.shared.press(.home)
        try await push("alert", "open1", "Many note", category: "BROKER_ALERT", count: 2)
        alertAction("Many note", "Start session")
        try openedAlerts()
        try await Task.sleep(for: .seconds(4))
        let posts = try await get("__posts")
        XCTAssertEqual(posts, "0 0")
        let made = try await calls()
        XCTAssertTrue(made.isEmpty)
    }

    func testReopeningDuringAStartShowsThatStart() async throws {
        try await session("one1,two1", "env=BW_FAKE_CREATE_DELAY_MS%3D8000")
        form("one1")
        pressStart()
        XCTAssertTrue(text("sessionSentName").waitForExistence(timeout: 5))
        app.buttons["sessionHide"].tap()
        XCTAssertTrue(text("sessionSentName").waitForNonExistence(timeout: 5))
        app.buttons["start-two1"].tap()
        XCTAssertTrue(text("sessionSentName").waitForExistence(timeout: 5))
        XCTAssertEqual(text("sessionSentName").label, "alert-one1")
        XCTAssertFalse(app.buttons["sessionStart"].exists)
        XCTAssertTrue(text("sessionOutcome").waitForExistence(timeout: 20))
        XCTAssertEqual(text("sessionSentName").label, "alert-one1")
        let posts = try await get("__posts")
        XCTAssertEqual(posts, "1 0")
    }

    func testLeavingDuringAStartKeepsItsOutcome() async throws {
        try await session("leave1", "env=BW_FAKE_CREATE_DELAY_MS%3D5000")
        form("leave1")
        pressStart()
        XCTAssertTrue(text("sessionSentName").waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(8))
        app.activate()
        XCTAssertTrue(text("sessionOutcome").waitForExistence(timeout: 15))
        XCTAssertEqual(text("sessionOutcome").label, "Started.")
        XCTAssertEqual(text("sessionSentName").label, "alert-leave1")
        let posts = try await get("__posts")
        XCTAssertEqual(posts, "1 0")
    }

    func testStartSessionActionOpensTheFormAfterUnlock() async throws {
        try await session("act1")
        _ = try await get("__lock")
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 30))
        XCUIDevice.shared.press(.home)
        _ = try await alert("act1", "Action note")
        alertAction("Action note", "Start session")
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["sessionStart"].exists)
        app.buttons["unlock"].tap()
        XCTAssertTrue(app.buttons["sessionStart"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.textFields["sessionName"].value as? String, "alert-act1")
        attach(app, "session-from-action")
        _ = try await get("__list?alerts=act1,act2")
        _ = try await alert("act2", "Second note")
        alertAction("Second note", "Start session")
        wait(app.textFields["sessionName"], "value == 'alert-act2'")
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(app.textFields["sessionName"].value as? String, "alert-act2")
        app.buttons["sessionClose"].tap()
        XCUIDevice.shared.press(.home)
        _ = try await get("__lock")
        _ = try await alert("act1", "Third note")
        alertAction("Third note", "Start session")
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 15))
        app.buttons["unlock"].tap()
        XCTAssertTrue(app.buttons["sessionStart"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.textFields["sessionName"].value as? String, "alert-act1")
    }

    func testGroupedAlertStartOpensOnlyTheList() async throws {
        try await session("grp1,grp2")
        XCUIDevice.shared.press(.home)
        try await push("alert", "grp1", "Group note", category: "BROKER_ALERT", count: 2)
        alertAction("Group note", "Start session")
        try openedAlerts()
        try await Task.sleep(for: .seconds(3))
        XCTAssertFalse(app.buttons["sessionStart"].exists)
    }

    func testUnlistedAlertOpensNoForm() async throws {
        try await session("here1")
        XCUIDevice.shared.press(.home)
        _ = try await alert("nothere1", "Unlisted note")
        alertAction("Unlisted note", "Start session")
        XCTAssertTrue(text("alertsProblem").waitForExistence(timeout: 15))
        XCTAssertEqual(text("alertsProblem").label, "That alert is not listed now.")
        XCTAssertFalse(app.buttons["sessionStart"].exists)
        app.buttons["Try again"].tap()
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(text("alertsProblem").waitForExistence(timeout: 15))
        XCTAssertEqual(text("alertsProblem").label, "That alert is not listed now.")
        XCTAssertFalse(app.buttons["sessionStart"].exists)
        _ = try await get("__list?alerts=here1,nothere1")
        app.buttons["Try again"].tap()
        XCTAssertTrue(app.buttons["sessionStart"].waitForExistence(timeout: 10))
    }

    func testALockKeepsTheOutcome() async throws {
        try await session("lock1", "env=BW_FAKE_CREATE_DELAY_MS%3D6000")
        form("lock1")
        pressStart()
        XCTAssertTrue(text("sessionSentName").waitForExistence(timeout: 5))
        _ = try await get("__lock")
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 30))
        XCTAssertFalse(text("sessionSentName").exists)
        try await Task.sleep(for: .seconds(6))
        _ = try await get("__net?unlock=refuse")
        app.buttons["unlock"].tap()
        says(text("connection"), unreachable)
        XCTAssertFalse(app.buttons["sessionShow"].exists)
        XCTAssertFalse(text("sessionOutcome").exists)
        _ = try await get("__net")
        XCTAssertTrue(text("sessionOutcome").waitForExistence(timeout: 15))
        XCTAssertEqual(text("sessionOutcome").label, "Started.")
        XCTAssertEqual(text("sessionSentName").label, "alert-lock1")
        XCTAssertTrue(app.buttons["sessionShow"].exists)
        let posts = try await get("__posts")
        XCTAssertEqual(posts, "1 0")
    }

    func testInvalidFieldsDisableStart() async throws {
        try await session("bad1")
        form("bad1")
        wait(app.buttons["sessionStart"], "isEnabled == true")
        let name = app.textFields["sessionName"]
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20))
        wait(app.buttons["sessionStart"], "isEnabled == false")
        XCTAssertEqual(text("sessionProblem").label, "Name the session.")
        name.typeText("ok")
        wait(app.buttons["sessionStart"], "isEnabled == true")
    }

    func testStartIsOffWhileTheBrokerIsDown() async throws {
        try await session("down1")
        let button = app.buttons["start-down1"]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        wait(button, "isEnabled == true")
        _ = try await get("__down")
        wait(button, "isEnabled == false")
        _ = try await get("__up")
        wait(button, "isEnabled == true")
        form("down1")
        wait(app.buttons["sessionStart"], "isEnabled == true")
        _ = try await get("__down")
        wait(app.buttons["sessionStart"], "isEnabled == false")
        _ = try await get("__up")
        wait(app.buttons["sessionStart"], "isEnabled == true")
    }

    func testReadAlertOffersStart() async throws {
        try await session("seen1", read: "seen1")
        XCTAssertTrue(app.staticTexts["read-seen1"].waitForExistence(timeout: 10))
        form("seen1")
    }

    func testFormWithoutMachinesOffersTryAgain() async throws {
        try await session("none1", "agents=none")
        form("none1")
        XCTAssertTrue(text("sessionOptions").waitForExistence(timeout: 10))
        wait(text("sessionOptions"), "label BEGINSWITH 'The broker lists no'")
        XCTAssertFalse(app.buttons["sessionStart"].isEnabled)
        _ = try await get("__sessions")
        app.buttons["sessionTryAgain"].tap()
        wait(app.buttons["sessionStart"], "isEnabled == true")
    }

    func testStartSessionActionWaitsForTheBroker() async throws {
        try await session("wait1")
        XCUIDevice.shared.press(.home)
        _ = try await alert("wait1", "Wait note")
        _ = try await get("__down")
        alertAction("Wait note", "Start session")
        try openedAlerts()
        try await Task.sleep(for: .seconds(5))
        XCTAssertFalse(app.buttons["sessionStart"].exists)
        XCTAssertNotEqual(text("alertsProblem").exists ? text("alertsProblem").label : "", "That alert is not listed now.")
        _ = try await get("__up?hold=2000")
        XCTAssertTrue(app.buttons["sessionStart"].waitForExistence(timeout: 20))
    }

    func testTapOverAnOpenFormClosesIt() async throws {
        try await session("over1")
        form("over1")
        _ = try await get("__add?id=64")
        XCUIDevice.shared.press(.home)
        let live = try await get("__fp?id=64")
        _ = try await get("__wantpush?id=64&fp=\(live)")
        XCTAssertTrue(banner("Approval #64").waitForExistence(timeout: 20))
        alertAction("Approval #64", "Open")
        let command = app.staticTexts["commandText"]
        XCTAssertTrue(command.waitForExistence(timeout: 15))
        XCTAssertTrue(command.isHittable)
        XCTAssertFalse(app.buttons["sessionStart"].exists)
        let posts = try await get("__posts")
        XCTAssertEqual(posts, "0 0")
        _ = try await get("__remove?id=64")
    }

    private func counts() async throws -> [Int] {
        try await get("__unlocks").split(separator: " ").compactMap { Int($0) }
    }

    private func nonces(_ want: Int, within seconds: Int = 15) async throws {
        var got: [Int] = []
        for _ in 0..<(seconds * 2) {
            got = try await counts()
            if got[1] == want { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertEqual(got[1], want)
    }

    private func reopen(_ net: String = "", face: String? = nil) async throws {
        try await start()
        app.terminate()
        _ = try await get("__net?reset=1&unlock=\(net)")
        app.launchEnvironment["BROKER_FACE"] = face
        app.launch()
    }

    private var tabBar: XCUIElement { app.tabBars.buttons["Activity"] }

    private func says(_ element: XCUIElement, _ sentence: String, within seconds: TimeInterval = 20) {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", sentence), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [done], timeout: seconds), .completed, sentence)
    }

    private func connected() {
        XCTAssertTrue(app.staticTexts["Nothing waiting"].waitForExistence(timeout: 20))
        XCTAssertFalse(text("connection").exists)
    }

    private let unreachable = "Cannot reach the broker. Check that Tailscale is on."

    func testOpeningTheAppUnlocksWithoutAButton() async throws {
        try await reopen()
        connected()
        let got = try await counts()
        XCTAssertEqual(got, [1, 1, 1])
    }

    func testTheAppOpensWhileTheBrokerIsUnreachable() async throws {
        try await reopen("refuse")
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10))
        says(text("connection"), "Connecting to the broker…")
        says(text("connection"), unreachable)
        tab("Activity")
        XCTAssertTrue(text("connection").exists)
        tab("Settings")
        XCTAssertTrue(text("connection").exists)
        let got = try await counts()
        XCTAssertEqual(got[2], 0)
        attach(app, "connecting")
    }

    func testTheAppConnectsByItselfWhenTheNetworkReturns() async throws {
        try await reopen("refuse")
        says(text("connection"), unreachable)
        try await Task.sleep(for: .seconds(6))
        _ = try await get("__net")
        connected()
        let got = try await counts()
        XCTAssertGreaterThan(got[0], 2)
        XCTAssertEqual(got[1], 1)
        XCTAssertEqual(got[2], 1)
    }

    func testGivingUpSaysWhyAndOffersTryAgain() async throws {
        try await reopen("refuse")
        XCTAssertTrue(app.buttons["tryAgain"].waitForExistence(timeout: 70))
        XCTAssertEqual(text("connection").label, unreachable)
        for name in ["Approvals", "Activity", "Settings"] {
            tab(name)
            XCTAssertTrue(app.buttons["tryAgain"].exists)
            for word in ["reconnecting", "Loading"] {
                XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", word)).count, 0, word)
            }
        }
        attach(app, "gave-up")
        try await nonces(1)
        try await Task.sleep(for: .seconds(3))
        try await nonces(1)
        _ = try await get("__net")
        app.buttons["tryAgain"].tap()
        tab("Approvals")
        connected()
        try await nonces(2)
    }

    func testALostAnswerAsksForFaceIDAgain() async throws {
        try await reopen("lose")
        XCTAssertTrue(app.buttons["tryAgain"].waitForExistence(timeout: 20))
        XCTAssertEqual(text("connection").label, "The broker got this but its answer was lost. Try again.")
        try await Task.sleep(for: .seconds(5))
        try await nonces(1)
        app.buttons["tryAgain"].tap()
        connected()
        try await nonces(2)
    }

    func testLockNowDoesNotAskAgain() async throws {
        try await reopen()
        connected()
        tab("Settings")
        reveal(app.buttons["lock"])
        app.buttons["lock"].tap()
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        XCTAssertEqual(text("lockedWhy").label, "Locked.")
        XCTAssertEqual(app.buttons["unlock"].label, "Use Face ID")
        try await Task.sleep(for: .seconds(5))
        XCTAssertTrue(app.buttons["unlock"].exists)
        try await nonces(1)
        app.buttons["unlock"].tap()
        connected()
        try await nonces(2)
    }

    func testACancelledFaceIDDoesNotAskInALoop() async throws {
        try await reopen(face: "once")
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        XCTAssertTrue(text("problem").label.hasPrefix("Face ID did not finish"))
        try await Task.sleep(for: .seconds(5))
        XCTAssertTrue(app.buttons["unlock"].exists)
        let got = try await counts()
        XCTAssertEqual(got[0], 0)
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(2))
        app.activate()
        connected()
        try await nonces(1)
    }

    func testComingBackAsksOnce() async throws {
        try await reopen()
        connected()
        tab("Settings")
        reveal(app.buttons["lock"])
        app.buttons["lock"].tap()
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(2))
        app.activate()
        connected()
        try await Task.sleep(for: .seconds(5))
        try await nonces(2)
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(2))
        app.activate()
        connected()
        try await Task.sleep(for: .seconds(3))
        try await nonces(2)
    }

    func testAServerLockAsksOnce() async throws {
        try await reopen()
        connected()
        _ = try await get("__lock")
        try await nonces(2, within: 40)
        connected()
        try await Task.sleep(for: .seconds(5))
        try await nonces(2)
        _ = try await get("__lock")
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 40))
        XCTAssertEqual(text("lockedWhy").label, "The broker ended this session.")
        try await Task.sleep(for: .seconds(5))
        XCTAssertTrue(app.buttons["unlock"].exists)
        try await nonces(2)
    }

    func testNothingIsShownOrSentBeforeTheSession() async throws {
        try await start()
        _ = try await get("__alerts")
        _ = try await get("__add?id=65")
        app.terminate()
        _ = try await get("__net?reset=1&unlock=refuse")
        app.launchEnvironment["BROKER_FACE"] = nil
        app.launch()
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10))
        says(text("connection"), unreachable)
        XCTAssertFalse(app.buttons["request-65"].exists)
        tab("Activity")
        XCTAssertFalse(app.buttons["filter-alerts"].exists)
        XCTAssertFalse(app.staticTexts["alert-a1"].exists)
        tab("Settings")
        for mode in ["mode-normal", "mode-lockdown", "mode-bypass"] {
            reveal(app.buttons[mode])
            XCTAssertFalse(app.buttons[mode].isEnabled)
        }
        XCTAssertFalse(text("mode").exists)
        XCTAssertFalse(text("status").exists)
        try await Task.sleep(for: .seconds(4))
        let paths = try await get("__paths")
        XCTAssertEqual(Set(paths.split(separator: "\n").map(String.init)).subtracting(["/api/device/push"]), ["/api/device/unlock"])
        _ = try await get("__remove?id=65")
    }

    func testLockNowDropsALateAnswer() async throws {
        try await reopen("refuse")
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10))
        tab("Settings")
        reveal(app.buttons["lock"])
        _ = try await get("__net?reset=1&unlock=hold")
        for _ in 0..<40 {
            if try await counts()[2] == 1 { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        let got = try await counts()
        XCTAssertEqual(got, [1, 1, 1])
        app.buttons["lock"].tap()
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 5))
        _ = try await get("__net")
        try await Task.sleep(for: .seconds(4))
        XCTAssertTrue(app.buttons["unlock"].exists)
        XCTAssertFalse(tabBar.exists)
        XCTAssertEqual(text("lockedWhy").label, "Locked.")
        try await nonces(1)
    }

    func testLeavingResumesTheSameRequest() async throws {
        try await reopen("refuse")
        says(text("connection"), unreachable)
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(3))
        let before = try await counts()[0]
        try await Task.sleep(for: .seconds(5))
        let after = try await counts()[0]
        XCTAssertEqual(before, after)
        _ = try await get("__net")
        app.activate()
        connected()
        try await nonces(1)

        app.terminate()
        _ = try await get("__net?reset=1&unlock=hold")
        app.launch()
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(1))
        _ = try await get("__net")
        try await Task.sleep(for: .seconds(2))
        app.activate()
        connected()
        let got = try await counts()
        XCTAssertEqual(got, [1, 1, 1])
    }

    func testAWebServerRestartIsResent() async throws {
        try await reopen("busy")
        connected()
        let got = try await counts()
        XCTAssertEqual(got, [2, 1, 1])
    }

    private func push(_ type: String, _ id: String, _ title: String, category: String, count: Int = 1) async throws {
        var payload: [String: Any] = ["aps": ["alert": ["title": title, "body": "Open the app to read it."], "category": category,
                                              "sound": "default", "thread-id": id], "t": type, "id": id]
        if count > 1 { payload["n"] = count }
        let body = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        var parts = URLComponents()
        parts.queryItems = [URLQueryItem(name: "body", value: body)]
        _ = try await get("__wantraw?" + parts.percentEncodedQuery!.replacingOccurrences(of: "+", with: "%2B"))
        XCTAssertTrue(banner(title).waitForExistence(timeout: 20), title)
    }

    private func alert(_ id: String, _ title: String) async throws -> XCUIElement {
        try await push("alert", id, title, category: "BROKER_ALERT")
        return banner(title)
    }

    private func banner(_ title: String) -> XCUIElement {
        springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    private func openedAlerts() throws {
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        let filter = app.buttons["filter-alerts"]
        XCTAssertTrue(filter.waitForExistence(timeout: 15))
        wait(filter, "isSelected == true")
        XCTAssertFalse(app.staticTexts["commandText"].exists)
    }

    private func expectCenter(_ want: [String: Bool], _ name: String) async throws {
        let kept = want.filter(\.value).map(\.key)
        XCTAssertFalse(kept.isEmpty)
        for title in want.keys { XCTAssertTrue(banner(title).waitForNonExistence(timeout: 20), title) }
        for attempt in 0..<4 where !kept.allSatisfy({ banner($0).exists }) {
            let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: attempt % 2 == 0 ? 0.2 : 0.5, dy: 0.0))
            top.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.95)))
            try await Task.sleep(for: .seconds(2))
        }
        attach(springboard, "center-\(name)")
        for title in kept { XCTAssertTrue(banner(title).waitForExistence(timeout: 5), title) }
        for title in want.keys where want[title] == false { XCTAssertFalse(banner(title).exists, title) }
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        try await Task.sleep(for: .seconds(1))
    }

    private func start() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["BROKER_PREVIEW_URL"], let host = env["BROKER_PREVIEW_HOST"] else { throw XCTSkip("no preview server") }
        _ = try await get("__mode?mode=normal")
        _ = try await get("__noalerts")
        _ = try await get("__net?reset=1")
        app.launchEnvironment["BROKER_PREVIEW_URL"] = url
        app.launchEnvironment["BROKER_FACE"] = "hold"
        app.launch()
        if !Self.enrolled {
            _ = try await get("__revoke")
            for id in 41...60 { _ = try await get("__remove?id=\(id)") }
            let device = app.buttons["thisDevice"]
            if device.waitForExistence(timeout: 3) {
                device.tap()
                app.buttons["Forget this enrollment"].tap()
                app.buttons["Delete keys"].firstMatch.tap()
            }
            XCTAssertTrue(app.textFields["host"].waitForExistence(timeout: 10))
            for (id, text) in [("host", host), ("label", "Tabs"), ("code", try await get("__code"))] {
                app.textFields[id].tap()
                app.textFields[id].typeText(text)
            }
            app.buttons["enroll"].tap()
            XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
            let allow = springboard.buttons["Allow"]
            if allow.waitForExistence(timeout: 5) { allow.tap() }
            Self.enrolled = true
        }
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        app.buttons["unlock"].tap()
        XCTAssertTrue(app.tabBars.buttons["Activity"].waitForExistence(timeout: 10))
    }

    private func tab(_ name: String) { app.tabBars.buttons[name].tap() }

    private func row(_ name: String) -> XCUIElement { app.staticTexts["echo row-\(name)"] }

    private func badge(_ count: Int) async throws {
        wait(app.tabBars.buttons["Activity"], "value CONTAINS '\(count)'")
    }

    private func reveal(_ element: XCUIElement) {
        for _ in 0..<6 where !element.exists || !element.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.exists && element.isHittable)
    }

    private func expectModes(_ want: String) async throws {
        var got = ""
        for _ in 0..<20 {
            got = try await get("__frames?type=mode.set")
            if got == want { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(got, want)
    }

    private func get(_ path: String) async throws -> String {
        let base = ProcessInfo.processInfo.environment["BROKER_PREVIEW_URL"] ?? ""
        guard let url = URL(string: base + "/" + path) else { throw XCTSkip("no preview server") }
        let (data, _) = try await URLSession.shared.data(from: url)
        return String(decoding: data, as: UTF8.self)
    }

    private func wait(_ element: XCUIElement, _ predicate: String) {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: predicate), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [done], timeout: 10), .completed, predicate)
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private let signedOutSentence = "Built-in Tailscale is signed out. Sign in in Settings, or turn it off to use the Tailscale app."

    private func tailnetLaunch(_ env: [String: String], face: String? = "hold") throws {
        let preview = ProcessInfo.processInfo.environment
        guard let url = preview["BROKER_PREVIEW_URL"] else { throw XCTSkip("no preview server") }
        app.launchEnvironment["BROKER_PREVIEW_URL"] = url
        app.launchEnvironment["BROKER_FACE"] = face
        for (key, value) in env { app.launchEnvironment[key] = value }
        if let record = preview["BROKER_TAILNET_RECORD"] { app.launchEnvironment["BROKER_TAILNET_RECORD"] = record }
        app.launch()
    }

    private func forgetIfEnrolled() {
        let device = app.buttons["thisDevice"]
        if device.waitForExistence(timeout: 3) {
            device.tap()
            app.buttons["Forget this enrollment"].tap()
            app.buttons["Delete keys"].firstMatch.tap()
        }
        Self.enrolled = false
        XCTAssertTrue(app.textFields["host"].waitForExistence(timeout: 10))
    }

    private func fillEnrollFields() async throws {
        let host = ProcessInfo.processInfo.environment["BROKER_PREVIEW_HOST"] ?? ""
        for (id, text) in [("host", host), ("label", "Tabs"), ("code", try await get("__code"))] {
            app.textFields[id].tap()
            app.textFields[id].typeText(text)
        }
    }

    private func flip(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }

    private func tailscaleText(_ id: String, _ want: String) {
        let element = app.staticTexts[id].firstMatch
        reveal(element)
        wait(element, "label == '\(want)' OR label ENDSWITH ', \(want)'")
    }

    private func openTailscaleSettings() {
        if app.buttons["unlock"].waitForExistence(timeout: 5) { app.buttons["unlock"].tap() }
        XCTAssertTrue(app.tabBars.buttons["Settings"].waitForExistence(timeout: 15))
        tab("Settings")
    }

    func testEnrollNeedsTailscaleFirst() async throws {
        try tailnetLaunch(["BROKER_TAILNET": "needsLogin", "BROKER_TAILNET_AFTER": "20:running"])
        forgetIfEnrolled()
        reveal(app.buttons["tsSignIn"])
        tailscaleText("tsLoginURL", "https://login.tailscale.com/a/preview")
        app.swipeDown()
        try await fillEnrollFields()
        let enroll = app.buttons["enroll"]
        XCTAssertFalse(enroll.isEnabled)
        XCTAssertTrue(app.staticTexts["enrollNeedsTailscale"].exists)
        attach(app, "enroll-needs-tailscale")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: enroll)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 30), .completed)
        enroll.tap()
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        Self.enrolled = true
    }

    func testSettingsShowsTheTailscaleDevice() async throws {
        try await start()
        tab("Settings")
        let toggle = app.switches["builtIn"]
        reveal(toggle)
        XCTAssertEqual(toggle.value as? String, "1")
        tailscaleText("tsAccount", "owner@example.com")
        tailscaleText("tsControl", "controlplane.tailscale.com")
        let field = app.textFields["tsHostname"]
        reveal(field)
        XCTAssertEqual(field.value as? String, "assent-simulator")
        tailscaleText("tsState", "Connected")
        tailscaleText("tsAddress", "100.64.0.7")
        tailscaleText("tsDevice", "assent-simulator.tailnet-test.ts.net")
        let expires = app.staticTexts["tsExpires"]
        reveal(expires)
        XCTAssertTrue(expires.label.contains("2027"), expires.label)
        tailscaleText("tsRelay", "sea")
        tailscaleText("tsDevices", "1")
        tailscaleText("tsUDP", "Yes")
        tailscaleText("tsBroker", "Direct")
        XCTAssertTrue(app.buttons["tsSignOut"].exists)
        attach(app, "tailscale-settings")
        reveal(field)
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40) + "assent-test\n")
        tailscaleText("tsDevice", "assent-test.tailnet-test.ts.net")
        reveal(field)
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40) + "Bad Name\n")
        tailscaleText("tsHostnameProblem", "Use lowercase letters, digits and hyphens.")
        wait(field, "value == 'assent-test'")
    }

    func testTheUnlockWaitsForTailscale() async throws {
        try await start()
        app.terminate()
        _ = try await get("__net?reset=1")
        let before = try await counts()
        try tailnetLaunch(["BROKER_TAILNET": "starting", "BROKER_TAILNET_AFTER": "5:running"], face: nil)
        says(text("connection"), "Connecting to Tailscale…", within: 10)
        attach(app, "waiting-for-tailscale")
        let during = try await counts()
        XCTAssertEqual(during, before)
        connected()
        let after = try await counts()
        XCTAssertEqual(after[2], before[2] + 1)
    }

    func testTheUnlockSaysTailscaleIsSignedOut() async throws {
        try await start()
        app.terminate()
        _ = try await get("__net?reset=1")
        let before = try await counts()
        try tailnetLaunch(["BROKER_TAILNET": "needsLogin"], face: nil)
        says(text("connection"), signedOutSentence)
        try await Task.sleep(for: .seconds(2))
        let after = try await counts()
        XCTAssertEqual(after, before)
    }

    func testSignOutAsksFirst() async throws {
        try tailnetLaunch([:])
        forgetIfEnrolled()
        try await fillEnrollFields()
        let enroll = app.buttons["enroll"]
        wait(enroll, "isEnabled == true")
        let signOut = app.buttons["tsSignOut"]
        reveal(signOut)
        signOut.tap()
        let alert = app.alerts["Sign out of Tailscale?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        wait(alert, "exists == false")
        tailscaleText("tsState", "Connected")
        tailscaleText("tsAddress", "100.64.0.7")
        reveal(signOut)
        signOut.tap()
        if !alert.waitForExistence(timeout: 3) { signOut.tap() }
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Sign out"].tap()
        XCTAssertTrue(app.buttons["tsSignIn"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["tsAddress"].exists)
        app.swipeDown()
        app.swipeDown()
        wait(enroll, "isEnabled == false")
    }

    func testTheRealNodeOffersALoginLink() async throws {
        try tailnetLaunch(["BROKER_TAILNET": "real"])
        let host = app.textFields["host"]
        if !host.waitForExistence(timeout: 3) { openTailscaleSettings() }
        let signIn = app.buttons["tsSignIn"]
        reveal(signIn)
        signIn.tap()
        let link = app.staticTexts["tsLoginURL"].firstMatch
        let found = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH 'https://login.tailscale.com/a/'"), object: link)
        XCTAssertEqual(XCTWaiter().wait(for: [found], timeout: 60), .completed)
        attach(app, "real-login-link")
        app.swipeDown(velocity: .fast)
        let signOut = app.buttons["tsSignOut"]
        reveal(signOut)
        signOut.tap()
        let alert = app.alerts["Sign out of Tailscale?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Sign out"].tap()
        XCTAssertTrue(signOut.waitForNonExistence(timeout: 15))
        XCTAssertTrue(signIn.exists)
        app.terminate()
        try tailnetLaunch(["BROKER_TAILNET": "real"])
        if !host.waitForExistence(timeout: 3) { openTailscaleSettings() }
        reveal(signIn)
        XCTAssertFalse(app.staticTexts["tsLoginURL"].exists)
        XCTAssertFalse(app.buttons["tsSignOut"].exists)
    }

    func testTheSwitchUsesThisDevicesNetwork() async throws {
        try await start()
        app.terminate()
        _ = try await get("__net?reset=1")
        let before = try await counts()
        try tailnetLaunch(["BROKER_TAILNET": "signedOut"])
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        app.buttons["unlock"].tap()
        says(text("connection"), signedOutSentence)
        let stopped = try await counts()
        XCTAssertEqual(stopped, before)
        tab("Settings")
        let toggle = app.switches["builtIn"]
        reveal(toggle)
        flip(toggle)
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        app.buttons["unlock"].tap()
        connected()
        let after = try await counts()
        XCTAssertEqual(after[2], before[2] + 1)
        tab("Settings")
        reveal(app.staticTexts["tsOff"])
        XCTAssertFalse(app.staticTexts["tsState"].exists)
        XCTAssertEqual(app.switches["builtIn"].value as? String, "0")
    }
}
