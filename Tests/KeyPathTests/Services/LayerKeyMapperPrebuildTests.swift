@testable import KeyPathAppKit
@testable import KeyPathCore
import KeyPathRulesCore
@preconcurrency import XCTest

final class LayerKeyMapperPrebuildTests: XCTestCase {
    /// These tests exercise the simulator-disabled fallback path. The flag is
    /// injected per-instance instead of flipping the UserDefaults-backed global
    /// FeatureFlags value, which leaked into other test classes running in the
    /// same process and caused the #896 flake in RemapEndToEndTests.
    private func makeMapper() -> LayerKeyMapper {
        LayerKeyMapper(simulatorEnabled: { false })
    }

    // MARK: - Cache Key Format

    func testPrebuildStoresCompositeKeysMatchingGetMapping() async throws {
        let mapper = makeMapper()
        let configPath = try createTempConfig("(defcfg)(defsrc)(deflayer base)")

        await mapper.prebuildAllLayers(
            ["nav", "launcher"],
            configPath: configPath,
            layout: .macBookUS
        )

        let cacheKeys = await mapper.cache.keys.sorted()

        XCTAssertTrue(cacheKeys.contains(LayerKeyMapper.cacheKey(layer: "nav", suffix: "default")), "Should store nav|default")
        XCTAssertTrue(cacheKeys.contains(LayerKeyMapper.cacheKey(layer: "nav", suffix: "neovim-scope-approved")), "Should store nav|neovim-scope-approved")
        XCTAssertTrue(cacheKeys.contains(LayerKeyMapper.cacheKey(layer: "nav", suffix: "neovim-scope-fallback")), "Should store nav|neovim-scope-fallback")
        XCTAssertTrue(cacheKeys.contains(LayerKeyMapper.cacheKey(layer: "launcher", suffix: "default")), "Should store launcher|default")
        XCTAssertTrue(cacheKeys.contains(LayerKeyMapper.cacheKey(layer: "launcher", suffix: "neovim-scope-approved")), "Should store launcher|neovim-scope-approved")
        XCTAssertTrue(cacheKeys.contains(LayerKeyMapper.cacheKey(layer: "launcher", suffix: "neovim-scope-fallback")), "Should store launcher|neovim-scope-fallback")

        for key in cacheKeys {
            XCTAssertTrue(key.contains("|"), "Cache key '\(key)' must use composite format (layer|suffix)")
        }
    }

    func testPrebuildCacheHitsOnGetMapping() async throws {
        let mapper = makeMapper()
        let configPath = try createTempConfig("(defcfg)(defsrc)(deflayer base)")

        await mapper.prebuildAllLayers(
            ["nav"],
            configPath: configPath,
            layout: .macBookUS
        )

        let prebuiltCount = await mapper.cache.count

        let (mapping, _) = try await mapper.getMapping(
            for: "nav",
            configPath: configPath,
            layout: .macBookUS,
            cacheKeySuffix: "neovim-scope-fallback"
        )

        let postGetCount = await mapper.cache.count
        XCTAssertEqual(prebuiltCount, postGetCount, "getMapping should hit cache, not add a new entry")
        XCTAssertFalse(mapping.isEmpty, "Mapping should contain fallback keys")
    }

    func testPrebuildNormalizesLayerNamesToLowercase() async throws {
        let mapper = makeMapper()
        let configPath = try createTempConfig("(defcfg)(defsrc)(deflayer base)")

        await mapper.prebuildAllLayers(
            ["Nav", "LAUNCHER"],
            configPath: configPath,
            layout: .macBookUS
        )

        let cacheKeys = await mapper.cache.keys.sorted()
        XCTAssertTrue(cacheKeys.contains(LayerKeyMapper.cacheKey(layer: "nav", suffix: "neovim-scope-fallback")))
        XCTAssertTrue(cacheKeys.contains(LayerKeyMapper.cacheKey(layer: "launcher", suffix: "neovim-scope-fallback")))
        XCTAssertFalse(cacheKeys.contains { $0.hasPrefix("Nav|") || $0.hasPrefix("LAUNCHER|") },
                       "Keys should be lowercased")
    }

    // MARK: - Running Out of Open Files

    /// Drawing a layer starts one simulator per key. Unlimited, a few rule changes
    /// in a row used up the app's open files and remapping stopped.
    func testOnlyAFewSimulatorsRunAndAReplacedBuildStops() async throws {
        let config = try createTempConfig("(defcfg)(defsrc)(deflayer base)")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Notes how many copies of itself are running each time it starts.
        let simulator = folder.appendingPathComponent("simulator")
        try """
        #!/bin/sh
        mkdir "\(folder.path)/run.$$"
        ls -d "\(folder.path)"/run.* | wc -l >> "\(folder.path)/counts"
        sleep 0.03
        rmdir "\(folder.path)/run.$$"
        echo '{"events":[],"finalLayer":"base","duration_ms":0}'
        """.write(to: simulator, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: simulator.path)
        func counts() -> [Int] {
            ((try? String(contentsOf: folder.appendingPathComponent("counts"), encoding: .utf8)) ?? "")
                .split(separator: "\n").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        }
        let service = SimulatorService.forTesting(simulatorPath: simulator.path, slots: SimulatorSlots(limit: 4))
        let mapper = LayerKeyMapper(simulatorService: service, simulatorEnabled: { true })

        let (mapping, _) = try await mapper.getMapping(for: "base", configPath: config, layout: .macBookUS)
        let whole = counts()
        XCTAssertGreaterThan(whole.count, 50, "Every key is simulated")
        XCTAssertLessThanOrEqual(whole.max() ?? 0, 4)
        XCTAssertFalse(mapping.isEmpty)

        await mapper.invalidateCache()
        let replaced = Task { try await mapper.getMapping(for: "base", configPath: config, layout: .macBookUS) }
        while counts().count == whole.count {
            await Task.yield()
        }
        replaced.cancel()
        let result = await replaced.result
        XCTAssertThrowsError(try result.get(), "A half-drawn layer must not be shown") { XCTAssertTrue($0 is CancellationError) }
        XCTAssertLessThan(counts().count, whole.count * 2, "The rest of a replaced build is dropped")

        // Dropped work gave its place back.
        _ = try await service.simulateRaw(simContent: "d:a", configPath: config)
    }

    // MARK: - Neovim Scope Variants

    func testPrebuildSkipsApprovedVariantWhenNoNeovimCollection() async throws {
        let mapper = makeMapper()
        let configPath = try createTempConfig("(defcfg)(defsrc)(deflayer base)")

        await mapper.prebuildAllLayers(
            ["nav"],
            configPath: configPath,
            layout: .macBookUS,
            allEnabledCollections: []
        )

        let cacheKeys = await mapper.cache.keys.sorted()
        XCTAssertTrue(cacheKeys.contains(LayerKeyMapper.cacheKey(layer: "nav", suffix: "neovim-scope-fallback")),
                      "Fallback variant should always be built")
        XCTAssertTrue(cacheKeys.contains(LayerKeyMapper.cacheKey(layer: "nav", suffix: "default")),
                      "Default variant should always be built")
        // Without neovim collection, approved variant is still built in fallback mode
        // (simulator disabled uses same fallback mapping for all variants)
    }

    // MARK: - Cache Invalidation

    func testInvalidateCacheClearsPrebuiltEntries() async throws {
        let mapper = makeMapper()
        let configPath = try createTempConfig("(defcfg)(defsrc)(deflayer base)")

        await mapper.prebuildAllLayers(
            ["nav"],
            configPath: configPath,
            layout: .macBookUS
        )

        let countBefore = await mapper.cache.count
        XCTAssertGreaterThan(countBefore, 0)

        await mapper.invalidateCache()

        let countAfter = await mapper.cache.count
        XCTAssertEqual(countAfter, 0, "invalidateCache should clear all prebuilt entries")
    }

    // MARK: - Helpers

    private func createTempConfig(_ content: String) throws -> String {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let configPath = tempDir.appendingPathComponent("test-prebuild-\(UUID().uuidString).kbd").path
        try content.write(toFile: configPath, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: configPath) }
        return configPath
    }
}
