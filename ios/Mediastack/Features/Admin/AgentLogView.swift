import SwiftUI

/// Live-Protokoll des laufenden bzw. letzten Script-Laufs (GET /api/log).
struct AgentLogView: View {
    @Environment(ServerStore.self) private var serverStore
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var offset = 0
    @State private var job: AgentJob?
    @State private var error: String?
    @State private var followTail = true

    /// Ältere Ausgabe abschneiden, damit die Ansicht flüssig bleibt.
    private let maxCharacters = 200_000

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .padding(.bottom, 8)
                    }
                    Text(text.isEmpty ? "Noch keine Ausgabe." : text)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("end")
                }
                .padding()
            }
            .onChange(of: text) {
                if followTail { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
        .navigationTitle(AgentAction.title(for: job?.action))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Fertig") { dismiss() }
            }
            ToolbarItem(placement: .principal) {
                if let job {
                    HStack(spacing: 6) {
                        JobBadge(job: job).controlSize(.small)
                        Text(AgentAction.title(for: job.action)).font(.headline)
                    }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    followTail.toggle()
                } label: {
                    Image(systemName: followTail ? "arrow.down.to.line.circle.fill" : "arrow.down.to.line.circle")
                }
                .accessibilityLabel(followTail ? "Automatisch scrollen aus" : "Automatisch scrollen an")
                ShareLink(item: text) { Image(systemName: "square.and.arrow.up") }
                    .disabled(text.isEmpty)
            }
        }
        .task { await poll() }
    }

    /// Liest neue Ausgabe; solange der Lauf läuft, jede Sekunde, danach alle 10 Sekunden.
    private func poll() async {
        while !Task.isCancelled {
            guard let agent = serverStore.agent else { return }
            do {
                // Alles bis zum aktuellen Ende holen (256 KB pro Abruf)
                while true {
                    let chunk = try await agent.log(offset: offset)
                    if offset > 0, let started = job?.started, chunk.job.started != started {
                        // neuer Lauf seit dem letzten Abruf: von vorn lesen
                        text = ""; offset = 0; job = chunk.job
                        continue
                    }
                    if chunk.offset < offset { text = "" }        // Log neu begonnen
                    let read = chunk.offset - (chunk.offset < offset ? 0 : offset)
                    offset = chunk.offset
                    job = chunk.job
                    if !chunk.data.isEmpty { append(chunk.data) }
                    if read < 256 * 1024 { break }
                }
                error = nil
            } catch {
                // Während eines Updates startet der Agent neu und ist kurz nicht erreichbar
                self.error = job?.running == true
                    ? "Agent kurz nicht erreichbar (wird bei Updates neu angelegt). Versuche es weiter …"
                    : error.localizedDescription
            }
            try? await Task.sleep(for: job?.running == false ? .seconds(10) : .seconds(1))
        }
    }

    private func append(_ chunk: String) {
        text += chunk
        if text.count > maxCharacters {
            let cut = text.index(text.endIndex, offsetBy: -maxCharacters)
            let lineStart = text[cut...].firstIndex(of: "\n").map { text.index(after: $0) } ?? cut
            text = "… (ältere Ausgabe gekürzt)\n" + text[lineStart...]
        }
    }
}
