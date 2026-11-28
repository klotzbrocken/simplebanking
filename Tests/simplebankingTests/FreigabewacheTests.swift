import XCTest
@testable import simplebanking

// MARK: - Eine Bankfreigabe zur Zeit
//
// Gemeldet am 29.08.2026: bunq verlangte bei **jedem** Abruf eine neue Freigabe. Im
// Protokoll standen 44 geöffnete Freigabe-Seiten. Die Kette war:
//
//   Abruf → Freigabe-Seite öffnet → Nutzer bestätigt gerade → Kontowechsel bricht ab
//   → nächster Abruf → neue Freigabe-Seite → …
//
// Zwei Sperren beenden das: keine zweite Seite, solange eine aussteht, und ein
// Kontowechsel bricht eine laufende Freigabe nicht mehr ab. Diese Tests halten die erste
// fest; die zweite hängt an derselben Auskunft.

final class FreigabewacheTests: XCTestCase {

    func test_ersterVorgangDarf() async {
        let wache = Freigabewache()
        let darf = await wache.beginnen("bunq")
        XCTAssertTrue(darf)
    }

    /// Der Kern: Solange eine Freigabe aussteht, darf keine zweite Seite aufgehen.
    func test_zweiterVorgangDarfNicht() async {
        let wache = Freigabewache()
        _ = await wache.beginnen("bunq")
        let zweiter = await wache.beginnen("bunq")
        XCTAssertFalse(zweiter, "eine zweite Freigabe-Seite macht die begonnene wertlos")
    }

    /// Ein anderes Konto ist ein anderer Vorgang — die Sperre gilt je Konto.
    func test_anderesKontoIstNichtGesperrt() async {
        let wache = Freigabewache()
        _ = await wache.beginnen("bunq")
        let anderes = await wache.beginnen("sparkasse")
        XCTAssertTrue(anderes)
    }

    func test_nachDemBeendenDarfWieder() async {
        let wache = Freigabewache()
        _ = await wache.beginnen("bunq")
        await wache.beenden("bunq")
        let erneut = await wache.beginnen("bunq")
        XCTAssertTrue(erneut)
    }

    /// **Ohne Verfall bliebe ein abgestürzter Vorgang für immer stehen** und das Konto
    /// wäre dauerhaft blockiert — schlimmer als das Problem, das die Sperre löst.
    func test_vergessenerVorgangVerfaellt() async {
        let wache = Freigabewache()
        let start = Date()
        _ = await wache.beginnen("bunq", jetzt: start)

        let kurzDanach = start.addingTimeInterval(Freigabewache.hoechstdauer - 1)
        let nochGesperrt = await wache.beginnen("bunq", jetzt: kurzDanach)
        XCTAssertFalse(nochGesperrt, "innerhalb der Frist bleibt es gesperrt")

        let spaeter = start.addingTimeInterval(Freigabewache.hoechstdauer + 1)
        let wiederFrei = await wache.beginnen("bunq", jetzt: spaeter)
        XCTAssertTrue(wiederFrei, "nach der Frist muss es weitergehen")
    }

    /// Die Auskunft, an der der Kontowechsel hängt.
    func test_laeuftIrgendwo() async {
        let wache = Freigabewache()
        var irgendwo = await wache.laeuftIrgendwo()
        XCTAssertFalse(irgendwo)

        _ = await wache.beginnen("bunq")
        irgendwo = await wache.laeuftIrgendwo()
        XCTAssertTrue(irgendwo, "solange das wahr ist, darf ein Kontowechsel nichts abbrechen")

        await wache.beenden("bunq")
        irgendwo = await wache.laeuftIrgendwo()
        XCTAssertFalse(irgendwo)
    }

    // MARK: - Der Ausgang aus dem Warten
    //
    // Gemeldet am 06.11.2026: Nach einem versehentlich geschlossenen Freigabe-Fenster kam
    // der Nutzer bis zum Programmneustart nicht mehr an sein Konto. Die Marke ist der
    // Ausgang; diese Tests halten ihre drei Eigenschaften fest.

    func test_ohneAbbruchKeineMarke() async {
        let wache = Freigabewache()
        let abgebrochen = await wache.nimmAbbruch("bunq")
        XCTAssertFalse(abgebrochen)
    }

    /// Der entkoppelte Weg („bitte in der Banking-App bestätigen") meldet sich bei der
    /// Wache nie an — er braucht den Ausgang trotzdem.
    func test_abbruchWirktAuchOhneLaufendenVorgang() async {
        let wache = Freigabewache()
        await wache.abbrechen("ing")
        let abgebrochen = await wache.nimmAbbruch("ing")
        XCTAssertTrue(abgebrochen, "ohne das bleibt der entkoppelte Weg ohne Ausgang")
    }

    /// Verbrauchend, damit die Reihenfolge nicht zählt: Stünde die Marke noch, wenn der
    /// neue Anlauf beginnt, würde der sich selbst abräumen.
    func test_abbruchWirktGenauEinmal() async {
        let wache = Freigabewache()
        await wache.abbrechen("bunq")
        let erster = await wache.nimmAbbruch("bunq")
        let zweiter = await wache.nimmAbbruch("bunq")
        XCTAssertTrue(erster)
        XCTAssertFalse(zweiter, "sonst bricht der nächste Anlauf sofort wieder ab")
    }

    func test_abbruchGiltJeKonto() async {
        let wache = Freigabewache()
        await wache.abbrechen("bunq")
        let anderes = await wache.nimmAbbruch("sparkasse")
        XCTAssertFalse(anderes)
    }

    /// Eine beendete Freigabe darf keinen Abbruch zurücklassen.
    func test_beendenRaeumtDieMarkeMitWeg() async {
        let wache = Freigabewache()
        _ = await wache.beginnen("bunq")
        await wache.abbrechen("bunq")
        await wache.beenden("bunq")
        let abgebrochen = await wache.nimmAbbruch("bunq")
        XCTAssertFalse(abgebrochen)
    }

    /// Ein Abbruch, den nie eine Schleife abgeholt hat, war an keine gerichtet.
    func test_abbruchVerfaelltWieEinVorgang() async {
        let wache = Freigabewache()
        let start = Date()
        await wache.abbrechen("bunq", jetzt: start)

        let spaeter = start.addingTimeInterval(Freigabewache.hoechstdauer + 1)
        let abgebrochen = await wache.nimmAbbruch("bunq", jetzt: spaeter)
        XCTAssertFalse(abgebrochen)
    }

    // MARK: - Zwei Browserschritte hintereinander

    /// Gemeldet am 19.11.2026 (Banco Sabadell), gefunden von YAXI am 23.11.2026: Nach dem
    /// Login verlangt die Bank einen zweiten Browserschritt. `pollRedirect` ruft dafür
    /// `handleSCA` erneut auf, während der äußere Aufruf die Wache noch hält. Ohne
    /// Freigabe dazwischen scheitert der innere an der eigenen Sperre, und die zweite
    /// Seite geht nie auf.
    ///
    /// Der Ablauf, wie `handleSCA` und `pollRedirect` ihn jetzt mit der Wache spielen.
    func test_zweiterBrowserschrittDarfDieSeiteOeffnen() async {
        let wache = Freigabewache()
        let ersterSchritt = await wache.beginnen("sabadell")
        XCTAssertTrue(ersterSchritt)

        // pollRedirect bekommt den zweiten Schritt und gibt die Wache frei.
        await wache.beenden("sabadell")
        let zweiterSchritt = await wache.beginnen("sabadell")
        XCTAssertTrue(zweiterSchritt, "die zweite Seite muss aufgehen")

        // Innerer Aufruf fertig, dann der äußere: doppeltes Beenden schadet nicht.
        await wache.beenden("sabadell")
        await wache.beenden("sabadell")
        let laeuftNoch = await wache.laeuft("sabadell")
        XCTAssertFalse(laeuftNoch)
    }

    /// Dass `pollRedirect` die Wache vor **jeder** Übergabe an `handleSCA` freigibt,
    /// lässt sich ohne Bankverbindung nur am Quelltext prüfen.
    ///
    /// Jede, nicht nur die mit einem zweiten Redirect: Im Protokoll vom 24.11.2026 kam
    /// die zweite Sabadell-Seite auf dem Umweg über eine Bestätigung mit neuem Kontext
    /// (`.dialog` → `handleSCA` → `pollConfirmation` → Redirect). Der erste Fix deckte nur
    /// den direkten Weg ab, und die Testversion scheiterte genauso wie vorher.
    func test_pollRedirectGibtVorJederUebergabeFrei() throws {
        let quelle = Quelltext.ohneKommentare(try Quelltext.datei("YaxiService.swift"))
        let poll = Quelltext.abschnitt(quelle, von: "private static func pollRedirect(", bis: "} catch")
        XCTAssertTrue(poll.contains("try await confirm(ctx)"), "pollRedirect nicht gefunden")
        let zeilen = poll.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let uebergaben = zeilen.indices.filter { zeilen[$0].hasPrefix("return await handleSCA(") }
        XCTAssertEqual(uebergaben.count, 3, "result, dialog, redirect")
        for i in uebergaben {
            XCTAssertEqual(zeilen[i - 1], "await naechsterSchritt(slotId: slotId)",
                           "vor der Übergabe fehlt die Freigabe: \(zeilen[i - 1])")
        }
    }

    /// Dasselbe in `pollConfirmation`: Kommt nach der Bestätigung ein neuer Schritt
    /// (bei Sabadell die Zustimmungsseite), müssen beide Sperren vorher weg. Nur die
    /// Übergabe eines fertigen Ergebnisses braucht es nicht.
    func test_pollConfirmationGibtVorNeuemSchrittFrei() throws {
        let quelle = Quelltext.ohneKommentare(try Quelltext.datei("YaxiService.swift"))
        let poll = Quelltext.abschnitt(quelle, von: "private static func pollConfirmation(", bis: "} catch")
        let zeilen = poll.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let uebergaben = zeilen.indices.filter { zeilen[$0].hasPrefix("return await handleSCA(") }
        XCTAssertEqual(uebergaben.count, 3, "result, anderer Dialog, default")
        let ohneErgebnis = uebergaben.filter { !zeilen[$0 - 1].hasPrefix("case .result") }
        XCTAssertEqual(ohneErgebnis.count, 2)
        for i in ohneErgebnis {
            XCTAssertEqual(zeilen[i - 1], "await naechsterSchritt(slotId: slotId)",
                           "vor dem neuen Schritt fehlt die Freigabe: \(zeilen[i - 1])")
        }
    }

    /// Die zweite Sperre selbst: Dieselbe Seite öffnet sich nicht zweimal, nach
    /// `naechsterSchritt` aber die nächste desselben Tickets.
    func test_naechsterSchrittOeffnetDieNaechsteSeite() async {
        let vorgang = "sabadell-test|4711"
        await RedirectCoordinator.shared.vergessen(slotId: "sabadell-test")
        let erste = await RedirectCoordinator.shared.darfOeffnen(vorgang: vorgang)
        let nochmal = await RedirectCoordinator.shared.darfOeffnen(vorgang: vorgang)
        XCTAssertTrue(erste)
        XCTAssertFalse(nochmal, "Wiederholung derselben Seite bleibt gesperrt")
        await YaxiService.naechsterSchritt(slotId: "sabadell-test")
        let zweiteSeite = await RedirectCoordinator.shared.darfOeffnen(vorgang: vorgang)
        XCTAssertTrue(zweiteSeite, "die Zustimmungsseite muss aufgehen")
        await RedirectCoordinator.shared.vergessen(slotId: "sabadell-test")
    }
}
