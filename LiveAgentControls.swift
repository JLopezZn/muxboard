import SwiftUI
import AppKit

struct LiveAgentControls: View {
    let selected: LivePaneSelection?
    @Binding var confirmation: LivePaneSelection?
    let disabled: Bool
    let removing: Bool
    let notice: String?
    let requestRemoval: () -> Void
    let remove: (LivePaneSelection) -> Void
    var move: ((LivePaneSelection, Int) -> Void)? = nil
    /// El agente seleccionado es el director del grid.
    var isDirector = false
    /// Lo hace director o se lo quita.
    var director: ((LivePaneSelection) -> Void)? = nil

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
                    NativeButton(title: "Cancelar", keyEquivalent: "\u{1b}") { confirmation = nil }
                    NativeButton(title: "Sí, borrar", destructive: true, enabled: !disabled) {
                        confirmation = nil
                        remove(candidate)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    if let selected {
                        Label(selected.displayName, systemImage: isDirector ? "crown.fill" : "rectangle.inset.filled")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(selected.paneID).font(.caption.monospaced()).foregroundStyle(.secondary)
                    } else {
                        Text("Haz clic en un agente para seleccionarlo")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let selected, let move {
                        NativeButton(title: "Mover antes", symbols: ["arrow.left"], help: "Mover antes en el grid",
                                     enabled: !disabled) { move(selected, -1) }
                        NativeButton(title: "Mover después", symbols: ["arrow.right"], help: "Mover después en el grid",
                                     enabled: !disabled) { move(selected, 1) }
                    }
                    if let selected, let director {
                        NativeButton(title: isDirector ? "Quitar director" : "Hacer director",
                                     symbol: isDirector ? "crown.fill" : "crown",
                                     help: isDirector ? "Deja de coordinar a los demás agentes"
                                                      : "Le explica que vive en tmux y cómo hablar con los demás agentes para coordinarlos",
                                     enabled: !disabled) { director(selected) }
                    }
                    if selected != nil {
                        NativeButton(title: "Borrar agente", symbol: "trash", destructive: true,
                                     enabled: !disabled, action: requestRemoval)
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

/// Botón nativo de AppKit (NSButton). Se ve igual que un Button de SwiftUI, pero es un control
/// real: recibe el clic aunque la terminal esté al lado y se puede pulsar en las pruebas.
struct NativeButton: NSViewRepresentable {
    let title: String
    var symbol: String? = nil
    /// Varios símbolos lado a lado, sin texto (botón de solo icono).
    var symbols: [String] = []
    var small = false
    var help: String? = nil
    var destructive = false
    var enabled = true
    var keyEquivalent = ""
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.press))
        button.bezelStyle = .push
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        button.controlSize = small ? .small : .regular
        if symbols.isEmpty {
            button.title = title
            button.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            button.imagePosition = symbol == nil ? .noImage : .imageLeading
        } else {
            button.title = ""
            button.image = Self.combined(symbols, pointSize: small ? 10 : 12)
            button.imagePosition = .imageOnly
        }
        button.toolTip = help
        button.hasDestructiveAction = destructive
        button.contentTintColor = destructive ? .systemRed : nil
        button.isEnabled = enabled
        button.keyEquivalent = keyEquivalent
        button.setAccessibilityLabel(title)
    }

    /// Une varios símbolos en una sola imagen de plantilla (se adapta al tema claro u oscuro).
    static func combined(_ names: [String], pointSize: CGFloat) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        let images = names.compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.withSymbolConfiguration(config) }
        guard images.count > 1 else { return images.first }
        let gap: CGFloat = 3
        let size = NSSize(width: images.map(\.size.width).reduce(0, +) + gap * CGFloat(images.count - 1),
                          height: images.map(\.size.height).max() ?? 0)
        let result = NSImage(size: size, flipped: false) { _ in
            var x: CGFloat = 0
            for image in images {
                image.draw(in: NSRect(x: x, y: (size.height - image.size.height) / 2, width: image.size.width, height: image.size.height))
                x += image.size.width + gap
            }
            return true
        }
        result.isTemplate = true
        return result
    }

    final class Coordinator: NSObject {
        var action: () -> Void = {}
        @objc func press() { action() }
    }
}
