import XCTest
@testable import IPTV

/// The French texts are in the app (the catalog was compiled, and its keys are the ones the code asks for).
final class LocalizationTests: XCTestCase {
    func testFrenchHasTheTexts() throws {
        let app = Bundle(for: PlayerViewController.self)
        let path = try XCTUnwrap(app.path(forResource: "fr", ofType: "lproj"), "no French in the app")
        let fr = try XCTUnwrap(Bundle(path: path))
        let expected = [
            "No signal": "Aucun signal",
            "Loading…": "Chargement…",
            "Log in": "Se connecter",
            "Season %lld": "Saison %lld",
            "Connecting to %@…": "Connexion à %@…",
            "%@ · S%lld E%lld": "%@ · S%lld É%lld",
            "Send a report": "Envoyer un rapport",
            "Sync with iCloud": "Synchroniser avec iCloud",
        ]
        for (key, value) in expected {
            XCTAssertEqual(fr.localizedString(forKey: key, value: "?", table: nil), value, key)
        }
    }
}
