import SwiftUI

struct WorkspaceFilePanel<Content: View>: View {
    @Binding var collapsed: Bool
    let title: String
    let browsingChanges: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if !collapsed {
                    Image(systemName: browsingChanges ? "arrow.left.arrow.right" : "doc.text")
                    Text(title).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text("Solo lectura").font(.caption).foregroundStyle(.secondary)
                }
                Button { collapsed.toggle() } label: {
                    HStack(spacing: 3) {
                        if collapsed {
                            Image(systemName: "doc.text")
                        }
                        Image(systemName: collapsed ? "chevron.right" : "chevron.left")
                    }
                    .font(.system(size: 11))
                    .frame(width: collapsed ? 30 : 20, height: 20)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(collapsed ? "Mostrar visor de archivos" : "Ocultar visor de archivos")
                .accessibilityLabel(collapsed ? "Mostrar visor de archivos" : "Ocultar visor de archivos")
            }
            .padding(collapsed ? 0 : 10)
            .frame(maxWidth: .infinity, alignment: collapsed ? .center : .leading)
            Divider()
            if collapsed {
                Spacer()
            } else {
                content()
            }
        }
        .frame(minWidth: collapsed ? 48 : 280, idealWidth: collapsed ? 48 : 420,
               maxWidth: collapsed ? 48 : .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .textBackgroundColor))
    }
}
