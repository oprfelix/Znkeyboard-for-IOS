#if canImport(UIKit)
import UIKit

/// The colours the app and the keyboard share: charcoal, warm greys and one champagne accent.
/// The accent marks the main action, the chosen item and the first candidate, nothing else;
/// deleting stays red, warnings orange and done green.
public enum Palette {
    /// Bronze on light, champagne on dark: each readable as text on the surfaces of its appearance.
    public static let accent = dynamic(light: 0x7A5A28, dark: 0xD0B183)
    /// The fill of a main button and the return key: charcoal on light, where a bronze that large
    /// looks muddy, and champagne on dark.
    public static let solid = dynamic(light: 0x1C1C1E, dark: 0xD0B183)
    /// Text and icons on [solid].
    public static let onSolid = dynamic(light: 0xE8D3AB, dark: 0x1C1C1E)
    /// A [solid] held down.
    public static let solidPressed = dynamic(light: 0x48464A, dark: 0xA98D62)
    /// A quiet surface for accent-coloured text and icons. Opaque, so a shadow falls on what is under it.
    public static let accentTint = dynamic(light: 0xF1E9DA, dark: 0x3D3528)
    /// The layer under [accentTint] where the two overlap.
    public static let accentTintUnder = dynamic(light: 0xE6DCC9, dark: 0x2E2820)
    /// The app's pages, behind the cards.
    public static let page = dynamic(light: 0xF4F2EE, dark: 0x0F0F10)
    /// A card on a page, the same as the system's grouped rows.
    public static let card = dynamic(light: 0xFFFFFF, dark: 0x1C1C1E)
    public static let key = dynamic(light: 0xFFFFFF, dark: 0x3C3B3A)
    public static let keyPressed = dynamic(light: 0xB7B3AC, dark: 0x232221)

    private static func dynamic(light: UInt32, dark: UInt32) -> UIColor {
        let light = color(light), dark = color(dark)
        return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }

    private static func color(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
#endif
