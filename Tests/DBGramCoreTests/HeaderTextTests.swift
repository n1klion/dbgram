import XCTest

@testable import DBGramCore

final class HeaderTextTests: XCTestCase {
    private func rgb(_ hex: Int) -> (Double, Double, Double) {
        (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }

    func testTheSuggestedColorsGetTextThatCanBeRead() {
        let white = [0x3b82f6, 0xef4444, 0xec4899, 0xa855f7, 0x6366f1, 0x64748b]
        let dark = [0x0ea5e9, 0x14b8a6, 0x22c55e, 0x84cc16, 0xeab308, 0xf97316]
        for hex in white {
            let (r, g, b) = rgb(hex)
            XCTAssertFalse(HeaderText.isDark(onRed: r, green: g, blue: b), String(hex, radix: 16))
        }
        for hex in dark {
            let (r, g, b) = rgb(hex)
            XCTAssertTrue(HeaderText.isDark(onRed: r, green: g, blue: b), String(hex, radix: 16))
        }
    }

    func testTheChosenTextAlwaysStandsOut() {
        for hex in stride(from: 0, through: 0xFFFFFF, by: 0x0F0F0F + 0x010101 * 3) {
            let (r, g, b) = rgb(hex)
            let background = HeaderText.luminance(red: r, green: g, blue: b)
            let text = HeaderText.isDark(onRed: r, green: g, blue: b) ? HeaderText.darkLuminance : 1
            XCTAssertGreaterThanOrEqual(HeaderText.contrast(background, text), 3, String(hex, radix: 16))
        }
    }
}
