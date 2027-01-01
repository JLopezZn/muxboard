import AppKit
import SwiftUI

/// Switch para usar o no el Vibe Key y engrane para configurar sus controles.
struct VibeKeyToolbar: View {
    @ObservedObject private var vibe = VibeKey.shared
    @State private var configuring = false

    var body: some View {
        HStack(spacing: 6) {
            Toggle(isOn: $vibe.enabled) {
                HStack(spacing: 4) {
                    Image(systemName: "dial.medium")
                    Text("Vibe Key").lineLimit(1).fixedSize()
                    if vibe.enabled {
                        Circle().fill(statusColor).frame(width: 7, height: 7)
                    }
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .help(statusText)
            if vibe.enabled && vibe.status == .noPermission {
                Button("Dar permiso") { VibeKeySettings.openPermission() }
                    .controlSize(.small)
                    .help(statusText)
            } else if vibe.enabled && vibe.needsAccessibility {
                Button("Dar Accesibilidad") { VibeKeySettings.openAccessibility() }
                    .controlSize(.small)
                    .help("Para cambiar de escritorio o de app con la perilla, Muxboard necesita el permiso de Accesibilidad.")
            }
            Button { configuring = true } label: { Image(systemName: "gearshape") }
                .buttonStyle(.borderless)
                .help("Configurar qué hace cada control del Vibe Key")
        }
        .sheet(isPresented: $configuring) { VibeKeySettings(close: { configuring = false }) }
    }

    private var statusColor: Color {
        vibe.status == .ready ? .green : vibe.status == .notConnected ? .secondary : .orange
    }

    private var statusText: String { VibeKeySettings.describe(vibe.status) }
}

struct VibeKeySettings: View {
    @ObservedObject private var vibe = VibeKey.shared
    let close: () -> Void
    @State private var recording: Slot?
    @State private var monitor: Any?
    @State private var hint: String?

    /// Un renglón configurable: un control solo o una combinación de dos botones.
    enum Slot: Hashable {
        case control(VibeKeyControl)
        case combo(VibeKeyCombo)

        var title: String {
            switch self {
            case .control(let control): return control.title
            case .combo(let combo): return combo.title
            }
        }
    }

    static func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openPermission() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    static func describe(_ status: VibeKey.Status) -> String {
        switch status {
        case .off: return "Apagado: el Vibe Key escribe sus teclas normales en cualquier app."
        case .noPermission: return "Falta el permiso de «Monitoreo de entrada» para Muxboard, así que el Vibe Key sigue escribiendo sus teclas. Actívalo en Ajustes del Sistema → Privacidad y seguridad → Monitoreo de entrada y regresa a Muxboard."
        case .notConnected: return "Prendido, pero no veo el dongle del Vibe Key conectado."
        case .studioOpen: return "Ulanzi Studio está abierto y se queda con los botones: ciérralo para usar el Vibe Key en Muxboard."
        case .ready: return "Prendido: el Vibe Key solo maneja Muxboard. El teclado de la Mac no cambia."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Vibe Key").font(.title2.weight(.semibold))
                Spacer()
                Toggle("Usar en Muxboard", isOn: $vibe.enabled).toggleStyle(.switch)
            }
            Text(Self.describe(vibe.status))
                .font(.callout)
                .foregroundStyle(vibe.status == .noPermission ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if vibe.status == .noPermission {
                Button("Abrir Monitoreo de entrada") { VibeKeySettings.openPermission() }
            }
            if vibe.needsAccessibility {
                HStack {
                    Text("Para cambiar de escritorio o de app, Muxboard necesita el permiso de Accesibilidad.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Abrir Accesibilidad") {
                        VibeKeySettings.openAccessibility()
                    }
                }
            }


            ScrollView {
                VStack(alignment: .leading, spacing: 14) {

            box(VibeKeyControl.allCases.map { Slot.control($0) })

            VStack(alignment: .leading, spacing: 6) {
                Text("Combinaciones").font(.headline)
                Text("Presiona los dos botones juntos. Un botón con combinación espera un instante antes de hacer lo suyo, por si llega su pareja.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            box(VibeKeyCombo.allCases.map { Slot.combo($0) })

            VStack(alignment: .leading, spacing: 6) {
                Text("Botón sostenido + perilla").font(.headline)
                Text("Mantén presionado el botón y gira la perilla. Funciona en cualquier app. Un botón con algo aquí hace lo suyo al soltarlo, solo si no giraste la perilla.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                ForEach(VibeKeyHold.buttons) { control in
                    HStack(spacing: 10) {
                        Image(systemName: control.symbol).frame(width: 18)
                        Text(control.title).lineLimit(1)
                        Spacer()
                        Picker("", selection: Binding(get: { vibe.holds[control] ?? .nothing },
                                                      set: { vibe.holds[control] = $0 })) {
                            ForEach(VibeKeyHold.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 306)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    if control != VibeKeyHold.buttons.last { Divider() }
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
                }
                .padding(.trailing, 12)
            }
            .frame(maxHeight: 470)

            Text(hint ?? "Las acciones van al agente seleccionado del grid de la última ventana de Muxboard que usaste. Al presionar un control del Vibe Key se resalta aquí.")
                .font(.caption)
                .foregroundStyle(hint == nil ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Restaurar") {
                    stopRecording()
                    vibe.bindings = VibeKeyMap.defaults
                    vibe.combos = VibeKeyMap.comboDefaults
                    vibe.holds = VibeKeyMap.holdDefaults
                }
                Spacer()
                Button("Listo") {
                    stopRecording()
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(recording != nil)
            }
        }
        .padding(20)
        .frame(width: 600)
        .onDisappear { stopRecording() }
    }

    private func box(_ slots: [Slot]) -> some View {
        VStack(spacing: 0) {
            ForEach(slots, id: \.self) { slot in
                row(slot)
                if slot != slots.last { Divider() }
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
    }

    private func action(_ slot: Slot) -> VibeKeyAction {
        switch slot {
        case .control(let control): return vibe.bindings[control] ?? .nothing
        case .combo(let combo): return vibe.combos[combo] ?? .nothing
        }
    }

    private func set(_ action: VibeKeyAction, _ slot: Slot) {
        switch slot {
        case .control(let control): vibe.bindings[control] = action
        case .combo(let combo): vibe.combos[combo] = action
        }
    }

    private func highlighted(_ slot: Slot) -> Bool {
        switch slot {
        case .control(let control): return vibe.lastPressed == control
        case .combo(let combo): return vibe.lastCombo == combo
        }
    }

    @ViewBuilder private func row(_ slot: Slot) -> some View {
        let current = action(slot)
        HStack(spacing: 10) {
            if case .control(let control) = slot {
                Image(systemName: control.symbol).frame(width: 18)
            } else {
                Image(systemName: "plus.circle").frame(width: 18)
            }
            Text(slot.title).lineLimit(1)
            Spacer()
            Picker("", selection: Binding(get: { current.kind }, set: { kind in choose(kind, for: slot) })) {
                ForEach(VibeKeyAction.Kind.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: 200)
            Group {
                if case .keys(let stroke) = current {
                    Button {
                        recording == slot ? stopRecording() : startRecording(slot)
                    } label: {
                        Text(recording == slot ? "Presiona…" : stroke.label)
                            .frame(minWidth: 70)
                    }
                    .help("Haz clic y presiona en el teclado de la Mac la tecla o combinación que debe mandar")
                } else {
                    Color.clear
                }
            }
            .frame(width: 96, height: 22)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(highlighted(slot) ? Color.accentColor.opacity(0.18) : Color.clear)
        .animation(.easeOut(duration: 0.2), value: highlighted(slot))
    }

    private func choose(_ kind: VibeKeyAction.Kind, for slot: Slot) {
        stopRecording()
        if kind == .keys, case .keys = action(slot) { return }
        set(VibeKeyAction(kind: kind), slot)
        if kind == .keys { startRecording(slot) }
    }

    private func startRecording(_ slot: Slot) {
        stopRecording()
        recording = slot
        hint = "Presiona en el teclado de la Mac la tecla o combinación para «\(slot.title)»."
        // Se queda con la siguiente tecla para que no haga nada más en la ventana (Esc incluido).
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let current = recording else { return event }
            let flags = event.modifierFlags
            if let stroke = VibeKeyMap.stroke(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                              control: flags.contains(.control), option: flags.contains(.option),
                                              shift: flags.contains(.shift), command: flags.contains(.command)) {
                set(.keys(stroke), current)
                stopRecording()
            } else {
                hint = flags.contains(.command)
                    ? "Las combinaciones con ⌘ no llegan a la terminal; usa ⌃, ⌥ o ⇧."
                    : "Esa tecla no se puede mandar a la terminal; prueba otra."
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        hint = nil
    }
}
