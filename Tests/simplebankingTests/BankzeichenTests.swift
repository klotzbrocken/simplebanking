import SwiftUI
import XCTest
@testable import simplebanking

/// Im Dunkelmodus sind die Bankzeichen einfarbig. Das geht nur gut, solange jedes als Umriss erkennbar bleibt.
@MainActor
final class BankzeichenTests: XCTestCase {

    private func istBunt(_ marke: BankMark, _ schema: ColorScheme) throws -> Bool {
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: marke.environment(\.colorScheme, schema)).cgImage))
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.alphaComponent > 0.5, c.saturationComponent > 0.3 { return true }
            }
        }
        return false
    }

    /// Entscheidung vom 26.12.2026: im Hellen farbig wie immer, einfarbig nur im Dunkelmodus.
    func test_hellFarbigDunkelEinfarbig() throws {
        let ing = try XCTUnwrap(BankLogoAssets.find(byLogoID: "ing"))
        for (bild, id) in [(try XCTUnwrap(NSImage(contentsOf: ing.logoURL)), ing.id), (try XCTUnwrap(ReweLogoAsset.image), nil)] {
            for ohneTheme in [false, true] {
                let marke = BankMark(image: bild, brandId: id, size: 32, ohneTheme: ohneTheme)
                XCTAssertTrue(try istBunt(marke, .light), "\(id ?? "REWE") hell")
                XCTAssertFalse(try istBunt(marke, .dark), "\(id ?? "REWE") dunkel")
            }
        }
    }

    /// Anteil der Tinte im beschnittenen Bild: 1 ist ein voller Klotz.
    private func fuellung(_ bild: NSImage) -> Double {
        let n = 64
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return 0 }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        bild.draw(in: NSRect(x: 0, y: 0, width: n, height: n))
        NSGraphicsContext.restoreGraphicsState()
        guard let d = rep.bitmapData else { return 0 }
        var summe = 0
        for y in 0..<n { for x in 0..<n { summe += Int(d[y * rep.bytesPerRow + x * rep.samplesPerPixel + 3]) } }
        return Double(summe) / 255 / Double(n * n)
    }

    /// Kommt mit einem neuen Katalog eine Kachel ohne einfarbige Fassung dazu, fällt sie hier auf und nicht erst beim Nutzer.
    func test_keineBankWirdZumKlotz() throws {
        for id in BankLogoCatalog.availableLogoIds.sorted() {
            let svg = try XCTUnwrap(BankLogoCatalog.mask(forLogoId: id) ?? BankLogoCatalog.svg(forLogoId: id))
            let bild = try XCTUnwrap(NSImage(data: Data(svg.utf8)), id)
            let f = fuellung(bild.trimmedToInk(fittingHeight: 64, maxWidth: 64))
            XCTAssertTrue((0.02...0.95).contains(f), "\(id): \(f)")
        }
    }

    /// Wo YAXI ein eigenes Zeichen liefert, gilt es, auch wenn die Marke hier anders heißt als im Katalog.
    func test_eigenesZeichenVonYaxi() {
        for id in ["ing", "bunq", "comdirect", "norisbank", "bundesbank"] { XCTAssertNotNil(BankMark.maske(brandId: id), id) }
        for id in ["c24", "sparkasse", "volksbank", "gibtesnicht"] { XCTAssertNil(BankMark.maske(brandId: id), id) }
    }

    /// PayPal, REWE, dm und Amazon stehen in derselben Reihe und nehmen das Zeichen der Menüleiste.
    func test_haendlerkonten() throws {
        for farbig in [PayPalLogoAsset.image, ReweLogoAsset.image, DMLogoAsset.image, AmazonLogoAsset.image] {
            let zeichen = try XCTUnwrap(MenuBarLogoAssets.zu(try XCTUnwrap(farbig)))
            XCTAssertEqual(max(zeichen.size.width, zeichen.size.height), 64, accuracy: 1, "füllt seinen Platz")
        }
        XCTAssertNil(MenuBarLogoAssets.zu(NSImage(size: NSSize(width: 20, height: 20))))
    }
}
