import Foundation
@testable import KeyPathAppKit
import Testing

struct KarabinerProfileSelectionTests {
    private let first = Data(#"{"profiles":[{"name":"A"},{"name":"B","selected":true}]}"#.utf8)

    @Test func preservesExplicitChoiceForUnchangedInput() throws {
        var selection = KarabinerProfileSelection()
        #expect(try selection.refresh(first))
        #expect(selection.index == 1)
        selection.index = 0
        #expect(try !selection.refresh(first))
        #expect(selection.index == 0)
    }

    @Test func sameSizeReplacementInvalidatesChoice() throws {
        var selection = KarabinerProfileSelection()
        _ = try selection.refresh(first)
        selection.index = 0
        let next = Data(#"{"profiles":[{"name":"C"},{"name":"D","selected":true}]}"#.utf8)
        #expect(try selection.refresh(next))
        #expect(selection.index == 1)
        #expect(selection.profiles.last?.name == "D")
    }

    @Test func replacementWithOneProfileRequiresReviewOnce() throws {
        var selection = KarabinerProfileSelection()
        _ = try selection.refresh(first)
        let next = Data(#"{"profiles":[{"name":"Only"}]}"#.utf8)
        #expect(try selection.refresh(next))
        #expect(selection.index == 0)
        #expect(try !selection.refresh(next))
    }

    @Test func changedMappingWithSameProfileNeedsReview() throws {
        var selection = KarabinerProfileSelection()
        let source = #"{"profiles":[{"name":"Only","simple_modifications":[{"from":{"key_code":"a"},"to":[{"key_code":"b"}]}]}]}"#
        #expect(try !selection.refresh(Data(source.utf8)))
        let updated = source.replacingOccurrences(of: #""b""#, with: #""c""#)
        #expect(try selection.refresh(Data(updated.utf8)))
    }

    @Test func invalidReplacementClearsPicker() throws {
        var selection = KarabinerProfileSelection()
        _ = try selection.refresh(first)
        #expect(throws: (any Error).self) { try selection.refresh(Data()) }
        #expect(selection.index == nil)
        #expect(selection.profiles.isEmpty)
        #expect(try selection.refresh(first))
        #expect(selection.index == 1)
        #expect(selection.profiles.map(\.name) == ["A", "B"])
    }
}
