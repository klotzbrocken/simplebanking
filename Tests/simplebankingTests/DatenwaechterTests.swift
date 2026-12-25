import XCTest

/// Ins Repository kommen nur erfundene Beispieldaten.
///
/// Die Regeln stehen in `scripts/datenwaechter.py` und laufen als Git-Hook vor jedem Commit
/// und jedem Push. Dieser Test hält fest, dass sie greifen, dass der Stand frei ist und dass
/// die Hooks auf dem Entwicklungsrechner wirklich eingerichtet sind.
final class DatenwaechterTests: XCTestCase {

    private let skript = Quelltext.paketwurzel.appendingPathComponent("scripts/datenwaechter.py").path

    @discardableResult
    private func lauf(_ programm: String, _ argumente: [String], in ordner: URL = Quelltext.paketwurzel) throws -> (code: Int32, text: String) {
        let p = Process(), rohr = Pipe()
        p.executableURL = URL(fileURLWithPath: programm)
        p.arguments = argumente
        p.currentDirectoryURL = ordner
        p.standardOutput = rohr
        p.standardError = rohr
        try p.run()
        let daten = rohr.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: daten, as: UTF8.self))
    }

    func test_jedeRegelSchlaegtAn() throws {
        let e = try lauf("/usr/bin/python3", ["-I", skript, "--selbsttest"])
        XCTAssertEqual(e.code, 0, e.text)
    }

    func test_derStandEnthaeltNurErfundeneWerte() throws {
        try XCTSkipIf(lauf("/usr/bin/git", ["rev-parse", "--git-dir"]).code != 0, "kein Git-Klon")
        let e = try lauf("/usr/bin/python3", ["-I", skript, "--alles"])
        XCTAssertEqual(e.code, 0, e.text)
    }

    /// Nur auf einem Mac mit eigener App-Datenbank: Dort liegen die echten Daten, die nicht mitdürfen.
    /// Liegt das iPhone-Repository daneben, gilt für es dasselbe.
    func test_hooksSindEingerichtetUndAktuell() throws {
        let fm = FileManager.default
        let datenbank = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/simplebanking/transactions.db")
        try XCTSkipUnless(fm.fileExists(atPath: datenbank.path), "keine App-Datenbank auf diesem Rechner")
        try XCTSkipIf(lauf("/usr/bin/git", ["rev-parse", "--git-dir"]).code != 0, "kein Git-Klon")

        let gemeinsam = try lauf("/usr/bin/git", ["rev-parse", "--path-format=absolute", "--git-common-dir"]).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hauptordner = URL(fileURLWithPath: gemeinsam).deletingLastPathComponent()
        let iphone = hauptordner.deletingLastPathComponent().appendingPathComponent("simplebanking-iphone")
        let klone = [URL(fileURLWithPath: gemeinsam)] + [iphone.appendingPathComponent(".git")].filter { fm.fileExists(atPath: $0.path) }

        for klon in klone {
            let hilfe = "Bitte in \(klon.deletingLastPathComponent().path) ausführen: python3 scripts/datenwaechter.py --einrichten"
            for (kopie, original) in [("waechter.py", "datenwaechter.py"), ("erlaubt.txt", "datenwaechter-erlaubt.txt")] {
                let soll = try Data(contentsOf: Quelltext.paketwurzel.appendingPathComponent("scripts/\(original)"))
                let ist = fm.contents(atPath: klon.appendingPathComponent("datenwaechter/\(kopie)").path)
                XCTAssertEqual(ist, soll, "\(kopie) fehlt oder ist veraltet. \(hilfe)")
            }
            for haken in ["pre-commit", "commit-msg", "pre-push"] {
                let pfad = klon.appendingPathComponent("hooks/\(haken)").path
                XCTAssertTrue(fm.isExecutableFile(atPath: pfad), "\(haken) fehlt. \(hilfe)")
                XCTAssertTrue(String(decoding: fm.contents(atPath: pfad) ?? Data(), as: UTF8.self).contains("datenwaechter/waechter.py"),
                              "\(haken) ruft den Datenwächter nicht auf. \(hilfe)")
            }
            let umgeleitet = try lauf("/usr/bin/git", ["config", "core.hooksPath"], in: klon.deletingLastPathComponent())
            XCTAssertNotEqual(umgeleitet.code, 0, "core.hooksPath ist gesetzt, die Hooks laufen dann nicht.")
        }
    }
}
