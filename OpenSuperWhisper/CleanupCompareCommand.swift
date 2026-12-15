#if DEBUG
import AppKit
import Darwin
import Foundation
import OpenSuperWhisperCore

/// Debug-only: `OpenSuperWhisper cleanup-compare <engine> <in.json> <out.json>` runs the AI cleanup
/// pass of one engine over a list of engine transcriptions, with the app's request building and
/// guards, and writes each result with its timing. Reads the Settings, never writes them.
enum CleanupCompareCommand {
    struct Item: Codable {
        let id: String
        let engineText: String
    }

    struct Result: Codable {
        let id: String
        let input: String
        let output: String
        let kind: String
        let modelOutput: String?
        let error: String?
        let ms: Int
    }

    struct Report: Codable {
        let engine: String
        let modelFile: String?
        let appleAvailability: String
        let warmupMs: Int
        let warmupError: String?
        let peakFootprintMB: Int
        let results: [Result]
    }

    static func run(_ args: [String]) -> Never {
        guard args.count >= 5, let engine = CleanupCompare.Engine(rawValue: args[2]) else {
            fail("usage: cleanup-compare <qwen-1.5b|qwen-7b|apple> <in.json> <out.json>")
        }
        let items: [Item]
        do {
            items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: URL(fileURLWithPath: args[3])))
        } catch {
            fail("cannot read \(args[3]): \(error)")
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let report = await compare(items, engine: engine)
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(report).write(to: URL(fileURLWithPath: args[4]))
            } catch {
                fail("cannot write \(args[4]): \(error)")
            }
            exit(0)
        }
        dispatchMain()
    }

    @MainActor
    private static func compare(_ items: [Item], engine: CleanupCompare.Engine) async -> Report {
        let backend = CleanupCompare.makeBackend(engine)
        let availability = CleanupCompare.appleAvailability(language: AppPreferences.shared.whisperLanguage)
        // The first call pays the model load; timed apart so per-dictation times are steady state.
        let warmStart = CFAbsoluteTimeGetCurrent()
        var warmupError: String?
        do {
            _ = try await backend.generate(system: "Repeat the text.", user: "Bonjour.")
        } catch {
            warmupError = "\(error)"
        }
        let warmupMs = elapsedMs(since: warmStart)
        var results: [Result] = []
        for item in items {
            let input = llmInput(item.engineText)
            let start = CFAbsoluteTimeGetCurrent()
            let outcome = await CleanupCompare.clean(input, backend: backend)
            let ms = elapsedMs(since: start)
            FileHandle.standardError.write(Data("\(engine.rawValue) \(item.id) \(outcome.kind.rawValue) \(ms)ms\n".utf8))
            results.append(Result(id: item.id, input: input, output: outcome.text, kind: outcome.kind.rawValue,
                                  modelOutput: outcome.modelOutput, error: outcome.error, ms: ms))
        }
        return Report(engine: engine.rawValue, modelFile: CleanupCompare.modelFileName(engine),
                      appleAvailability: availability, warmupMs: warmupMs, warmupError: warmupError,
                      peakFootprintMB: peakFootprintMB(), results: results)
    }

    /// What the dictation pipeline hands the cleanup pass: the stop phrase and filler words removed.
    private static func llmInput(_ engineText: String) -> String {
        let prefs = AppPreferences.shared
        return prefs.cleanTranscription(prefs.stripStopPhrase(engineText))
    }

    private static func elapsedMs(since start: CFAbsoluteTime) -> Int {
        Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
    }

    private static func peakFootprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return -1 }
        return Int(info.ledger_phys_footprint_peak / 1_048_576)
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}
#endif
