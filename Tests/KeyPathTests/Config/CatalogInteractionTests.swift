import Foundation
@testable import KeyPathAppKit
import KeyPathCore
@testable import KeyPathRulesCore
@preconcurrency import XCTest

/// Types every key each catalog pack changes, through the real engine: the pack
/// alone, then beside every other pack. Beside another pack a key must do the
/// same thing, unless KeyPath tells people the two clash.
final class CatalogInteractionTests: KeyPathTestCase {
    /// One key pressed in the layer its pack puts it on.
    private struct Press: Hashable {
        let keys: [String]
        let layer: RuleCollectionLayer
    }

    /// A pack, with whatever it installs alongside to be usable.
    private struct Pack {
        let name: String
        let collections: [RuleCollection]
        let presses: [Press]
    }

    private static let leader = LeaderKeyPreference(key: "space", targetLayer: .navigation, enabled: true)

    // MARK: - Packs

    private func packs() throws -> [Pack] {
        let catalog = RuleCollectionCatalog().defaultCollections()
        func collection(_ id: UUID, _ configuration: RuleCollectionConfiguration? = nil) throws -> RuleCollection {
            var found = try XCTUnwrap(catalog.first { $0.id == id })
            found.isEnabled = true
            if let configuration { found.configuration = configuration }
            return found
        }
        // System packs install several rule sets with their own settings.
        var packs = try [PackRegistry.launcher, PackRegistry.vallackSystem].map { pack in
            var parts = try pack.managedDefaults.filter { !$0.disableOnInstall }.map {
                try collection($0.collectionID, $0.defaultConfiguration)
            }
            for id in pack.managedCollectionIDs where !pack.managedDefaults.contains(where: { $0.collectionID == id }) {
                try parts.append(collection(id))
            }
            return makePack(pack.name, parts)
        }
        let system = [RuleCollectionIdentifier.launcher, RuleCollectionIdentifier.vallackNavigation]
        // These two start empty, so give them their own presets. Neovim Terminal is a reference card.
        let presets: [UUID: RuleCollectionConfiguration] = [
            RuleCollectionIdentifier.chordGroups: .chordGroups(.benVallackPreset),
            RuleCollectionIdentifier.sequences: .sequences(.defaultPresets)
        ]
        packs += try catalog.filter { !system.contains($0.id) && $0.id != RuleCollectionIdentifier.neovimTerminal }.map {
            try makePack($0.name, [collection($0.id, presets[$0.id])])
        }
        return packs
    }

    private func makePack(_ name: String, _ collections: [RuleCollection]) -> Pack {
        var presses: [Press] = []
        for collection in collections {
            for mapping in KanataConfiguration.effectiveMappings(for: collection) {
                let keys = KanataKeyConverter.chordKeys(in: mapping.input).map(Array.init) ?? [mapping.input]
                let press = Press(keys: keys.map(KanataKeyConverter.convertToKanataKey), layer: collection.targetLayer)
                if !presses.contains(press) { presses.append(press) }
            }
        }
        return Pack(name: name, collections: collections, presses: presses)
    }

    // MARK: - Typing

    /// Keys to hold to reach a layer before typing `keys`, or nil when nothing here opens it.
    private func path(to layer: RuleCollectionLayer, for keys: [String], _ collections: [RuleCollection]) -> [String]? {
        if layer == .base { return [] }
        if layer == Self.leader.targetLayer { return ["spc"] }
        for activator in collections.compactMap(\.momentaryActivator) where activator.targetLayer == layer {
            guard let start = path(to: activator.sourceLayer, for: keys, collections) else { continue }
            return start + [activator.input == "hyper" ? "caps" : KanataKeyConverter.convertToKanataKey(activator.input)]
        }
        for case let .homeRowLayerToggles(config) in collections.map(\.configuration) {
            // Home row toggles answer only to a key typed by the other hand.
            let isLeft = keys.contains { "qwertasdfgzxcvb12345".contains($0) }
            let toggles = config.layerAssignments.filter { $0.value == layer.kanataName && config.enabledKeys.contains($0.key) }
            if let key = toggles.keys.first(where: { "asdf".contains($0) != isLeft }) { return [key] }
        }
        return nil
    }

    /// The engine cannot show what KeyPath itself is asked to do (open an app, move
    /// a window), so each distinct request becomes a character it can show.
    private func visible(_ config: String, _ symbols: inout [String: String]) -> String {
        let pattern = /\(push-msg "([^"]*)"\)/
        return config.replacing(pattern) { match in
            let message = String(match.1)
            if message.hasPrefix("layer:") { return "XX" }
            let symbol = symbols[message] ?? String(UnicodeScalar(0x4E00 + symbols.count)!)
            symbols[message] = symbol
            return "(unicode \(symbol))"
        }
    }

    /// What each press sends when tapped and when held. Every press starts from rest.
    private func type(_ presses: [Press], with collections: [RuleCollection], _ symbols: inout [String: String]) async throws -> [Press: [String]] {
        let config = KanataConfiguration.generateFromCollections(collections, leaderKeyPreference: Self.leader)
        var script: [String] = []
        var windows: [(press: Press, inputs: Int)] = []
        for press in presses {
            guard let path = path(to: press.layer, for: press.keys, collections) else { continue }
            for length in [30, 500] {
                // A home row toggle is given up as a letter if nothing follows soon.
                let opened = path.map { "d:\($0) t:\("fj".contains($0) ? 100 : 300)" }
                let down = press.keys.map { "d:\($0) t:5" }
                let up = press.keys.map { "u:\($0) t:5" }
                script += opened + down + ["t:\(length)"] + up + ["t:50"] + path.reversed().map { "u:\($0) t:20" } + ["t:1500"]
                windows.append((press, 2 * (path.count + press.keys.count)))
            }
        }
        guard !script.isEmpty else { return [:] }
        let path = try simulatorConfig(visible(config, &symbols))
        let simulator = try SimulatorService.forTesting(simulatorPath: SimulatorFixture.requirePath())
        let result: SimulationResult
        do {
            result = try await simulator.simulateRaw(simContent: script.joined(separator: " "), configPath: path)
        } catch {
            XCTFail("The engine refused \(collections.map(\.name)): \(error)")
            return [:]
        }

        var sent: [Press: [String]] = [:]
        var window = -1, remaining = 0
        let events = result.events.drop { if case .input = $0 { false } else { true } }
        for event in events {
            switch event {
            case .input:
                if remaining == 0 {
                    window += 1
                    guard windows.indices.contains(window) else {
                        XCTFail("The engine reported more keys than were typed")
                        return [:]
                    }
                    remaining = windows[window].inputs
                    sent[windows[window].press, default: []].append("|")
                }
                remaining -= 1
            case let .output(_, action, key) where action == .press:
                sent[windows[window].press, default: []].append(key.lowercased())
            case let .unicode(_, char):
                sent[windows[window].press, default: []].append(char)
            default: break
            }
        }
        return sent
    }

    // MARK: - Tests

    /// Every pack beside every other. Holding a key may repeat it faster with
    /// Fast Navigation on, so repeats count once.
    func testEveryPairOfPacksKeepsItsKeys() async throws {
        let packs = try packs()
        var symbols: [String: String] = [:]
        var alone: [[Press: [String]]] = []
        for pack in packs {
            let sent = try await type(pack.presses, with: pack.collections, &symbols)
            XCTAssertEqual(sent.count, pack.presses.count, "\(pack.name) has keys on a layer nothing opens")
            for (press, keys) in sent where keys.allSatisfy({ $0 == "|" }) {
                XCTFail("\(pack.name): \(press.keys) on \(press.layer.kanataName) does nothing")
            }
            alone.append(sent)
        }
        for (first, pack) in packs.enumerated() {
            for other in packs where other.name != pack.name {
                let ids = Set(pack.collections.map(\.id))
                // Packs built from the same rule sets are never on together.
                guard ids.isDisjoint(with: other.collections.map(\.id)) else { continue }
                let together = pack.collections + other.collections
                guard AdmissionEngine.mappingConflicts(in: together, leaderKey: Self.leader).isEmpty else { continue }
                let sent = try await type(pack.presses, with: together, &symbols)
                expect(sent, toMatch: alone[first], "\(pack.name) beside \(other.name)")
            }
        }
    }

    /// Most of the catalog on at once, as someone who likes KeyPath would have it.
    func testEverydaySetupKeepsEveryKey() async throws {
        let names = [
            "Quick Launcher", "Vim - Apple Keyboard Shortcuts", "Mission Control", "Window Snapping", "Backup Caps Lock",
            "Delete Enhancement", "Home Row Mods", "Numpad", "Symbol", "Function", "Fast Navigation", "macOS Function Keys"
        ]
        let packs = try packs().filter { names.contains($0.name) }
        XCTAssertEqual(packs.count, names.count)
        let everything = packs.flatMap(\.collections)
        XCTAssertEqual(AdmissionEngine.mappingConflicts(in: everything, leaderKey: Self.leader).map(\.inputKey), [])
        var symbols: [String: String] = [:]
        for pack in packs {
            let alone = try await type(pack.presses, with: pack.collections, &symbols)
            let together = try await type(pack.presses, with: everything, &symbols)
            expect(together, toMatch: alone, "\(pack.name) in the everyday setup")
        }
    }

    private func expect(_ sent: [Press: [String]], toMatch alone: [Press: [String]], _ context: String) {
        for (press, keys) in alone where sent[press].map(withoutRepeats) != withoutRepeats(keys) {
            XCTFail("\(context): \(press.keys) on \(press.layer.kanataName) sent \(sent[press] ?? []), not \(keys)")
        }
    }

    private func withoutRepeats(_ keys: [String]) -> [String] {
        keys.enumerated().filter { $0.offset == 0 || keys[$0.offset - 1] != $0.element }.map(\.element)
    }
}
