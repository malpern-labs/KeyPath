import Foundation
@preconcurrency import XCTest

/// Guards the single-source-of-truth invariant for the kanata `(defcfg ...)` header
/// (issue #860, completing #859).
///
/// Every config KeyPath writes must render its header through `KanataDefcfg` — the
/// single auditable place where safety-relevant header options are decided (and
/// where `danger-enable-cmd` is deliberately not representable, since the bundled
/// engine is compiled without kanata's `cmd` feature — #879). Before the
/// consolidation, at least five call sites hand-built the header and drifted apart.
/// This test fails if a `(defcfg` literal reappears in `Sources/` outside
/// `KanataDefcfg.swift`, so a new hand-built emitter can't quietly bypass the
/// consolidation.
///
/// Allowed, by construction:
/// - comment lines,
/// - *detection* of the literal in existing text (`contains(`/`range(of:` calls,
///   used by repair — they inspect configs, they don't emit headers),
/// - Swift string interpolation that merely starts with the letters `defcfg`
///   (`\(defcfgInstruction)`).
///
/// The detection exemptions are deliberately literal: exactly `contains("(defcfg`
/// and `range(of: "(defcfg`. If you add a new *detection* call site using another
/// idiom (`hasPrefix`, raw-string literals `#"(defcfg"#`, `firstRange(of:)`, …),
/// extend the exemption list here in the same change — don't weaken the match.
final class DefcfgEmitterLintTests: XCTestCase {
    func testNoHandBuiltDefcfgOutsideKanataDefcfg() throws {
        try LintScanner.assertNone(
            // Not `\(defcfg…`, which is interpolation, nor the two ways of looking for a header.
            [#"(?<!\\)(?<!contains\(")(?<!range\(of: ")\(defcfg"#], in: ["Sources"],
            except: ["Sources/KeyPathRulesCore/KanataDefcfg.swift"],
            planted: ["(defcfg", "let header = \"(defcfg process-unmapped-keys yes)\""],
            "Render the header through a KanataDefcfg profile (#859/#860/#879)."
        )
    }
}
