import Darwin
import Foundation
import KeyPathCore

package extension RuleBook {
    /// A global save consumes both app files but owns neither. Recheck the
    /// pair without ever including them in that transaction's rollback set.
    struct AppSources: Sendable, Equatable {
        private let directory: URL
        private let keymaps: Data?
        private let include: Data?

        package init(directory: URL) throws {
            self.directory = directory
            keymaps = try Revision.read(directory.appendingPathComponent("AppKeymaps.json"))
            include = try Revision.read(directory.appendingPathComponent("keypath-apps.kbd"))
        }

        func requireCurrent() throws {
            guard try self == Self(directory: directory) else {
                throw KeyPathError.configuration(.validationFailed(errors: ["App-specific rules changed during save. Retry with the current rules."]))
            }
        }
    }

    /// Absence is part of a revision. In particular, an app include or a new
    /// pack can appear between a preview and a request to apply it.
    struct Revision: Sendable {
        let directory: URL
        private let preferences: RecoverableRuleWrite.PreferenceDefaults?
        private let layoutID: String
        private var leader: Data?
        private let shortcuts: ShortcutListGenerationInput?
        private var files: [String: Data] = [:]
        static let fingerprint = "keypath-config.fingerprint"

        package init(directory: URL, preferences: RecoverableRuleWrite.PreferenceDefaults? = nil) throws {
            self.directory = directory
            self.preferences = preferences
            layoutID = LayoutPreferences.selectedID(in: preferences?.value)
            leader = preferences?.value.data(forKey: RecoverableRuleWrite.PreferenceRole.leader.key)
            shortcuts = preferences.map { ShortcutListGenerationInput(persistedIn: $0.value) }
            for name in ["CustomRules.json", "RuleCollections.json", "AppKeymaps.json", "keypath.kbd",
                         "keypath-apps.kbd", "DeviceSelection.json", "keypath-device-targeting.manifest",
                         "installed-packs.json", Self.fingerprint]
            {
                files[name] = try Self.read(directory.appendingPathComponent(name))
            }
        }

        fileprivate static func read(_ url: URL) throws -> Data? {
            do { return try Data(contentsOf: url) }
            catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return nil }
        }

        /// A legacy source edit may invalidate the only reproducible rendering.
        /// Capture its proof before the edit, install it only with a real save.
        func collectionWrite(for collections: [RuleCollection]) async throws -> CollectionWrite {
            try requireCommitted()
            let store = CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json"))
            let rules = try await store.loadForMutation()
            let apps = try await AppKeymapStore(fileURL: directory.appendingPathComponent("AppKeymaps.json")).loadForMutation()
            guard files["keypath.kbd"] != nil else { return CollectionWrite(revision: self, bytes: nil, customRules: rules, apps: apps, prior: collections) }
            let service = await ConfigurationService(configDirectory: directory.path)
            let current = LeaderKeyPreference(persistedData: leader)
            let inputs = CollectionInputs(collections, current: current)
            let prior = try? await service.generateConfiguration(
                ruleCollections: inputs.collections, customRules: rules,
                leaderKeyPreference: inputs.reconciled ?? current, preferenceDefaults: preferences?.value
            )
            try await service.verifyCLIEditSource(expected: prior?.content, revision: self)
            return await CollectionWrite(revision: self, bytes: service.verifiedLegacyFingerprint, customRules: rules, apps: apps, prior: collections)
        }

        package struct CollectionWrite: Sendable {
            let revision: Revision
            fileprivate let bytes: Data?

            fileprivate let customRules: [CustomRule]

            fileprivate let apps: [AppKeymap]
            fileprivate let prior: [RuleCollection]

            /// A pure subtraction cannot add another owner. Offline deletion
            /// and disabling can repair independent conflicts one at a time.
            /// Applying the result still validates the complete configuration.
            private func isSubtraction(_ rows: [RuleCollection]) -> Bool {
                let active = prior.filter(\.isEnabled)
                let remaining = rows.filter(\.isEnabled)
                guard remaining.count < active.count, rows.count <= prior.count else { return false }
                var pending = prior[...]
                for row in rows {
                    guard let index = pending.firstIndex(where: { $0.id == row.id }) else { return false }
                    var old = pending[index]
                    if !row.isEnabled { old.isEnabled = false }
                    guard old == row else { return false }
                    pending = pending.suffix(from: pending.index(after: index))
                }
                return true
            }

            func validate(_ replacement: Data, using store: isolated RuleCollectionStore, incomingApps: [AppKeymap] = []) throws {
                try revision.requireCommitted()
                // A collection import or toggle can take a key away from a
                // custom rule too. Admit the decoded file before publishing it.
                let decoded = try store.decodedCandidate(replacement)
                if incomingApps.isEmpty, isSubtraction(decoded) { return }
                var projected = apps
                try AppKeymapStore.importKarabinerKeymaps(incomingApps, into: &projected)
                // Mixed imports must be possible in their actual write order.
                // An app alias cannot take a slot that only the next save frees.
                if !incomingApps.isEmpty {
                    let initial = Owners(collections: prior, currentLeader: LeaderKeyPreference(persistedData: revision.leader), apps: projected)
                    try initial.validateNewAppClaims(previous: apps, rules: customRules)
                }
                let owners = Owners(collections: decoded, currentLeader: LeaderKeyPreference(persistedData: revision.leader), apps: projected)
                let all = customRules.asRuleCollections() + owners.collections
                // App aliases occupy base slots like any other mapping. Include them
                // in admission so leader keys and momentary activators participate.
                let conflicts = AdmissionEngine.mappingConflicts(in: all + owners.appClaims(), leaderKey: owners.leader)
                for collection in owners.collections where collection.isEnabled {
                    for mapping in KanataConfiguration.effectiveMappings(for: collection) {
                        try RuleBook.validateOutput(mapping)
                    }
                }
                guard conflicts.isEmpty else { throw KeyPathError.configuration(.mappingConflicts(conflicts: conflicts)) }
                try KanataConfiguration.validateSequences(all, leader: owners.leader, appSpecificKeys: owners.appKeys)
            }

            /// Validate the decoded candidate and the projected include together.
            /// Generation is asynchronous, so recheck the sources afterwards.
            func validateImport(_ decoded: [RuleCollection], incomingApps: [AppKeymap]) async throws {
                var projected = apps
                try AppKeymapStore.importKarabinerKeymaps(incomingApps, into: &projected)
                let owners = Owners(collections: decoded, currentLeader: LeaderKeyPreference(persistedData: revision.leader), apps: projected)
                let directory = revision.directory
                let service = await ConfigurationService(configDirectory: directory.path,
                                                         ruleCollectionStore: RuleCollectionStore(fileURL: directory.appendingPathComponent("RuleCollections.json")),
                                                         customRulesStore: CustomRulesStore(fileURL: directory.appendingPathComponent("CustomRules.json")))
                var include: Data?
                if !incomingApps.isEmpty {
                    let (_, content) = try await service.checkedAppChange(previous: apps, keymaps: projected,
                                                                          preferenceDefaults: revision.preferences?.value ?? RecoverableRuleWrite.PreferenceDefaults.canonical)
                    include = Data(content.utf8)
                }
                let generated = try await service.generateConfiguration(ruleCollections: owners.collections, customRules: customRules,
                                                                        appSpecificKeys: ConfigurationService.appAliasKeys(projected), leaderKeyPreference: owners.leader,
                                                                        preferenceDefaults: revision.preferences?.value)
                try await ConfigurationService.validatePreview(generated.content, directory: revision.directory, projectedInclude: include)
                try revision.requireCommitted()
            }

            func write(_ replacement: Data, using store: isolated RuleCollectionStore, to fileURL: URL, fileManager: FileManager, willPublish: (@Sendable () throws -> Void)?) throws -> Revision {
                guard fileURL.lastPathComponent == "RuleCollections.json" else { throw CocoaError(.fileWriteInvalidFileName) }
                try validate(replacement, using: store)
                return try revision.commit(replacement, to: fileURL, legacy: bytes, fileManager: fileManager, willPublish: willPublish)
            }
        }

        static func commitCustom(_ candidate: RulesFacade.CheckedEdit, to fileURL: URL, fileManager: FileManager,
                                 willPublish: (@Sendable () throws -> Void)?, willRollback: (@Sendable () -> Void)?) throws -> Self
        {
            guard fileURL.lastPathComponent == "CustomRules.json" else { throw CocoaError(.fileWriteInvalidFileName) }
            guard let replacement = candidate.replacement else { return candidate.sources }
            return try candidate.sources.commit(replacement, to: fileURL, legacy: candidate.legacyFingerprint, fileManager: fileManager,
                                                willPublish: willPublish, willRollback: willRollback)
        }

        private func commit(_ replacement: Data, to fileURL: URL, legacy: Data?, fileManager: FileManager,
                            willPublish: (@Sendable () throws -> Void)?, willRollback: (@Sendable () -> Void)? = nil) throws -> Self
        {
            guard fileURL.deletingLastPathComponent().path == directory.path else { throw CocoaError(.fileWriteInvalidFileName) }
            try requireCommitted()
            let name = fileURL.lastPathComponent
            var expected = self
            expected.files[name] = replacement
            if let legacy { expected.files[Self.fingerprint] = legacy }
            try withFingerprint(legacy) {
                try Self.publish(replacement, replacing: files[name], to: fileURL, fileManager: fileManager,
                                 willPublish: willPublish, willRollback: willRollback,
                                 stage: { try $0.write(to: $1, options: .withoutOverwriting) })
                {
                    try RulesFacade.requireCommittedRules(in: expected.directory)
                    try expected.requireCurrent()
                }
            }
            return expected
        }

        func withFingerprint(_ bytes: Data?, beforeWithdrawal: (() throws -> Void)? = nil, _ publish: () throws -> Void) throws {
            let url = directory.appendingPathComponent(Self.fingerprint)
            try bytes?.write(to: url, options: .withoutOverwriting)
            do {
                try publish()
            } catch let recovery as RuleSaveRecoveryError {
                // Publication may have succeeded. Keep its proof for recovery.
                throw recovery
            } catch {
                if let bytes, (try? Data(contentsOf: url)) == bytes {
                    try beforeWithdrawal?()
                    let staged = directory.appendingPathComponent(".proof-\(UUID().uuidString)")
                    if try Self.withdrawCreated(bytes, from: url, to: staged) {
                        try FileManager.default.removeItem(at: staged)
                    }
                }
                throw error
            }
        }

        package func requireCommitted() throws {
            try RulesFacade.requireCommittedRules(in: directory)
            try requireCurrent()
        }

        func requireCurrent() throws {
            let current = try Self(directory: directory, preferences: preferences)
            guard layoutID == current.layoutID, files == current.files, leader == current.leader, shortcuts == current.shortcuts else {
                throw KeyPathError.configuration(.validationFailed(errors: ["Configuration changed during validation. Retry with the current rules."]))
            }
        }

        /// Derive the exact expected result. Re-reading after the write could
        /// bless an unrelated edit made while the writer was suspended.
        func staging(config: Data, changes: [RecoverableRuleWrite.PreferenceChange]) throws -> Self {
            var staged = self
            staged.files["keypath.kbd"] = config
            if let change = changes.first(where: { $0.role == .leader }) {
                staged.leader = try PropertyListDecoder().decode(Data.self, from: change.after)
            }
            return staged
        }

        func stagingAppFiles(_ contents: [String: Data]) -> Self {
            var expected = self
            expected.files["keypath.kbd"] = contents["config"]
            expected.files["keypath-apps.kbd"] = contents["appInclude"]
            expected.files["AppKeymaps.json"] = contents["appKeymaps"]
            expected.files["keypath-device-targeting.manifest"] = contents["deviceTargetingManifest"]
            return expected
        }

        func published(fingerprint: Data) -> Self {
            var published = self
            published.files[Self.fingerprint] = fingerprint
            return published
        }

        /// The operation lock serializes KeyPath writers. An external editor
        /// can still save between the last read and rename. Exclusive creation
        /// protects a new file. An exchange retains the actual displaced bytes
        /// until we can verify them and, if needed, put them back.
        static func publish(_ replacement: Data, replacing original: Data?,
                            to fileURL: URL, fileManager: FileManager, willPublish: (@Sendable () throws -> Void)?,
                            willRollback: (@Sendable () -> Void)? = nil,
                            stage: (Data, URL) throws -> Void, verify: () throws -> Void) throws
        {
            let staged = fileURL.deletingLastPathComponent().appendingPathComponent(".\(fileURL.deletingPathExtension().lastPathComponent).\(UUID().uuidString)")
            try stage(replacement, staged)
            var discard = true
            defer { if discard { try? fileManager.removeItem(at: staged) } }
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
            try willPublish?()
            let flags = UInt32(original == nil ? RENAME_EXCL : RENAME_SWAP)
            guard renamex_np(staged.path, fileURL.path, flags) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: fileURL.path])
            }
            // Keep the displaced file until all owners and the generated inputs
            // have been checked at publication, even for a save without --apply.
            discard = false
            do {
                func requireUnchangedOriginal() throws {
                    if let original, Self.regularContents(of: staged) != original {
                        throw EnsureValidationError(message: "\(fileURL.lastPathComponent) changed during save. Retry with the current rules.")
                    }
                }
                try requireUnchangedOriginal()
                try verify()
                // An editor may still hold the displaced inode open during verification.
                try requireUnchangedOriginal()
                discard = original != nil
            } catch {
                willRollback?()
                // Never unlink a contested destination. Move our bytes back to
                // the temporary path and verify what moved before discarding it.
                if original == nil {
                    guard try Self.withdrawCreated(replacement, from: fileURL, to: staged) else { throw error }
                } else {
                    guard Self.regularContents(of: fileURL) == replacement,
                          renamex_np(fileURL.path, staged.path, flags) == 0
                    else {
                        throw RuleSaveRecoveryError(message: "Concurrent saves prevented rollback. Review \(fileURL.lastPathComponent) and any preserved file at \(staged.path).")
                    }
                    guard Self.regularContents(of: staged) == replacement else {
                        throw RuleSaveRecoveryError(message: "Another edit arrived during rollback. Review the preserved file at \(staged.path).")
                    }
                }
                discard = true
                throw error
            }
        }

        /// Withdraw only our own newly created file. The caller can unlink
        /// the private destination only after checking the displaced bytes.
        static func withdrawCreated(_ bytes: Data, from target: URL, to staged: URL) throws -> Bool {
            guard regularContents(of: target) == bytes else { return false }
            guard renamex_np(target.path, staged.path, UInt32(RENAME_EXCL)) == 0 else {
                throw RuleSaveRecoveryError(message: "Concurrent saves prevented rollback. Review \(target.lastPathComponent).")
            }
            if regularContents(of: staged) == bytes { return true }
            guard renamex_np(staged.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
                throw RuleSaveRecoveryError(message: "Another edit arrived during rollback. Review the preserved file at \(staged.path).")
            }
            return false
        }

        private static func regularContents(of url: URL) -> Data? {
            var metadata = stat()
            guard lstat(url.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else { return nil }
            return try? Data(contentsOf: url)
        }
    }
}

package extension ConfigurationService {
    static func validatePreview(_ content: String, directory: URL, projectedInclude: Data? = nil) async throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("keypath-cli-dry-run-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        // Resolve the generated include in the same isolated directory as the preview.
        if content.split(whereSeparator: \.isNewline).contains(where: { $0.trimmingCharacters(in: .whitespaces) == "(include keypath-apps.kbd)" }) {
            let include = directory.appendingPathComponent("keypath-apps.kbd")
            try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
            try (projectedInclude ?? Data(contentsOf: include)).write(to: tempDirectory.appendingPathComponent("keypath-apps.kbd"))
        }
        let service = await MainActor.run { ConfigurationService(configDirectory: tempDirectory.path) }
        let validation = await service.validateConfiguration(content)
        guard validation.isValid else {
            throw KeyPathError.configuration(.validationFailed(errors: validation.errors))
        }
    }
}
