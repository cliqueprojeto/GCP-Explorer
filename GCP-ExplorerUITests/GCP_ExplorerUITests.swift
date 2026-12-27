//
//  GCP_ExplorerUITests.swift
//  GCP-ExplorerUITests
//
//  Created by albertini on 27/12/26.
//

import XCTest

final class GCP_ExplorerUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    func testExample() throws {
        // UI tests must launch the application that they test.
        let app = XCUIApplication()
        app.launch()

        // Use XCTAssert and related functions to verify your tests produce the correct results.
        // XCUIAutomation Documentation
        // https://developer.apple.com/documentation/xcuiautomation
    }

    @MainActor
    func testCapturePublicationScreens() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(pt-BR)", "-AppleLocale", "pt_BR"]
        app.launch()

        let settings = app.staticTexts["Configurações"].firstMatch
        let englishSettings = app.staticTexts["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 25) || englishSettings.waitForExistence(timeout: 5))
        captureScreen("01-arquivos")

        if settings.exists {
            settings.tap()
        } else {
            englishSettings.tap()
        }
        let language = app.staticTexts["Idioma"].firstMatch
        let englishLanguage = app.staticTexts["Language"].firstMatch
        XCTAssertTrue(language.waitForExistence(timeout: 10) || englishLanguage.waitForExistence(timeout: 5))
        captureScreen("02-configuracoes")
    }

    @MainActor
    private func captureScreen(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
