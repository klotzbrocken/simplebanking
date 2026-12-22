import Foundation

/// Welche Dateien sich als Rechnung ablegen lassen. Gelesen wird in `Rechnungserkennung.Vorlage`,
/// auf dem Mac, ohne Netz und ohne Protokoll der Inhalte.
enum TransferDocumentScanner {
    static let supportedExtensions: Set<String> = [
        "pdf", "png", "jpg", "jpeg", "heic", "tiff", "tif", "gif", "bmp"
    ]

    static func isSupported(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }
}
