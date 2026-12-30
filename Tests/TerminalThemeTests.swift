import AppKit
import CoreImage
import SwiftTerm

@main
struct TerminalThemeTests {
    static func check(_ condition: Bool, _ message: String) {
        if !condition {
            print("FALLÓ: \(message)")
            exit(1)
        }
    }

    static func main() {
        _ = NSApplication.shared
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        TerminalTheme.apply(to: view)
        let terminal = view.getTerminal()
        view.feed(text: "\u{1b}[38;2;12;34;56;48;2;78;90;123mX")
        let original = terminal.getCharData(col: 0, row: 0)
        check(original != nil, "existe el contenido de la terminal")
        TerminalTheme.setLight(true, on: view)
        check(view.contentFilters.map(\.name) == ["CIColorInvert", "CIHueAdjust", "CIGammaAdjust"] &&
              view.layer?.filters?.count == 3, "el modo claro instala los filtros en la vista")
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        func filteredGray(_ value: CGFloat) -> CGFloat {
            var image = CIImage(color: CIColor(red: value, green: value, blue: value)).cropped(to: bounds)
            for originalFilter in view.contentFilters {
                let filter = originalFilter.copy() as! CIFilter
                filter.setValue(image, forKey: kCIInputImageKey)
                image = filter.outputImage!
            }
            let cgImage = CIContext().createCGImage(image, from: bounds)!
            return NSBitmapImageRep(cgImage: cgImage).colorAt(x: 0, y: 0)!.usingColorSpace(.sRGB)!.redComponent
        }
        let darkResult = filteredGray(0.1)
        let lightResult = filteredGray(0.9)
        check(darkResult > 0.8 && lightResult < 0.3,
              "el filtro aclara fondos oscuros y oscurece texto claro: \(darkResult), \(lightResult)")
        check(view.getTerminal() === terminal &&
              terminal.getCharData(col: 0, row: 0)?.attribute == original?.attribute,
              "el filtro conserva el contenido y sus colores originales")
        TerminalTheme.setLight(false, on: view)
        check(view.contentFilters.isEmpty && (view.layer?.filters?.isEmpty ?? true) &&
              view.getTerminal() === terminal &&
              terminal.getCharData(col: 0, row: 0)?.attribute == original?.attribute,
              "volver a oscuro quita el filtro sin reiniciar la terminal")
        print("OK: tema de terminal")
    }
}
