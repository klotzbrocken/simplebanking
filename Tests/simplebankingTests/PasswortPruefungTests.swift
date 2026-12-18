import XCTest
@testable import simplebanking

/// Ein Konto ohne Zugangsdatei meldete „Falsches Passwort" und zählte das als Fehlversuch.
/// Mit eingeschalteter Löschung tippte man sich so trotz richtigem Passwort bis zum Ende.
final class PasswortPruefungTests: XCTestCase {
    private var basis: URL!
    private var vorher = ""

    override func setUpWithError() throws {
        basis = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("pruefung-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: basis, withIntermediateDirectories: true)
        CredentialsStore.baseDirectoryOverride = basis
        vorher = CredentialsStore.activeSlotId
    }

    override func tearDown() {
        CredentialsStore.activeSlotId = vorher
        CredentialsStore.baseDirectoryOverride = nil
        try? FileManager.default.removeItem(at: basis)
    }

    func test_kontoOhneDatei_prueftAnEinemAnderen() throws {
        CredentialsStore.activeSlotId = "mit-datei"
        try CredentialsStore.save(StoredCredentials(iban: "DE02120300000000202051", userId: "u", password: "p"),
                                  masterPassword: "richtig")
        CredentialsStore.activeSlotId = "ohne-datei"

        XCTAssertNoThrow(try CredentialsStore.pruefe(masterPassword: "richtig"))
        XCTAssertThrowsError(try CredentialsStore.pruefe(masterPassword: "falsch")) {
            XCTAssertNotEqual(($0 as? CocoaError)?.code, .fileReadNoSuchFile, "falsches Passwort bleibt ein Fehlversuch")
        }
    }

    func test_ohneJedeDatei_keinFalschesPasswort() {
        CredentialsStore.activeSlotId = "ohne-datei"
        XCTAssertThrowsError(try CredentialsStore.pruefe(masterPassword: "egal")) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadNoSuchFile)
        }
    }
}
