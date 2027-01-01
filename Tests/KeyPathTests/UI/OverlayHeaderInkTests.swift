import AppKit
@testable import KeyPathAppKit
import SwiftUI
import XCTest

final class OverlayHeaderInkTests: XCTestCase {
    /// The header's glass is near-white over a white window in light mode, and
    /// near-black over a black one in dark mode.
    func testLabelsAreReadableOnTheHeadersGlass() throws {
        for (isDark, glass) in [(false, 0.9), (true, 0.1)] {
            let pill = try over(OverlayHeaderInk.pill(isDark: isDark), glass)
            let label = try over(OverlayHeaderInk.label(isDark: isDark), pill)
            XCTAssertGreaterThan(contrast(label, pill), 4.5, "dark mode: \(isDark)")
        }
    }

    private func over(_ color: Color, _ backdrop: Double) throws -> Double {
        let ink = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB))
        return ink.redComponent * ink.alphaComponent + backdrop * (1 - ink.alphaComponent)
    }

    private func contrast(_ a: Double, _ b: Double) -> Double {
        func luminance(_ v: Double) -> Double {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
