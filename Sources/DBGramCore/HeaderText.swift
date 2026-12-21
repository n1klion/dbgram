import Foundation

/// The color of a card's title on its header: white where it stands out enough, dark otherwise.
public enum HeaderText {
    /// The dark text, as relative luminance: near black, like the text of the cards.
    public static let darkLuminance = 0.012

    /// The WCAG relative luminance of an sRGB color with components in 0...1.
    public static func luminance(red: Double, green: Double, blue: Double) -> Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    public static func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

    /// White wins while it has the contrast of large bold text (3:1), so most colored headers keep white titles.
    public static func isDark(onRed red: Double, green: Double, blue: Double) -> Bool {
        let background = luminance(red: red, green: green, blue: blue)
        return contrast(background, 1) < 3 && contrast(background, darkLuminance) > contrast(background, 1)
    }
}
