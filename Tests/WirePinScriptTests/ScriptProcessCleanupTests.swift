import Darwin
import Foundation
import Testing

struct ScriptProcessCleanupTests {
    @Test func stopsDescendantsWhenTheLeaderExits() throws {
        let workspace = try ScriptWorkspace()
        let process = Process()
        defer {
            cleanUp(workspace, stopping: process)
        }
        let ready = workspace.directory.appending(path: "child.pid")
        let child = try workspace.write("""
        trap '' TERM
        printf '%s\\n' "$$" > "$1"
        while true; do /bin/sleep 1; done
        """, to: "child.sh")
        let parent = try workspace.write("""
        /bin/bash "$1" "$2" >/dev/null 2>&1 &
        while [[ ! -s "$2" ]]; do /bin/sleep 0.01; done
        exit 143
        """, to: "parent.sh")
        let result = try ScriptCommand.run("/bin/bash", [parent.path, child.path, ready.path], using: process)
        #expect(result.status == 143)
        let pid = try #require(Int32(try String(contentsOf: ready, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }

    @Test func recognizesWorkspacePathsThroughSymlinks() throws {
        let workspace = try ScriptWorkspace()
        let aliases = try ScriptWorkspace()
        defer { try? aliases.remove(); try? workspace.remove() }
        try FileManager.default.createDirectory(at: workspace.directory.appending(path: "verify"), withIntermediateDirectories: true)
        let alias = aliases.directory.appending(path: "linked")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: workspace.directory)
        #expect(workspace.contains(workspace.directory.appending(path: "verify").path))
        #expect(workspace.contains(alias.appending(path: "verify").path))
        #expect(!workspace.contains(workspace.directory.path + "-other/verify"))
    }

    @Test(arguments: [true, false])
    func stopsTermResistantDescendantsBeforeReturning(cancel: Bool) throws {
        let workspace = try ScriptWorkspace()
        let process = Process()
        defer { cleanUp(workspace, stopping: process) }
        let ready = workspace.directory.appending(path: "child.pid")
        let child = try workspace.write("""
        trap '' TERM
        printf '%s\\n' "$$" > "$1"
        while true; do /bin/sleep 1; done
        """, to: "child.sh")
        let parent = try workspace.write("""
        /bin/bash "$1" "$2" &
        wait
        """, to: "parent.sh")
        let result = try ScriptCommand.run("/bin/bash", [parent.path, child.path, ready.path], timeout: cancel ? 10 : 3,
            using: process,
            shouldCancel: { cancel && FileManager.default.fileExists(atPath: ready.path) })
        #expect(cancel ? result.cancelled : result.timedOut)
        let pidText = try String(contentsOf: ready, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try #require(Int32(pidText))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }

    private func cleanUp(_ workspace: ScriptWorkspace, stopping process: Process) {
        do {
            try ScriptCommand.stop(process)
            try workspace.remove()
        } catch {
            Issue.record(error, "Could not stop the test; preserving \(workspace.directory.path).")
        }
    }
}
