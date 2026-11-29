import Testing

struct ArtifactWorkflowTests {
    @Test func locksPublicationAndManifestValidation() throws {
        let result = try ScriptCommand.run("/bin/bash", [ScriptTestPaths.project.appending(path: "Tests/Scripts/artifact-workflow-tests.sh").path])
        #expect(!result.timedOut)
        #expect(result.status == 0, "\(String(decoding: result.output, as: UTF8.self))")
    }
}
