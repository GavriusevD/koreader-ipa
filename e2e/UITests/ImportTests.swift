import XCTest

final class ImportTests: XCTestCase {
    let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
    let koreader = XCUIApplication(bundleIdentifier: "rocks.koreader.ios")

    override func setUp() { continueAfterFailure = false }

    func shot(_ name: String) {
        let dir = "/tmp/ko-e2e"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }

    func item(_ app: XCUIApplication, _ prefix: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier BEGINSWITH %@", prefix, prefix)).firstMatch
    }

    /// Files > Browse > On My iPhone
    func openLocalStorage() {
        files.terminate()
        files.launch()
        let browse = files.tabBars.buttons["Browse"].firstMatch
        if browse.waitForExistence(timeout: 20) {
            for _ in 0..<3 where !files.staticTexts["On My iPhone"].exists { browse.tap(); sleep(1) }
        }
        let local = item(files, "On My iPhone")
        if local.waitForExistence(timeout: 10), local.isHittable { local.tap() }
        sleep(3)
    }

    func testFolderVisible() {
        openLocalStorage()
        shot("1-files")
        let folder = item(files, "KOReader")
        let found = folder.waitForExistence(timeout: 15)
        if !found { print(files.debugDescription) }
        XCTAssertTrue(found, "no KOReader folder in Files")
        folder.tap()
        sleep(3)
        shot("1-files-folder")
    }

    func testImportButton() {
        koreader.launch()
        sleep(11)
        shot("2-plus-menu")
        let book = item(koreader, "sample-book")
        var found = book.waitForExistence(timeout: 30)
        shot("2-picker")
        if !found {
            // The picker opened somewhere else: go to On My iPhone.
            let browse = koreader.buttons["Browse"].firstMatch
            if browse.exists { browse.tap(); sleep(1); if browse.exists { browse.tap() } }
            let local = item(koreader, "On My iPhone")
            if local.waitForExistence(timeout: 5) { local.tap() }
            found = book.waitForExistence(timeout: 10)
            shot("2-picker-browsed")
        }
        if !found { print(koreader.debugDescription) }
        XCTAssertTrue(found, "sample-book is not in the picker")
        book.tap()
        sleep(1)
        let open = koreader.buttons["Open"].firstMatch
        if open.exists { open.tap() }
        sleep(7)
        shot("2-imported")
    }

    func testOpenIn() {
        openLocalStorage()
        let book = item(files, "shared-book")
        XCTAssertTrue(book.waitForExistence(timeout: 15), "shared-book is not in Files")
        book.press(forDuration: 1.5)
        sleep(2)
        shot("3-context")
        let share = files.buttons["Share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 5), "no Share item")
        share.tap()
        sleep(4)
        shot("3-share")
        // The folder behind the sheet is called KOReader too: take the app icon.
        let sheet = files.otherElements["ActivityListView"].firstMatch
        let scope: XCUIElement = sheet.waitForExistence(timeout: 8) ? sheet : files
        let icon = scope.descendants(matching: .cell).matching(NSPredicate(format: "label == %@", "KOReader")).firstMatch
        if icon.waitForExistence(timeout: 5), icon.isHittable { icon.tap() } else {
            files.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: 0.49)).tap()
        }
        XCTAssertTrue(koreader.wait(for: .runningForeground, timeout: 25), "KOReader did not open")
        sleep(12)
        shot("3-opened")
    }

    func tap(_ x: Double, _ y: Double) {
        koreader.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
        sleep(2)
    }

    func testViewMode() {
        koreader.launch()
        sleep(12)
        shot("4-default")
        tap(0.5, 0.86)
        shot("4-menu")
        tap(0.5, 0.945)
        shot("4-tab")
    }

    func testErrorScreen() {
        koreader.launch()
        let text = koreader.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 15), "no error text on screen")
        shot("5-error")
        let value = text.value as? String ?? ""
        print("label: \(value)")
        XCTAssertTrue(value.contains("reader.lua:2: test error"), "no line number in the message")
    }
}
