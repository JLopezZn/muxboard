import AppKit
import SwiftUI

/// Estado de «Actualizar Muxboard»: busca cambios en GitHub cada 30 minutos y al abrir.
@MainActor
final class UpdateModel: ObservableObject {
    enum Phase: Equatable { case idle, checking, updating, updated }

    static let shared = UpdateModel()

    @Published var pending: Updater.Pending?
    @Published var phase = Phase.idle
    @Published var alert: UpdateAlert?
    let source = Updater.source()
    private var timer: Timer?

    struct UpdateAlert: Identifiable {
        enum Kind { case confirm, upToDate, updated, failed }
        let id = UUID()
        let kind: Kind
        let message: String
    }

    var available: Int { pending?.commits.count ?? 0 }

    func start() {
        guard source != nil, timer == nil else { return }
        check(silently: true)
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check(silently: true) }
        }
    }

    /// Botón: si ya sabe que hay cambios, pide confirmar; si no, busca y avisa el resultado.
    func buttonPressed() {
        if available > 0 { confirm() } else { check(silently: false) }
    }

    func check(silently: Bool) {
        guard let source, phase == .idle || phase == .updated else { return }
        let previous = phase
        phase = .checking
        Task.detached(priority: .utility) {
            let result = Result { try Updater.check(source: source) }
            await MainActor.run {
                self.phase = previous
                switch result {
                case .success(let found):
                    self.pending = found.commits.isEmpty ? nil : found
                    if !silently {
                        if found.commits.isEmpty {
                            self.alert = UpdateAlert(kind: .upToDate, message: "Muxboard está al día con \(found.upstream).")
                        } else {
                            self.confirm()
                        }
                    }
                case .failure(let error):
                    if !silently { self.alert = UpdateAlert(kind: .failed, message: error.localizedDescription) }
                }
            }
        }
    }

    private func confirm() {
        guard let pending, let source else { return }
        if let blocker = Updater.blocker(source: source) {
            alert = UpdateAlert(kind: .failed, message: blocker)
            return
        }
        let list = pending.commits.prefix(10).map { "• \($0)" }.joined(separator: "\n")
        let more = pending.commits.count > 10 ? "\n…y \(pending.commits.count - 10) más" : ""
        alert = UpdateAlert(kind: .confirm, message: "\(pending.commits.count) cambio(s) nuevo(s) en \(pending.upstream):\n\n\(list)\(more)\n\nSe bajarán y se compilará la app (tarda uno o dos minutos). Tus sesiones de tmux y sus agentes siguen corriendo.")
    }

    func update() {
        guard let source, phase != .updating else { return }
        let installDir = Bundle.main.bundleURL.deletingLastPathComponent().path
        phase = .updating
        Task.detached(priority: .userInitiated) {
            let result = Result { try Updater.update(source: source, installDir: installDir) }
            await MainActor.run {
                switch result {
                case .success(let output):
                    if let old = Updater.previousInstall(in: output) {
                        NSWorkspace.shared.recycle([URL(fileURLWithPath: old)])
                    }
                    self.pending = nil
                    self.phase = .updated
                    self.alert = UpdateAlert(kind: .updated, message: "Se instaló la versión nueva. Reinicia Muxboard para usarla; tus sesiones de tmux siguen corriendo.")
                case .failure(let error):
                    self.phase = .idle
                    self.alert = UpdateAlert(kind: .failed, message: error.localizedDescription)
                    self.check(silently: true)
                }
            }
        }
    }

    /// Cierra la app (preguntando por sesiones sin guardar, como siempre) y la vuelve a abrir.
    func relaunch() {
        let app = Bundle.main.bundleURL.path
        let pid = ProcessInfo.processInfo.processIdentifier
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Espera hasta 60 s a que esta app se cierre; si se canceló la salida, no abre otra.
        helper.arguments = ["-c", "for i in $(seq 300); do kill -0 \(pid) 2>/dev/null || { open \"$0\"; exit 0; }; sleep 0.2; done", app]
        try? helper.run()
        NSApp.terminate(nil)
    }
}

/// Botón de la barra superior. Azul con el número de cambios cuando hay una versión nueva.
struct UpdateButton: View {
    @ObservedObject var model: UpdateModel

    var body: some View {
        if model.source != nil {
            Button { model.phase == .updated ? model.relaunch() : model.buttonPressed() } label: {
                switch model.phase {
                case .checking, .updating:
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.small)
                        if model.phase == .updating { Text("Actualizando…").font(.caption) }
                    }
                case .updated:
                    Label("Reiniciar para actualizar", systemImage: "arrow.clockwise.circle.fill").font(.caption)
                case .idle:
                    if model.available > 0 {
                        Label("Actualizar Muxboard (\(model.available))", systemImage: "arrow.down.circle.fill").font(.caption)
                    } else {
                        Image(systemName: "arrow.down.circle")
                    }
                }
            }
            .foregroundStyle(model.available > 0 || model.phase == .updated ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
            .disabled(model.phase == .checking || model.phase == .updating)
            .help(help)
            .onAppear { model.start() }
            .alert(title, isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } }),
                   presenting: model.alert) { alert in
                switch alert.kind {
                case .confirm:
                    Button("Cancelar", role: .cancel) {}
                    Button("Actualizar") { model.update() }
                case .updated:
                    Button("Después", role: .cancel) {}
                    Button("Reiniciar ahora") { model.relaunch() }
                case .upToDate, .failed:
                    Button("OK") {}
                }
            } message: { alert in Text(alert.message) }
        }
    }

    private var title: String {
        switch model.alert?.kind {
        case .confirm: return "Hay una versión nueva de Muxboard"
        case .updated: return "Muxboard se actualizó"
        case .upToDate: return "Sin actualizaciones"
        case .failed, .none: return "No se pudo actualizar"
        }
    }

    private var help: String {
        switch model.phase {
        case .checking: return "Buscando actualizaciones…"
        case .updating: return "Bajando cambios y compilando Muxboard…"
        case .updated: return "La versión nueva está instalada. Clic para reiniciar."
        case .idle: return model.available > 0 ? "Hay \(model.available) cambio(s) nuevo(s) en GitHub. Clic para actualizar." : "Buscar actualizaciones de Muxboard"
        }
    }
}
