import SwiftUI
import WidgetKit

struct VoceJarvis: TimelineEntry {
    let date: Date
    let stato: StatoJarvis
}

struct FornitoreJarvis: TimelineProvider {
    func placeholder(in context: Context) -> VoceJarvis { VoceJarvis(date: .now, stato: .spento) }

    func getSnapshot(in context: Context, completion: @escaping (VoceJarvis) -> Void) {
        completion(VoceJarvis(date: .now, stato: StatoJarvis.carica() ?? .spento))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<VoceJarvis>) -> Void) {
        let v = VoceJarvis(date: .now, stato: StatoJarvis.carica() ?? .spento)
        completion(Timeline(entries: [v], policy: .after(.now.addingTimeInterval(30 * 60))))
    }
}

private let azzurro = Color(red: 0.35, green: 0.85, blue: 1.0)

private let fondo = LinearGradient(
    colors: [Color(red: 0.04, green: 0.10, blue: 0.17), Color(red: 0.01, green: 0.03, blue: 0.07)],
    startPoint: .topLeading, endPoint: .bottomTrailing)

/// Il "reattore": acceso brilla, spento resta un anello grigio.
struct Reattore: View {
    let acceso: Bool
    var body: some View {
        let tinta = acceso ? azzurro : Color.gray.opacity(0.55)
        ZStack {
            if acceso {
                Circle().fill(RadialGradient(colors: [tinta.opacity(0.5), .clear], center: .center, startRadius: 2, endRadius: 34))
            }
            Circle().stroke(tinta.opacity(0.3), lineWidth: 1).frame(width: 52, height: 52)
            Circle().trim(from: 0, to: 0.75)
                .stroke(tinta.opacity(0.9), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [5, 4]))
                .frame(width: 44, height: 44)
                .rotationEffect(.degrees(-30))
            Circle()
                .fill(acceso ? AnyShapeStyle(RadialGradient(colors: [.white, tinta], center: .center, startRadius: 1, endRadius: 12))
                             : AnyShapeStyle(tinta.opacity(0.6)))
                .frame(width: 20, height: 20)
                .shadow(color: acceso ? tinta : .clear, radius: 8)
        }
        .frame(width: 60, height: 60)
    }
}

struct VistaJarvis: View {
    let voce: VoceJarvis

    var body: some View {
        let acceso = voce.stato.attivo
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Reattore(acceso: acceso)
                Spacer(minLength: 0)
                Circle()
                    .fill(acceso ? Color.green : Color.gray.opacity(0.5))
                    .frame(width: 8, height: 8)
                    .padding(.top, 4)
            }
            Spacer(minLength: 4)
            Text("Jarvis")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
            Text(acceso ? "Attivo, in ascolto" : "Spento")
                .font(.caption.weight(.medium))
                .foregroundStyle(acceso ? azzurro : .white.opacity(0.65))
            Text(acceso ? "Tocca per disattivare" : "Tocca per attivare")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.5))
                .padding(.top, 1)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(URL(string: "jarvis://toggle"))
        .containerBackground(for: .widget) { fondo }
    }
}

struct JarvisWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: StatoJarvis.kindWidget, provider: FornitoreJarvis()) { VistaJarvis(voce: $0) }
            .configurationDisplayName("Jarvis")
            .description("Accendi e spegni l'assistente vocale con un tocco.")
            .supportedFamilies([.systemSmall])
    }
}

@main
struct JarvisWidgetBundle: WidgetBundle {
    var body: some Widget { JarvisWidget() }
}
