import Foundation
@preconcurrency import XCTest

final class OverlayMapperLifecycleLintTests: XCTestCase {
    func testOverlayMapperLifecycleLivesInDedicatedExtension() throws {
        let lifecycleFile = LintScanner.path("Sources/KeyPathAppKit/UI/Overlay/OverlayMapperSection+Lifecycle.swift")
        let contents = try String(contentsOf: lifecycleFile, encoding: .utf8)

        XCTAssertTrue(
            contents.contains("extension OverlayMapperSection"),
            "Overlay mapper lifecycle wiring should live in the dedicated lifecycle extension."
        )
        XCTAssertTrue(
            contents.contains("var bodyView: some View"),
            "Overlay mapper body/lifecycle composition should stay outside the large rendering file."
        )
        XCTAssertTrue(
            contents.contains("handleDrawerKeySelection"),
            "Drawer notification handling should remain extracted from the visual layout file."
        )
    }

    func testOverlayMapperRenderingFileDoesNotRegainLifecycleWiring() throws {
        try LintScanner.assertNone(
            [
                #"NotificationCenter\.default\.publisher"#,
                #"onChange\(of:\s*viewModel\.isRecording"#,
                #""Clear Mapping""#,
            ],
            in: ["Sources/KeyPathAppKit/UI/Overlay/OverlayMapperSection.swift"],
            planted: [
                ".onReceive(NotificationCenter.default.publisher(for: .mapperDrawerKeySelected)) { _ in }",
                ".onChange(of: viewModel.isRecordingInput) { _, _ in }",
                "Button(\"Clear Mapping\") {}",
            ],
            "OverlayMapperSection.swift draws. Events belong in OverlayMapperSection+Lifecycle.swift."
        )
    }
}
