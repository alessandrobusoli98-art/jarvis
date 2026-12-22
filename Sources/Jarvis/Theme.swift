import SwiftUI
import AppKit

// Tema del centro di controllo: colori, sfondo di vetro e componenti grafici condivisi.

// MARK: palette

enum Palette {
    static let cyan = Color(red: 0.35, green: 0.85, blue: 1.0)
    static let green = Color(red: 0.45, green: 1.0, blue: 0.7)
    static let amber = Color(red: 1.0, green: 0.74, blue: 0.3)
    static let violet = Color(red: 0.68, green: 0.55, blue: 1.0)
    static let red = Color(red: 1.0, green: 0.42, blue: 0.38)
    static let text = Color.white.opacity(0.92)
    static let muted = Color.white.opacity(0.55)
}

struct GlassBackground: View {
    var body: some View {
        ZStack {
            VisualEffect()
            // Bagliori morbidi agli angoli, nei colori del reattore.
            RadialGradient(colors: [Palette.cyan.opacity(0.22), .clear], center: .topLeading, startRadius: 10, endRadius: 520)
            RadialGradient(colors: [Palette.violet.opacity(0.16), .clear], center: .bottomTrailing, startRadius: 10, endRadius: 560)
            LinearGradient(colors: [Color.black.opacity(0.25), Color.black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }
}

private struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: componenti

struct ReactorBadge: View {
    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            ZStack {
                Circle().fill(RadialGradient(colors: [Palette.cyan.opacity(0.5), .clear], center: .center, startRadius: 2, endRadius: 34))
                Circle().trim(from: 0, to: 0.7)
                    .stroke(Palette.cyan.opacity(0.85), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 4]))
                    .frame(width: 46, height: 46)
                    .rotationEffect(.degrees(t * 25))
                Circle().fill(RadialGradient(colors: [.white, Palette.cyan, Palette.cyan.opacity(0.2)], center: .center, startRadius: 1, endRadius: 12))
                    .frame(width: 20, height: 20)
                    .shadow(color: Palette.cyan, radius: 10)
            }
            .frame(width: 64, height: 64)
        }
    }
}

/// Punto luminoso che pulsa mentre l'agente lavora.
struct PulseDot: View {
    let color: Color
    let active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active)) { tl in
            let phase = active ? (sin(tl.date.timeIntervalSinceReferenceDate * 3.2) + 1) / 2 : 0.6
            Circle().fill(color)
                .frame(width: 9, height: 9)
                .shadow(color: color, radius: 3 + 5 * phase)
                .opacity(0.55 + 0.45 * phase)
        }
        .frame(width: 9, height: 9)
    }
}

struct SectionTitle: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .tracking(1.8)
            .foregroundStyle(color)
    }
}

struct Chip: View {
    let text: String
    let color: Color
    var icon: String? = nil
    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: 9, weight: .semibold)) }
            Text(text).font(.system(size: 9.5, weight: .semibold, design: .monospaced)).tracking(1.1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.12)))
        .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 0.8))
    }
}

struct GlassButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Surface(configuration: configuration) }

    private struct Surface: View {
        let configuration: Configuration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.text)
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.2 : hovering ? 0.15 : 0.08)))
                .overlay(Capsule().stroke(Color.white.opacity(hovering ? 0.3 : 0.14), lineWidth: 0.8))
                .contentShape(Capsule())
                .clickable($hovering)
        }
    }
}

/// Riquadro o riga cliccabile: al passaggio del mouse si accende nel suo colore e il puntatore diventa la mano.
struct SelectorStyle: ButtonStyle {
    let color: Color
    let radius: CGFloat
    /// Le righe degli elenchi si illuminano senza sollevarsi.
    var lifts = true

    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, color: color, radius: radius, lifts: lifts)
    }

    private struct Surface: View {
        let configuration: Configuration
        let color: Color
        let radius: CGFloat
        let lifts: Bool
        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            configuration.label
                .background(shape.fill(color.opacity(configuration.isPressed ? 0.2 : hovering ? 0.12 : 0)))
                .overlay(shape.stroke(color.opacity(hovering ? 0.6 : 0), lineWidth: 1))
                .shadow(color: color.opacity(hovering && lifts ? 0.3 : 0), radius: 12)
                .scaleEffect(reduceMotion || !lifts ? 1 : configuration.isPressed ? 0.985 : hovering ? 1.015 : 1)
                .contentShape(shape)
                .clickable($hovering)
        }
    }
}

extension View {
    /// Segue il passaggio del mouse e, da macOS 15, mostra la mano.
    @ViewBuilder func clickable(_ hovering: Binding<Bool>) -> some View {
        let tracked = onHover { inside in withAnimation(.easeOut(duration: 0.15)) { hovering.wrappedValue = inside } }
        if #available(macOS 15.0, *) { tracked.pointerStyle(.link) } else { tracked }
    }

    func glassCard(radius: CGFloat, accent: Color? = nil) -> some View {
        background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(LinearGradient(colors: [Color.white.opacity(0.07), (accent ?? .white).opacity(0.02)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .stroke(LinearGradient(colors: [Color.white.opacity(0.22), (accent ?? .white).opacity(0.06)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9)
                )
                .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
        )
    }
}
