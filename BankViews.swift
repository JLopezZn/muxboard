import AppKit
import SwiftUI

/// Encabezado de la barra lateral: el banco de esta ventana y cómo cambiarlo, crearlo o abrir otro en otra ventana.
struct BankMenu: View {
    @ObservedObject var banks = BankStore.shared
    @ObservedObject var model: WorkspaceModel
    let tmux: String?
    @Environment(\.openWindow) private var openWindow
    @State private var renaming: Bank?
    @State private var creating = false
    @State private var name = ""
    @State private var deleting: Bank?
    /// Banco elegido: se pregunta si abrirlo en otra ventana o en esta.
    @State private var opening: Bank?

    var body: some View {
        let current = model.bank
        Menu {
            Picker("Banco", selection: Binding(get: { current.id }, set: { id in
                opening = banks.banks.first { $0.id == id && $0.id != current.id }
            })) {
                ForEach(banks.banks) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Nuevo banco…") { name = ""; creating = true }
            Button("Renombrar «\(current.name)»…") { name = current.name; renaming = current }
            Divider()
            Button("Borrar «\(current.name)»…") { deleting = current }
                .disabled(banks.banks.count < 2)
        } label: {
            Text(current.name.uppercased()).font(.caption.bold())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Banco de proyectos de esta ventana")
        .accessibilityLabel("Banco \(current.name)")
        .alert("Nuevo banco", isPresented: $creating) {
            TextField("Nombre", text: $name)
            Button("Cancelar", role: .cancel) {}
            Button("Crear") {
                let id = banks.add(name: name)
                opening = banks.banks.first { $0.id == id }
            }
        } message: { Text("Un espacio aparte con sus propios proyectos y sesiones, como «Trabajo» o «Personal».") }
        .confirmationDialog("Abrir «\(opening?.name ?? "")»",
                            isPresented: Binding(get: { opening != nil }, set: { if !$0 { opening = nil } }),
                            presenting: opening) { bank in
            Button("En otra ventana") { openWindow(id: "main", value: bank.id); opening = nil }
            Button("En esta ventana") { model.switchBank(bank.id, tmux: tmux); opening = nil }
            Button("Cancelar", role: .cancel) { opening = nil }
        } message: { _ in
            Text("Cada banco tiene sus propios proyectos y sesiones.")
        }
        .alert("Renombrar banco", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { bank in
            TextField("Nombre", text: $name)
            Button("Cancelar", role: .cancel) { renaming = nil }
            Button("Renombrar") { banks.rename(bank.id, to: name); renaming = nil }
        }
        .alert("¿Borrar el banco «\(deleting?.name ?? "")»?",
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { bank in
            Button("Cancelar", role: .cancel) { deleting = nil }
            Button("Borrar", role: .destructive) {
                banks.remove(bank.id)
                deleting = nil
                model.switchBank(banks.banks[0].id, tmux: tmux)
            }
        } message: { _ in
            Text("Sus proyectos salen de la lista y sus sesiones pasan a «\(banks.banks.first { $0.id != deleting?.id }?.name ?? "")». No se borra ninguna carpeta, worktree ni sesión de tmux.")
        }
    }
}

/// Lee la ventana que contiene la vista.
struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { window = view.window }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if window !== view.window { DispatchQueue.main.async { window = view.window } }
    }
}

enum FrontWindow {
    /// Con varias ventanas, un aviso compartido (del Store) solo aparece en la del frente.
    static func contains(_ window: NSWindow?) -> Bool {
        guard let window else { return true }
        if let key = NSApp.keyWindow.map({ $0.sheetParent ?? $0 }), key.isVisible, !(key is NSPanel) { return key === window }
        let front = NSApp.orderedWindows.first { $0.isVisible && !($0 is NSPanel) && $0.contentViewController != nil }
        return front.map { $0 === window } ?? true
    }
}
