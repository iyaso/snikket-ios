//
// SnikketUITests.swift
//
// End-to-end UI tests designed to run on BOTH iPhone and iPad Simulators to
// automatically catch navigation regressions (such as iPad NavigationSplitView
// missing destinations), modal-sheet routing bugs, and main-thread UI freezes.
//

import XCTest

final class SnikketUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchApp(previewScreen: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--preview-screen", previewScreen]
        app.launch()
        return app
    }

    /// Works on both iPhone bottom UITabBar and iPadOS 18+/26+ top floating TabView bar.
    private func tapTab(_ title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let bottomTab = app.tabBars.buttons[title]
        if bottomTab.waitForExistence(timeout: 2) {
            bottomTab.tap()
            return
        }
        let floatingTab = app.buttons[title].firstMatch
        XCTAssertTrue(floatingTab.waitForExistence(timeout: 6), "\(title) tab should exist", file: file, line: line)
        floatingTab.tap()
    }

    // MARK: - 1. Onboarding Flow

    func testOnboardingWelcomeServerPickerAndSignIn() {
        let app = launchApp(previewScreen: "welcome")

        let getStarted = app.buttons["welcome.getStarted"]
        XCTAssertTrue(getStarted.waitForExistence(timeout: 8), "Welcome screen Get Started button should appear")
        getStarted.tap()

        let serverInput = app.descendants(matching: .any)["serverPicker.input"].firstMatch
        XCTAssertTrue(serverInput.waitForExistence(timeout: 6), "Server picker input field should appear")
        serverInput.tap()
        serverInput.typeText("chat.example.invalid")

        // Verify Paste and Scan QR buttons exist alongside input
        XCTAssertTrue(app.buttons["Paste"].exists)
        XCTAssertTrue(app.buttons["Scan QR"].exists)

        // Navigate back to Welcome and open Sign In
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let signIn = app.buttons["welcome.signIn"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 6), "Should return to Welcome screen")
        signIn.tap()

        XCTAssertTrue(app.staticTexts["Sign In"].waitForExistence(timeout: 6), "Sign In screen should appear")
        // Verify no custom password generator toggle exists
        XCTAssertFalse(app.switches["Generate Password"].exists)
    }

    // MARK: - 2. Chats List, Filters, Conversation & Chat Details (iPhone + iPad SplitView)

    func testChatsFiltersOpenConversationAndChatDetails() {
        let app = launchApp(previewScreen: "chats")

        // Verify filter chips are interactive without freezing
        for chip in ["Unread", "Groups", "Archived", "All"] {
            let button = app.buttons[chip]
            XCTAssertTrue(button.waitForExistence(timeout: 6), "Filter chip '\(chip)' should exist")
            button.tap()
        }

        // Open a conversation from Chats list (sidebar on iPad, stack on iPhone)
        let samRow = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "Sam Rivera")).firstMatch
        XCTAssertTrue(samRow.waitForExistence(timeout: 6), "Sam Rivera chat row should exist")
        samRow.tap()

        // Confirm ConversationView actually loaded (proves no NavigationSplitView missing-destination warning icon)
        let composer = app.descendants(matching: .any)["conversation.composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 6), "Conversation composer should appear after opening chat")

        // Open Chat Details from toolbar info button
        let detailsButton = app.buttons["Chat Details"]
        XCTAssertTrue(detailsButton.waitForExistence(timeout: 5), "Chat Details toolbar button should exist")
        detailsButton.tap()
        XCTAssertTrue(app.staticTexts["Sam Rivera"].waitForExistence(timeout: 5), "Chat Details screen should show peer name")
    }

    // MARK: - 3. Contacts Tab & Modal New Chat Sheet -> Conversation (iPad Sheet SizeClass Regression Test)

    func testContactsAndNewChatSheetRouteToConversationCleanly() {
        let app = launchApp(previewScreen: "chats")

        // 1. Tap Contacts tab and open Maya Chen
        tapTab("Contacts", in: app)

        let mayaContact = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "Maya Chen")).firstMatch
        XCTAssertTrue(mayaContact.waitForExistence(timeout: 6), "Maya Chen contact should appear")
        mayaContact.tap()

        let composerAfterContact = app.descendants(matching: .any)["conversation.composer"].firstMatch
        XCTAssertTrue(composerAfterContact.waitForExistence(timeout: 6), "Tapping a contact must open Conversation cleanly on both iPhone and iPad")

        // 2. Open New Chat modal sheet (compact horizontalSizeClass on iPad!) and tap Sam Rivera
        let newChatButton = app.buttons["New Chat"]
        if !newChatButton.exists {
            // On compact iPhone, navigate back to Chats list first
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        XCTAssertTrue(newChatButton.waitForExistence(timeout: 6), "New Chat button should exist")
        newChatButton.tap()

        XCTAssertTrue(app.navigationBars["New Chat"].waitForExistence(timeout: 6), "New Chat sheet should present")
        let samInSheet = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "Sam Rivera")).firstMatch
        XCTAssertTrue(samInSheet.waitForExistence(timeout: 6), "Sam Rivera should appear in New Chat sheet")
        samInSheet.tap()

        let composerAfterSheet = app.descendants(matching: .any)["conversation.composer"].firstMatch
        XCTAssertTrue(composerAfterSheet.waitForExistence(timeout: 6), "Selecting a contact from New Chat sheet must open Conversation cleanly without warning icon")
    }

    // MARK: - 4. Invite QR, Global Search, Settings & Collapsed Advanced

    func testInviteQRSearchAndSettingsScreens() {
        let app = launchApp(previewScreen: "chats")

        // Invite a Friend QR sheet
        let inviteBtn = app.buttons["Invite a Friend"]
        XCTAssertTrue(inviteBtn.waitForExistence(timeout: 6), "Invite a Friend toolbar button should exist")
        inviteBtn.tap()
        XCTAssertTrue(app.staticTexts["Invite a Friend"].waitForExistence(timeout: 6), "Invite QR sheet should present")
        app.buttons["Done"].tap()

        // Global Search (pushes onto NavigationStack — verifies destination exists even with no splitSelectedChat!)
        let searchBtn = app.buttons["Search All Messages"]
        XCTAssertTrue(searchBtn.waitForExistence(timeout: 6), "Global Search button should exist")
        searchBtn.tap()
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 6), "Global Search screen should push cleanly on iPhone & iPad")

        // Settings tab & collapsed Advanced section
        tapTab("Settings", in: app)

        XCTAssertTrue(app.staticTexts["Permissions"].waitForExistence(timeout: 6), "Settings should show Permissions row")
        let advancedRow = app.staticTexts["Advanced"]
        XCTAssertTrue(advancedRow.waitForExistence(timeout: 6), "Settings should show collapsed Advanced section")
        advancedRow.tap()
    }

    // MARK: - 5. Voice Call Overlay & First-Open Permissions Sheet

    func testCallOverlayControlsRespondWithoutFreezing() {
        let app = launchApp(previewScreen: "call")

        XCTAssertTrue(app.staticTexts["Encrypted Call"].waitForExistence(timeout: 6), "Call overlay header should appear")
        XCTAssertTrue(app.staticTexts["Sam Rivera"].exists, "Peer name should appear on call overlay")

        let muteBtn = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "Mute")).firstMatch
        XCTAssertTrue(muteBtn.waitForExistence(timeout: 5), "Mute button should exist")
        muteBtn.tap()

        let keypadBtn = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "Keypad")).firstMatch
        XCTAssertTrue(keypadBtn.waitForExistence(timeout: 5), "Keypad button should exist")
        keypadBtn.tap()
    }

    func testPermissionsSheetIsDismissible() {
        let app = launchApp(previewScreen: "permissions")

        XCTAssertTrue(app.staticTexts["Stay in the Loop"].waitForExistence(timeout: 6), "Permissions sheet should present")
        let notNow = app.buttons["Not Now"]
        XCTAssertTrue(notNow.waitForExistence(timeout: 5), "App Store Guideline 5.1.1 Not Now skip button must exist")
        notNow.tap()
    }

    // MARK: - 6. Scan QR Code from Sidebar / New Chat Sheet & Contacts Tab

    func testScanQRFromNewChatSheetAndContactsDoesNotFreeze() {
        let app = launchApp(previewScreen: "chats")

        // 1. Open New Chat from the Chats sidebar and tap "Scan QR Code"
        let newChatButton = app.buttons["New Chat"]
        XCTAssertTrue(newChatButton.waitForExistence(timeout: 6), "New Chat button should exist")
        newChatButton.tap()

        XCTAssertTrue(app.navigationBars["New Chat"].waitForExistence(timeout: 6), "New Chat sheet should present")
        let scanQRButton = app.buttons["Scan QR Code"]
        XCTAssertTrue(scanQRButton.waitForExistence(timeout: 6), "Scan QR Code button should exist in New Chat sheet")
        scanQRButton.tap()

        // QR Scanner sheet should present cleanly after New Chat dismisses
        XCTAssertTrue(app.navigationBars["Scan QR Code"].waitForExistence(timeout: 6), "QR Scanner sheet should present after tapping Scan QR Code in New Chat")

        // Dismiss QR Scanner and confirm main UI is still responsive (not frozen)
        let cancelButton = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancelButton.waitForExistence(timeout: 5), "Cancel button should exist on QR Scanner")
        cancelButton.tap()

        // Verify sidebar remains responsive after dismissal
        let unreadChip = app.buttons["Unread"]
        XCTAssertTrue(unreadChip.waitForExistence(timeout: 6), "Sidebar should be interactive after dismissing QR Scanner")
        unreadChip.tap()
        app.buttons["All"].tap()

        // 2. Also verify Scan QR Code from Contacts toolbar
        tapTab("Contacts", in: app)
        let contactsScanBtn = app.buttons["Scan QR Code"]
        XCTAssertTrue(contactsScanBtn.waitForExistence(timeout: 6), "Scan QR Code toolbar button should exist in Contacts")
        contactsScanBtn.tap()
        XCTAssertTrue(app.navigationBars["Scan QR Code"].waitForExistence(timeout: 6), "QR Scanner should present from Contacts tab")
        app.buttons["Cancel"].firstMatch.tap()
    }
}
