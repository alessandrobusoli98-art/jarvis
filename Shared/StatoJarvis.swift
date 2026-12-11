import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Stato condiviso fra l'app Jarvis e il suo widget (contenitore dell'App Group).
struct StatoJarvis: Codable, Equatable {
    var attivo: Bool
    var aggiornato: Date

    static let gruppo = "57T4QPB58Z.com.raiseyouraudience.jarvis"
    static let kindWidget = "JarvisWidget"
    static let spento = StatoJarvis(attivo: false, aggiornato: .distantPast)

    private static var url: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: gruppo)?
            .appendingPathComponent("stato.json")
    }

    static func carica() -> StatoJarvis? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(StatoJarvis.self, from: data)
    }

    func salva() {
        guard let url = Self.url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(self) { try? data.write(to: url, options: .atomic) }
    }

    /// Salva lo stato e chiede al widget di ridisegnarsi.
    static func pubblica(attivo: Bool) {
        StatoJarvis(attivo: attivo, aggiornato: Date()).salva()
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: kindWidget)
        #endif
    }
}
