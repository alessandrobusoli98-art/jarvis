import SwiftUI
import AppKit

// Scheda di un lavoro concluso nel resoconto: esito, verifica, dettagli espandibili e analisi in Markdown.

struct AgentCard: View {
    let agent: AgentState
    let check: Verification.Check?
    let expanded: Bool
    /// Assente nel pannello del centro di controllo, dove la scheda è sempre aperta.
    let toggle: (() -> Void)?

    private var report: AgentReport { agent.report ?? AgentReport() }
    private var color: Color {
        switch agent.status {
        case .done: return report.esito == "parziale" ? Palette.amber : Palette.green
        case .failed: return Palette.red
        default: return Palette.muted
        }
    }
    private var esito: String {
        agent.status == .failed ? "NON CONCLUSO" : report.esito.uppercased()
    }
    private var duration: String {
        guard let s = agent.startedAt, let e = agent.endedAt else { return "" }
        let m = Int(e.timeIntervalSince(s) / 60)
        return m < 1 ? "<1 min" : "\(m) min"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Circle().fill(color).frame(width: 9, height: 9).shadow(color: color, radius: 5)
                Text(agent.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.text)
                Text(agent.id.uppercased())
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Palette.muted)
                Chip(text: esito, color: color)
                if let check {
                    Chip(text: check.verificato ? "VERIFICATO" : "DA CONTROLLARE",
                         color: check.verificato ? Palette.cyan : Palette.amber,
                         icon: check.verificato ? "checkmark.shield" : "exclamationmark.shield")
                }
                Spacer()
                if !duration.isEmpty {
                    Text(duration).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
                }
                if let toggle {
                    Button(action: toggle) {
                        Label(expanded ? "Riduci" : "Dettagli", systemImage: expanded ? "chevron.up" : "chevron.down")
                    }
                    .buttonStyle(GlassButton())
                }
            }
            Text(report.sintesi.isEmpty ? "Nessuna sintesi." : report.sintesi)
                .font(.system(size: 13))
                .foregroundStyle(Palette.text.opacity(0.85))
                .lineLimit(expanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            if expanded { details.transition(.opacity.combined(with: .move(edge: .top))) }
        }
        .padding(18)
        .glassCard(radius: 18)
    }

    @ViewBuilder
    private var details: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let check, !check.nota.isEmpty {
                InfoSection(title: "Esito della verifica", color: check.verificato ? Palette.cyan : Palette.amber, items: [check.nota])
            }
            InfoSection(title: "Fatto", color: Palette.green, items: report.fatto)
            InfoSection(title: "Problemi e punti da rivedere", color: Palette.amber, items: report.daRivedere)
            InfoSection(title: "Da approfondire", color: Palette.violet, items: report.daApprofondire)
            if !report.dettaglio.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(text: "Analisi completa", color: Palette.cyan)
                    Markdown(text: report.dettaglio)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.28)))
                }
            }
            if let steps = agent.steps, !steps.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(text: "Cronologia dei passaggi", color: Palette.cyan)
                    StepList(steps: steps, follow: false)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(text: "Istruzioni ricevute", color: Palette.muted)
                Text(agent.brief)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if !report.file.isEmpty || agent.sessionId != nil {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(text: "File e sessione", color: Palette.cyan)
                    ForEach(report.file, id: \.self) { path in
                        HStack(spacing: 10) {
                            Image(systemName: "doc.text").foregroundStyle(Palette.cyan)
                            Text(path)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(Palette.text)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Apri") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }.buttonStyle(GlassButton())
                            Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                                .buttonStyle(GlassButton())
                        }
                    }
                    if let sid = agent.sessionId {
                        Button {
                            Terminal.resume(sessionId: sid, cwd: agent.folder.hasPrefix("/") ? agent.folder : nil)
                        } label: {
                            Label("Continua questo lavoro in Terminale", systemImage: "terminal")
                        }
                        .buttonStyle(GlassButton())
                    }
                }
            }
        }
        .padding(.top, 4)
    }
}

private struct InfoSection: View {
    let title: String
    let color: Color
    let items: [String]
    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                SectionTitle(text: title, color: color)
                ForEach(items, id: \.self) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("›").foregroundStyle(color)
                        Text(item)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }
}

/// Markdown semplice: titoli ed elenchi riga per riga, grassetto/corsivo/codice con AttributedString.
private struct Markdown: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
                line(raw)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func line(_ raw: String) -> some View {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.isEmpty {
            Spacer().frame(height: 2)
        } else if s.hasPrefix("#") {
            inline(s.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Palette.text)
                .padding(.top, 4)
        } else if s.hasPrefix("- ") || s.hasPrefix("* ") || s.hasPrefix("• ") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundStyle(Palette.cyan)
                inline(String(s.dropFirst(2))).font(.system(size: 12.5)).foregroundStyle(Palette.text.opacity(0.88))
            }
            .padding(.leading, raw.hasPrefix("  ") ? 16 : 0)
        } else {
            inline(s).font(.system(size: 12.5)).foregroundStyle(Palette.text.opacity(0.88))
        }
    }

    private func inline(_ s: String) -> Text {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let a = try? AttributedString(markdown: s, options: opts) { return Text(a) }
        return Text(s)
    }
}
