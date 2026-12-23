import XCTest

/// End-to-end UI tests. Every launch uses `-MacAuthUITesting YES`, so MacAuth runs
/// against in-memory stores with simulated authentication and screen-capture
/// permission: no real Keychain items, TCC changes, or system prompts.
/// No screenshots are attached, so no codes ever land in test results.
final class MacAuthUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// The flag needs a value. macOS reads `-Name value` pairs, so a bare flag
    /// takes the next `-Name` as its value, the number after that is left over,
    /// macOS treats it as a file to open, and MacAuth launches with no window.
    /// State restoration stays off so a window left over from an earlier run (say,
    /// with the details panel open) can't change what the next test sees.
    private static let testingArguments = ["-MacAuthUITesting", "YES", "-ApplePersistenceIgnoreState", "YES"]

    @MainActor
    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = Self.testingArguments + extra
        app.launch()
        return app
    }

    @MainActor
    private func codeElements(_ app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'code.'"))
    }

    @MainActor
    func testEmptyStateManualAddCopyAndSearch() throws {
        let app = launch()
        XCTAssertTrue(app.buttons["empty.manual"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["empty.scan"].exists)
        XCTAssertTrue(app.buttons["empty.import"].exists)

        app.buttons["empty.manual"].click()
        let service = app.textFields["manual.service"]
        XCTAssertTrue(service.waitForExistence(timeout: 3))
        service.click()
        service.typeText("Synthetic Mail")
        app.textFields["manual.account"].click()
        app.textFields["manual.account"].typeText("ui@example.test")
        let secret = app.secureTextFields["manual.secret"]
        secret.click()
        secret.typeText("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")
        app.buttons["manual.add"].click()

        XCTAssertTrue(app.staticTexts["Synthetic Mail"].waitForExistence(timeout: 5))
        XCTAssertTrue(codeElements(app).firstMatch.waitForExistence(timeout: 5))

        // Copy via the explicit button.
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'copy.'")).firstMatch.click()
        XCTAssertTrue(app.descendants(matching: .any)["toast"].waitForExistence(timeout: 3))

        // Search filters by name.
        app.typeKey("f", modifierFlags: .command)
        app.typeText("nomatch")
        XCTAssertTrue(app.staticTexts["No Results for \u{201C}nomatch\u{201D}"].waitForExistence(timeout: 3)
                      || app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'nomatch' OR value CONTAINS 'nomatch'")).firstMatch.exists)
    }

    @MainActor
    func testDeleteAndUndo() throws {
        let app = launch(["-MacAuthSeedAccounts", "3"])
        XCTAssertTrue(codeElements(app).firstMatch.waitForExistence(timeout: 5))
        let before = codeElements(app).count
        // Select the row by its name (clicking the code itself copies it).
        // macOS 27 exposes row text as the value, earlier releases as the label.
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'user000' OR value CONTAINS[c] 'user000'")).firstMatch.click()
        app.menuBars.menuBarItems["Account"].click()
        app.menuBars.menuBarItems["Account"].menuItems["Delete"].click()
        XCTAssertTrue(app.buttons["toast.undo"].waitForExistence(timeout: 3))
        XCTAssertEqual(codeElements(app).count, before - 1)
        app.buttons["toast.undo"].click()
        let restored = NSPredicate(format: "count == %d", before)
        expectation(for: restored, evaluatedWith: codeElements(app))
        waitForExpectations(timeout: 3)
    }

    @MainActor
    func testPrivacyLockAndUnlock() throws {
        let app = launch(["-MacAuthPrivacyLock", "YES", "-MacAuthSeedAccounts", "2"])
        XCTAssertTrue(app.buttons["lock.unlock"].waitForExistence(timeout: 5))
        XCTAssertEqual(codeElements(app).count, 0, "No codes may exist while locked")
        app.buttons["lock.unlock"].click()
        XCTAssertTrue(codeElements(app).firstMatch.waitForExistence(timeout: 5))
        app.typeKey("l", modifierFlags: .command)
        XCTAssertTrue(app.buttons["lock.unlock"].waitForExistence(timeout: 3))
        XCTAssertEqual(codeElements(app).count, 0)
    }

    @MainActor
    func testFailedUnlockKeepsDataHidden() throws {
        let app = launch(["-MacAuthPrivacyLock", "YES", "-MacAuthAuthResult", "fail", "-MacAuthSeedAccounts", "1"])
        XCTAssertTrue(app.buttons["lock.unlock"].waitForExistence(timeout: 5))
        app.buttons["lock.unlock"].click()
        XCTAssertTrue(app.buttons["lock.unlock"].waitForExistence(timeout: 2))
        XCTAssertEqual(codeElements(app).count, 0)
    }

    @MainActor
    func testPermissionEducationBeforeAnyPrompt() throws {
        let app = launch(["-MacAuthCaptureState", "notDetermined"])
        XCTAssertTrue(app.buttons["toolbar.scan"].waitForExistence(timeout: 5))
        app.buttons["toolbar.scan"].click()
        XCTAssertTrue(app.staticTexts["Allow MacAuth to see the QR code you choose"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["permission.continue"].exists)
        XCTAssertTrue(app.buttons["Use an Image Instead"].exists)
        app.buttons["Not Now"].click()
        XCTAssertFalse(app.buttons["permission.continue"].waitForExistence(timeout: 1))
    }

    @MainActor
    func testPermissionDeniedRecovery() throws {
        let app = launch(["-MacAuthCaptureState", "denied"])
        XCTAssertTrue(app.buttons["toolbar.scan"].waitForExistence(timeout: 5))
        app.buttons["toolbar.scan"].click()
        XCTAssertTrue(app.buttons["recovery.openSettings"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["recovery.checkAgain"].exists)
        XCTAssertTrue(app.buttons["Quit MacAuth"].exists)
        // Alternatives stay available without the permission.
        XCTAssertTrue(app.buttons["Enter Setup Key…"].exists)
        app.buttons["Close"].click()
    }

    @MainActor
    func testSimulatedScanConfirmsBeforeSaving() throws {
        let app = launch(["-MacAuthCaptureState", "allowed"])
        XCTAssertTrue(app.buttons["toolbar.scan"].waitForExistence(timeout: 5))
        app.buttons["toolbar.scan"].click()
        XCTAssertTrue(app.buttons["confirm.add"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Add this account?"].exists)
        XCTAssertEqual(codeElements(app).count, 0, "Nothing is saved before confirmation")
        app.buttons["confirm.add"].click()
        XCTAssertTrue(app.staticTexts["Fixture Service"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["toast"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testFiveHundredAccountsScrollAndSearch() throws {
        let app = launch(["-MacAuthSeedAccounts", "500"])
        XCTAssertTrue(codeElements(app).firstMatch.waitForExistence(timeout: 10))
        let list = app.descendants(matching: .any)["codeList"]
        list.scroll(byDeltaX: 0, deltaY: -4_000)
        list.scroll(byDeltaX: 0, deltaY: 4_000)
        app.typeKey("f", modifierFlags: .command)
        app.typeText("Juniper")
        XCTAssertTrue(app.staticTexts["Juniper Jobs"].firstMatch.waitForExistence(timeout: 3))
    }

    /// The toolbar, its Add menu and the envelope letter are drawn by MacAuth, so they need their own coverage.
    @MainActor
    func testToolbarAddMenuAndLetter() throws {
        let app = launch(["-MacAuthSeedAccounts", "2"])
        XCTAssertTrue(app.buttons["toolbar.add"].waitForExistence(timeout: 5))
        app.buttons["toolbar.add"].click()
        XCTAssertTrue(app.buttons["menu.manual"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["menu.import"].exists)
        app.buttons["menu.manual"].click()
        XCTAssertTrue(app.textFields["manual.service"].waitForExistence(timeout: 3))
        app.buttons["Cancel"].click()
        XCTAssertFalse(app.textFields["manual.service"].waitForExistence(timeout: 1))

        app.buttons["toolbar.add"].click()
        XCTAssertTrue(app.buttons["menu.import"].waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertFalse(app.buttons["menu.import"].waitForExistence(timeout: 1))

        // Clicking an envelope opens it as a letter with the account's details.
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'user000' OR value CONTAINS[c] 'user000'")).firstMatch.click()
        XCTAssertTrue(app.buttons["Show Setup Key…"].waitForExistence(timeout: 3))
        app.buttons["letter.close"].click()
        XCTAssertFalse(app.buttons["Show Setup Key…"].waitForExistence(timeout: 1))

        XCTAssertTrue(app.buttons["toolbar.lock"].exists)
        app.buttons["toolbar.lock"].click()
        XCTAssertTrue(app.buttons["lock.unlock"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testSettingsWindowOpens() throws {
        let app = launch()
        XCTAssertTrue(app.buttons["empty.manual"].waitForExistence(timeout: 5))
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.windows.containing(NSPredicate(format: "title CONTAINS 'General' OR title CONTAINS 'Settings'")).firstMatch
            .waitForExistence(timeout: 3) || app.staticTexts["Show MacAuth in the menu bar"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testAppearancesLaunch() throws {
        for appearance in ["light", "dark"] {
            let app = launch(["-MacAuthAppearance", appearance, "-MacAuthSeedAccounts", "5"])
            XCTAssertTrue(codeElements(app).firstMatch.waitForExistence(timeout: 5), appearance)
            app.terminate()
        }
    }

    @MainActor
    func testLaunchPerformance() throws {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            let app = XCUIApplication()
            app.launchArguments = Self.testingArguments + ["-MacAuthSeedAccounts", "100"]
            app.launch()
        }
    }
}
