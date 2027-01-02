@testable import KeyPathAppKit
import KeyPathRulesCore
import XCTest

/// The import sheet kept what it had fetched when the address or file changed, so it could save one
/// keyboard under another's name. Cancel closed the sheet and left the import running.
@MainActor
final class QMKImportTests: XCTestCase {
    /// Answers each request only when told to, and does not notice that it was cancelled.
    @MainActor
    private final class Source {
        private(set) var asked: [String] = []
        private var waiting: [CheckedContinuation<Void, Never>] = []
        var waits = false

        func wait(_ name: String) async {
            asked.append(name)
            guard waits else { return }
            await withCheckedContinuation { waiting.append($0) }
        }

        /// Gives the import its turns until it asks. Fails, rather than waits for ever, if it never does.
        func untilAsked(file: StaticString = #filePath, line: UInt = #line) async {
            for _ in 0 ..< 10000 where waiting.isEmpty {
                await Task.yield()
            }
            XCTAssertFalse(waiting.isEmpty, "The import never asked.", file: file, line: line)
        }

        func answer() {
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    private var preferences: IsolatedPreferenceDefaults!
    private var service: QMKImportService!
    private var source: Source!
    private var saved: [String] = []

    private let first = "https://raw.githubusercontent.com/first/info.json"
    private let second = "https://raw.githubusercontent.com/second/info.json"

    override func setUp() async throws {
        preferences = try IsolatedPreferenceDefaults()
        service = QMKImportService(userDefaults: UserDefaults(suiteName: preferences.suiteName)!)
        source = Source()
    }

    override func tearDown() async throws {
        source = nil
        service = nil
        preferences = nil
    }

    /// A keyboard whose one variant is named for where it came from.
    private func json(_ name: String) -> Data {
        Data("""
        {"id": "\(name)", "name": "\(name)", "layouts": {"LAYOUT_\(name)": {"layout": [
          {"row": 0, "col": 0, "x": 0, "y": 0}, {"row": 0, "col": 1, "x": 1, "y": 0}]}}}
        """.utf8)
    }

    private func makeImport() -> QMKImport {
        let source = source!
        let model = QMKImport(access: .init(
            read: { [self] url in
                let name = url.isFileURL ? url.lastPathComponent : url.pathComponents[1]
                await source.wait(name)
                return json(name)
            },
            keymap: { path in
                await source.wait("keymap \(path)")
                return nil
            },
            service: service
        ))
        model.layoutName = "Mine"
        return model
    }

    private func run(_ model: QMKImport) async {
        model.run { id, _ in self.saved.append(id) }
        await model.finishWork()
    }

    private func stored() -> [StoredLayout] {
        CustomLayoutStore.load(from: preferences.defaults).layouts
    }

    func testItImportsTheSourceShownWithOneFetch() async {
        let model = makeImport()
        model.urlString = first
        await run(model)
        XCTAssertEqual(model.availableVariants, ["LAYOUT_first"])
        XCTAssertEqual(stored().count, 0, "The variant comes first.")
        await run(model)
        XCTAssertEqual(source.asked, ["first"])
        XCTAssertEqual(stored().map(\.layoutJSON), [json("first")])
        XCTAssertEqual(saved.count, 1)
        XCTAssertFalse(model.isLoading)
    }

    func testAnotherAddressStartsAgain() async {
        let model = makeImport()
        model.urlString = first
        await run(model)
        model.urlString = second
        XCTAssertEqual(model.availableVariants, [])
        XCTAssertNil(model.selectedVariant)
        await run(model)
        XCTAssertEqual(model.selectedVariant, "LAYOUT_second")
        await run(model)
        XCTAssertEqual(stored().map(\.layoutJSON), [json("second")])
        XCTAssertEqual(stored().map(\.sourceURL), [second])
        XCTAssertEqual(stored().map(\.layoutVariant), ["LAYOUT_second"])
    }

    func testAnotherFileOrAFileInsteadStartsAgain() async {
        let model = makeImport()
        model.urlString = first
        await run(model)
        model.method = .file
        XCTAssertEqual(model.availableVariants, [])
        model.fileURL = URL(fileURLWithPath: "/one")
        await model.finishWork()
        XCTAssertEqual(model.availableVariants, ["LAYOUT_one"])
        model.fileURL = URL(fileURLWithPath: "/two")
        await model.finishWork()
        XCTAssertEqual(model.selectedVariant, "LAYOUT_two")
        await run(model)
        XCTAssertEqual(stored().map(\.layoutJSON), [json("two")])
        XCTAssertEqual(stored().map(\.sourceURL), [nil])
    }

    /// The old source answers after the new one was chosen.
    func testALateAnswerFromTheOldSourceIsIgnored() async {
        let model = makeImport()
        source.waits = true
        model.urlString = first
        model.run { _, _ in XCTFail("Nothing was imported.") }
        await source.untilAsked()
        model.urlString = second
        XCTAssertFalse(model.isLoading)
        source.waits = false
        source.answer()
        await run(model)
        XCTAssertEqual(model.availableVariants, ["LAYOUT_second"])
        XCTAssertNil(model.errorMessage)
        await run(model)
        XCTAssertEqual(stored().map(\.layoutJSON), [json("second")])
    }

    func testCancelSavesNothing() async {
        let model = makeImport()
        let keyboard = "https://raw.githubusercontent.com/first/keyboards/board/info.json"
        model.urlString = keyboard
        await run(model)
        source.waits = true
        model.run { _, _ in XCTFail("It was cancelled.") }
        await source.untilAsked()
        XCTAssertEqual(source.asked.last, "keymap board")
        model.cancel()
        XCTAssertFalse(model.isLoading)
        source.answer()
        await model.finishWork()
        XCTAssertEqual(stored().count, 0)
        XCTAssertNil(model.errorMessage)
    }

    func testAnAddressCannotReadAFile() async {
        let model = makeImport()
        model.urlString = "file:///one"
        await run(model)
        XCTAssertEqual(source.asked, [])
        XCTAssertNotNil(model.errorMessage)
    }

    func testAVariantsKeyboardTypeGoesWithItsSource() async {
        let model = makeImport()
        model.keyMappingType = .ansi
        model.urlString = first
        await run(model)
        model.selectedVariant = "LAYOUT_iso"
        XCTAssertEqual(model.keyMappingType, .iso)
        model.urlString = second
        XCTAssertEqual(model.keyMappingType, .ansi)
    }
}
