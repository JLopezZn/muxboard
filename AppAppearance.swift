import SwiftUI

struct AppAppearance: ViewModifier {
    let dark: Bool

    func body(content: Content) -> some View {
        content.preferredColorScheme(dark ? .dark : .light)
            .environment(\.colorScheme, dark ? .dark : .light)
    }
}

struct ThemeAwareMenu<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu(title, content: content).id(colorScheme)
    }
}
