import Foundation
import Testing

struct SourceRevisionTests {
    private func prepare(_ workspace: ScriptWorkspace) throws -> URL {
        let checkout = workspace.directory.appending(path: "checkout")
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        try ScriptCommand.checked("/usr/bin/git", ["init", "-q"], directory: checkout)
        _ = try workspace.write("initial\n", to: "checkout/source.txt")
        try ScriptCommand.checked("/usr/bin/git", ["add", "source.txt"], directory: checkout)
        try ScriptCommand.checked("/usr/bin/git", ["-c", "user.name=WirePin Tests", "-c", "user.email=tests@example.invalid",
            "-c", "core.hooksPath=/dev/null", "commit", "--no-gpg-sign", "-qm", "fixture"], directory: checkout)
        return checkout
    }

    private func record(_ checkout: URL, in workspace: ScriptWorkspace) throws -> (short: String, full: String) {
        let short = workspace.directory.appending(path: "GitRevision.txt")
        let full = workspace.directory.appending(path: "FullGitRevision.txt")
        try ScriptCommand.checked("/bin/bash", [ScriptTestPaths.project.appending(path: "scripts/record-source-revision.sh").path,
                                                checkout.path, short.path, full.path])
        return (try String(contentsOf: short, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                try String(contentsOf: full, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @Test func cleanCheckoutUsesGitAbbreviationAndPreservesUnchangedFiles() throws {
        let workspace = try ScriptWorkspace()
        defer { try? workspace.remove() }
        let checkout = try prepare(workspace)
        let recorded = try record(checkout, in: workspace)
        #expect(recorded.short == (try ScriptCommand.checked("/usr/bin/git", ["rev-parse", "--short=7", "HEAD"], directory: checkout)))
        #expect(recorded.full == (try ScriptCommand.checked("/usr/bin/git", ["rev-parse", "HEAD"], directory: checkout)))
        let oldDate = Date(timeIntervalSince1970: 946_684_800)
        for path in ["GitRevision.txt", "FullGitRevision.txt"] {
            try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: workspace.directory.appending(path: path).path)
        }
        _ = try record(checkout, in: workspace)
        for path in ["GitRevision.txt", "FullGitRevision.txt"] {
            let attributes = try FileManager.default.attributesOfItem(atPath: workspace.directory.appending(path: path).path)
            #expect(attributes[.modificationDate] as? Date == oldDate)
        }
    }

    @Test(arguments: [true, false])
    func localChangesMarkOnlyTheShortRevision(tracked: Bool) throws {
        let workspace = try ScriptWorkspace()
        defer { try? workspace.remove() }
        let checkout = try prepare(workspace)
        _ = try workspace.write("changed\n", to: tracked ? "checkout/source.txt" : "checkout/untracked.txt")
        let recorded = try record(checkout, in: workspace)
        let expected = try ScriptCommand.checked("/usr/bin/git", ["rev-parse", "--short=7", "HEAD"], directory: checkout)
        #expect(recorded.short == expected + "-dev")
        #expect(recorded.full == (try ScriptCommand.checked("/usr/bin/git", ["rev-parse", "HEAD"], directory: checkout)))
    }

    @Test func directoryWithoutGitProducesEmptyRevisionFiles() throws {
        let workspace = try ScriptWorkspace()
        defer { try? workspace.remove() }
        let recorded = try record(workspace.directory, in: workspace)
        #expect(recorded.short.isEmpty)
        #expect(recorded.full.isEmpty)
    }
}
