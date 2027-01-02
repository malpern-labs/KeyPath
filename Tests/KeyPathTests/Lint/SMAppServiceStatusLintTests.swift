import Foundation
@preconcurrency import XCTest

/// `SMAppService.status` asks another process and can hold up the calling thread for 10–30 seconds
/// under load (#853), which on the main actor stalls the app. `SMAppServiceStatusProvider` asks
/// away from it, once for everyone who is waiting.
final class SMAppServiceStatusLintTests: XCTestCase {
    func testStatusAccessIsCentralized() throws {
        try LintScanner.assertNone(
            // The arguments may hold one more pair of parentheses, as in `serviceFactory(name(x)).status`.
            [#"(\b(serviceFactory|SMAppService\.\w+)(\((?:[^()]|\([^()]*\))*\))?|\bNativeSMAppService\(.*\)|\bsvc|\bservice)\.status\b"#],
            in: ["Sources"],
            // The second passes macOS's answer to the first.
            except: ["SMAppServiceStatusProvider.swift", "SMAppServiceProtocol.swift"],
            planted: [
                "if SMAppService.mainApp.status == .enabled {",
                "let status = SMAppService.daemon(plistName: name(id)).status",
                "return serviceFactory(plistName).status",
                "NativeSMAppService(wrapped: .mainApp).status",
                "status = service.status",
            ],
            "Use SMAppServiceStatusProvider."
        )
    }
}
