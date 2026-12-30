import SwiftUI

struct LiveAgentControls: View {
    let selected: LivePaneSelection?
    @Binding var confirmation: LivePaneSelection?
    let disabled: Bool
    let removing: Bool
    let notice: String?
    let requestRemoval: () -> Void
    let remove: (LivePaneSelection) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let candidate = confirmation {
                Label("¿Borrar «\(candidate.displayName)» (\(candidate.paneID))?", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Se cerrará el panel en «\(candidate.sessionName)» y terminará su proceso. No se puede deshacer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancelar") { confirmation = nil }
                    Button("Sí, borrar", role: .destructive) {
                        confirmation = nil
                        remove(candidate)
                    }
                    .disabled(disabled)
                }
            } else {
                HStack(spacing: 8) {
                    if let selected {
                        Label(selected.displayName, systemImage: "rectangle.inset.filled")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(selected.paneID).font(.caption.monospaced()).foregroundStyle(.secondary)
                    } else {
                        Text("Haz clic en un agente para seleccionarlo")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if selected != nil {
                        Button(role: .destructive, action: requestRemoval) {
                            Label("Borrar agente", systemImage: "trash")
                        }
                        .disabled(disabled)
                    }
                }
                .frame(height: 26)
            }
            if removing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Cerrando el agente…").font(.caption)
                }
            }
            if let notice {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
