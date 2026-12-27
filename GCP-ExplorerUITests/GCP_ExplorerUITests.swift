import XCTest

/// Percorre as telas principais e guarda as capturas usadas no README.
final class GCP_ExplorerUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor private func start(_ screen: String) -> XCUIApplication {
        let app = XCUIApplication(); app.launchArguments = ["-demo", "-ex.welcome", "YES", "-tela", screen]; app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 60)); return app
    }
    @MainActor private func shot(_ name: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a) }

    @MainActor func testCapturePublicationScreens() throws {
        let app = start("inicio"); XCTAssertTrue(app.staticTexts["Ferramentas rápidas"].waitForExistence(timeout: 60)); shot("01-inicio")
        for (n, t) in [("02-arquivos", "duplo"), ("03-pdf", "editor"), ("04-ferramentas", "ferramentas"), ("05-contas", "contas")] { app.terminate(); let a = start(t); _ = a.navigationBars.firstMatch.waitForExistence(timeout: 60); sleep(3); shot(n) }
    }
    @MainActor func testBoasVindas() throws {
        let app = XCUIApplication(); app.launchArguments = ["-ex.welcome", "NO"]; app.launch()
        let go = app.buttons["Continuar"]; XCTAssertTrue(go.waitForExistence(timeout: 60)); go.tap(); XCTAssertTrue(app.staticTexts["Câmera"].waitForExistence(timeout: 20)); shot("00-permissoes")
    }
    /// Com uma subtela aberta, trocar de área pela barra lateral precisa sair dela.
    @MainActor func testBarraLateralSaiDaSubtela() throws {
        XCUIDevice.shared.orientation = .landscapeLeft; defer { XCUIDevice.shared.orientation = .portrait }
        let app = start("ajustes"); let k = app.buttons["Chaves e modelos de IA"]; XCTAssertTrue(k.waitForExistence(timeout: 60)); k.tap()
        XCTAssertTrue(app.navigationBars["IA e modelos"].waitForExistence(timeout: 20))
        app.buttons["Início"].firstMatch.tap(); XCTAssertTrue(app.staticTexts["Ferramentas rápidas"].waitForExistence(timeout: 20)); XCTAssertFalse(app.navigationBars["IA e modelos"].exists)
    }
}
