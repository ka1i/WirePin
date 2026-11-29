import Darwin
import Foundation
import Testing

// These cases share Finder and the process signal handlers, so run them sequentially.
@Suite(.serialized, .enabled(if: ScriptTestPaths.mountedDMGEnabled,
    "Set WIREPIN_TEST_DMG=1; requires a Release, disk-image mounting, and Finder automation permission."))
struct DMGInterruptionTests {
    private func mountedImages(in workspace: ScriptWorkspace) throws -> [String] {
        let result = try ScriptCommand.run("/usr/bin/hdiutil", ["info", "-plist"])
        try #require(result.status == 0)
        let plist = try #require(PropertyListSerialization.propertyList(from: result.output, format: nil) as? [String: Any])
        let images = plist["images"] as? [[String: Any]] ?? []
        return images.flatMap { $0["system-entities"] as? [[String: Any]] ?? [] }
            .compactMap { $0["mount-point"] as? String }
            .filter { workspace.contains($0) }
    }

    private func cleanUp(_ workspace: ScriptWorkspace, stopping process: Process) {
        do {
            try ScriptCommand.stop(process)
            for mount in try mountedImages(in: workspace) {
                try ScriptCommand.checked("/usr/bin/hdiutil", ["detach", mount])
            }
            try workspace.remove()
        } catch {
            Issue.record(error, "Could not stop the test or detach its image; preserving \(workspace.directory.path).")
        }
    }

    @Test(arguments: [1, 2])
    func interruptionAfterAttachmentPreservesPreviousArtifacts(_ attachment: Int) throws {
        let interrupt = ScriptInterruptMonitor()
        try #require(!interrupt.isCancelled, "The test run was interrupted.")
        let workspace = try ScriptWorkspace()
        let process = Process()
        defer { cleanUp(workspace, stopping: process) }
        try workspace.prepareRelease()
        let injection = try workspace.write("""
        attach_count=0
        interrupt_next_command=false
        trap 'if [[ "$interrupt_next_command" == true ]]; then trap - DEBUG; echo "Injected stop after attach." >&2; kill -TERM "$$"; elif [[ "$BASH_COMMAND" == "/usr/bin/hdiutil attach "* ]]; then attach_count=$((attach_count + 1)); if [[ "$attach_count" == "$WIREPIN_TEST_STOP_AFTER_ATTACH" ]]; then interrupt_next_command=true; fi; fi' DEBUG
        """, to: "interrupt.sh")
        let result = try ScriptCommand.run("/bin/bash", [workspace.directory.appending(path: "scripts/package-dmg.sh").path, "--skip-build"],
            environment: ["BASH_ENV": injection.path, "WIREPIN_TEST_STOP_AFTER_ATTACH": String(attachment)],
            using: process,
            shouldCancel: { interrupt.isCancelled })
        let output = String(decoding: result.output, as: UTF8.self)
        try #require(!result.timedOut && !result.cancelled, "\(output)")
        #expect(output.contains("Injected stop after attach."), "\(output)")
        #expect(result.status == 143)
        #expect(try mountedImages(in: workspace).isEmpty)
        let build = workspace.directory.appending(path: "build")
        #expect(try !FileManager.default.contentsOfDirectory(atPath: build.path).contains { $0.hasPrefix(".dmg.") })
        #expect(try FileManager.default.contentsOfDirectory(atPath: build.appending(path: "dist").path) == ["existing-output"])
        #expect(try String(contentsOf: build.appending(path: "dist/existing-output"), encoding: .utf8) == "keep this output")
    }
}

private final class ScriptInterruptMonitor: @unchecked Sendable {
    private final class Cancellation: @unchecked Sendable {
        let lock = NSLock()
        var requested = false
        func cancel() { lock.lock(); defer { lock.unlock() }; requested = true }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return requested }
    }
    // Keep cancellation across the two cases, so a second image is not mounted after Ctrl-C.
    private static let cancellation = Cancellation()
    private var handlers: [(Int32, sig_t?)] = []
    private var sources: [DispatchSourceSignal] = []

    var isCancelled: Bool { Self.cancellation.value }

    init() {
        for number in [SIGINT, SIGTERM] {
            handlers.append((number, signal(number, SIG_IGN)))
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { Self.cancellation.cancel() }
            source.resume()
            sources.append(source)
        }
    }

    deinit {
        sources.forEach { $0.cancel() }
        handlers.forEach { _ = signal($0.0, $0.1) }
    }
}
