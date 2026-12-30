import AppKit
import CoreImage
import SwiftTerm

enum TerminalTheme {
    static func apply(to view: TerminalView) {
        view.nativeBackgroundColor = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
        view.nativeForegroundColor = .white
        view.layer?.backgroundColor = view.nativeBackgroundColor.cgColor
    }

    static func setLight(_ light: Bool, on view: TerminalView) {
        guard light else {
            view.contentFilters = []
            return
        }
        let invert = CIFilter(name: "CIColorInvert")!
        let hue = CIFilter(name: "CIHueAdjust")!
        hue.setValue(Double.pi, forKey: kCIInputAngleKey)
        let gamma = CIFilter(name: "CIGammaAdjust")!
        gamma.setValue(2.2, forKey: "inputPower")
        view.contentFilters = [invert, hue, gamma]
    }
}
