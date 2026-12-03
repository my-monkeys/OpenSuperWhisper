import Foundation
import XCTest

/// The structural half of #358: the CLI transcribe path must stay free of AppKit.
///
/// `NSApplication.shared.setActivationPolicy(.prohibited)` registers the process with the window
/// server, and a process with no window server session aborts in HIServices — which is what the
/// CLI did when run headless. This pins the removal in the source, so a later "no dock icon"
/// tweak cannot quietly put it back.
///
/// This is a source scan, not a runtime assertion, and it lives in the hosted target because it
/// reads the checkout from the build machine. The core suite runs on an iOS simulator too, where
/// this path is not there to read — a scan that quietly found nothing would report success,
/// which is the failure this test exists to catch.
///
/// WHAT IT PROVES: `CLI.swift` has no `import AppKit` line and makes no `NSApplication.shared`
/// call. Without the import the type cannot resolve in that file — Foundation and
/// OpenSuperWhisperCore do not re-export AppKit — so the import's absence is the load-bearing
/// clause; the call check catches an import and call re-added together. WHAT IT CANNOT PROVE:
/// that no other file initialises AppKit on the CLI path. That is the runtime behaviour the fix
/// removes, verified by running the CLI without a window server; a scan over one file cannot see
/// a helper elsewhere. The `NSApplication` mention in the DEBUG `gallery-live` comment is prose
/// about a probe, not a call, and is deliberately allowed.
final class CLIHeadlessAppKitGuardTests: XCTestCase {

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenSuperWhisperTests
            .deletingLastPathComponent()  // repo root
    }

    func testTheCLITranscribePathStaysFreeOfAppKit() throws {
        let url = repoRoot.appendingPathComponent("OpenSuperWhisper/CLI.swift")
        let source = try String(contentsOf: url, encoding: .utf8)

        // The positive control. A moved or renamed file must fail loudly here rather than pass
        // vacuously on the absence assertions below.
        XCTAssertFalse(source.isEmpty, "CLI.swift is empty: the scan read no source")
        XCTAssertTrue(source.contains("static func run("),
                      "CLI.swift no longer defines run(_:): the file moved or this scan read the wrong one")
        XCTAssertTrue(source.contains("static func shouldHandle("),
                      "CLI.swift no longer defines shouldHandle(_:): the file moved or this scan read the wrong one")

        XCTAssertFalse(source.contains("import AppKit"),
                       "CLI.swift imports AppKit again: touching NSApplication registers with the "
                       + "window server and aborts in HIServices when there is none (#358)")
        XCTAssertFalse(source.contains("NSApplication.shared"),
                       "CLI.swift calls NSApplication.shared again: it registers with the window "
                       + "server and aborts in HIServices when there is none (#358)")
    }
}
