import SwiftUI

struct BroadcastTarget: Identifiable {
    let id = UUID()
    let sessionName: String
}

/// Escribe un mensaje una vez y lo manda a los agentes elegidos del grid abierto.
struct BroadcastSheet: View {
    let sessionName: String
    let tmux: String
    let close: () -> Void
    let sent: (Int) -> Void

    @AppStorage("broadcastEnter") private var enter = true
    @State private var agents: [LiveSession.Agent] = []
    @State private var chosen: Set<String> = []
    @State private var text = ""
    @State private var loading = true
    @State private var sending = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    private var message: String { text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
    private var allChosen: Bool { !agents.isEmpty && chosen.count == agents.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Mensaje a varios agentes").font(.headline)
                Text("Se manda el mismo texto a cada agente que elijas de «\(sessionName)».")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("AGENTES").font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                Button(allChosen ? "Ninguno" : "Todos") {
                    chosen = allChosen ? [] : Set(agents.map(\.id))
                }
                .buttonStyle(.link).font(.caption)
                .disabled(agents.isEmpty)
            }
            if loading {
                ProgressView().frame(maxWidth: .infinity)
            } else if agents.isEmpty {
                Text("No se encontraron agentes en este grid.").font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(agents) { agent in
                            Toggle(isOn: Binding(get: { chosen.contains(agent.id) },
                                                 set: { if $0 { chosen.insert(agent.id) } else { chosen.remove(agent.id) } })) {
                                HStack(spacing: 6) {
                                    Text(agent.name)
                                    Text(agent.command).font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 170)
            }
            Text("MENSAJE").font(.caption.bold()).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.body.monospaced())
                .focused($focused)
                .frame(minHeight: 100)
                .padding(4)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.3)))
                .accessibilityLabel("Mensaje")
            Toggle("Pulsar Enter al final para enviarlo", isOn: $enter)
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("⌘↩ para enviar").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancelar", action: close).keyboardShortcut(.cancelAction)
                Button(sending ? "Enviando…" : "Enviar a \(chosen.count)") { send() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(chosen.isEmpty || message.isEmpty || sending)
            }
        }
        .padding(18)
        .frame(width: 460)
        .task { await load() }
    }

    private func load() async {
        let tmux = tmux, sessionName = sessionName
        let result = await Task.detached { Result { try LiveSession(tmux: [tmux]).agents(sessionName: sessionName) } }.value
        loading = false
        switch result {
        case .success(let found):
            agents = found
            chosen = Set(found.map(\.id))
            focused = true
        case .failure(let error):
            problem = error.localizedDescription
        }
    }

    private func send() {
        let panes = agents.map(\.id).filter(chosen.contains)
        let tmux = tmux, sessionName = sessionName, message = message, enter = enter
        sending = true
        problem = nil
        Task {
            let result = await Task.detached {
                Result { try LiveSession(tmux: [tmux]).send(message, to: panes, sessionName: sessionName, enter: enter) }
            }.value
            sending = false
            switch result {
            case .success(let reached): sent(reached.count)
            case .failure(let error): problem = error.localizedDescription
            }
        }
    }
}
