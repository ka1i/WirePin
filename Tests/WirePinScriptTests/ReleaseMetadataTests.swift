import AppKit
import Foundation
import Testing

@Suite(.enabled(if: ScriptTestPaths.releaseEnabled, "Set WIREPIN_TEST_RELEASE=1; requires scripts/build-release.sh output."))
struct ReleaseMetadataTests {
    enum InvalidMetadata: CaseIterable {
        case fullRevision, shortRevision, revisionPair, dirtyState, signingIdentity, missingField, duplicateField
    }

    private func package(_ workspace: ScriptWorkspace) throws -> (status: Int32, text: String) {
        let result = try ScriptCommand.run("/bin/bash", [workspace.directory.appending(path: "scripts/package-dmg.sh").path,
                                                        "--skip-build", "--no-mount"])
        try #require(!result.timedOut, "Packaging timed out.")
        return (result.status, String(decoding: result.output, as: UTF8.self))
    }

    private func iconBitmap(at path: String) throws -> NSBitmapImageRep {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSWorkspace.shared.icon(forFile: path).draw(in: NSRect(x: 0, y: 0, width: 128, height: 128))
        return bitmap
    }

    @Test(arguments: InvalidMetadata.allCases)
    func rejectsInvalidManifestWithoutPublishing(_ invalid: InvalidMetadata) throws {
        let workspace = try ScriptWorkspace()
        defer { try? workspace.remove() }
        try workspace.prepareRelease()
        let manifest = workspace.directory.appending(path: "build/release/manifest.txt")
        var lines = try String(contentsOf: manifest, encoding: .utf8).components(separatedBy: "\n")
        func replace(_ key: String, _ value: String) throws {
            let indexes = lines.indices.filter { lines[$0].hasPrefix(key + "=") }
            try #require(indexes.count == 1)
            lines[indexes[0]] = key + "=" + value
        }
        switch invalid {
        case .fullRevision: try replace("git_commit", String(repeating: "0", count: 40))
        case .shortRevision: try replace("git_revision", "0000000")
        case .revisionPair:
            try replace("git_commit", String(repeating: "0", count: 40))
            try replace("git_revision", "0000000")
            try replace("git_dirty", "false")
        case .dirtyState:
            let dirty = try #require(lines.first { $0.hasPrefix("git_dirty=") })
            try replace("git_dirty", dirty == "git_dirty=true" ? "false" : "true")
        case .signingIdentity: try replace("identity", "not-adhoc")
        case .missingField: lines.removeAll { $0.hasPrefix("git_commit=") }
        case .duplicateField: lines.append("git_commit=" + String(repeating: "0", count: 40))
        }
        try lines.joined(separator: "\n").write(to: manifest, atomically: true, encoding: .utf8)
        let result = try package(workspace)
        #expect(result.status != 0)
        #expect(result.text.localizedCaseInsensitiveContains("manifest"), "\(result.text)")
        let distribution = workspace.directory.appending(path: "build/dist")
        #expect(try FileManager.default.contentsOfDirectory(atPath: distribution.path) == ["existing-output"])
        #expect(try String(contentsOf: distribution.appending(path: "existing-output"), encoding: .utf8) == "keep this output")
        #expect(try !FileManager.default.contentsOfDirectory(atPath: workspace.directory.appending(path: "build").path).contains { $0.hasPrefix(".dmg.") })
    }

    @Test func packagesSignedReleaseWithoutCheckoutOrMounting() throws {
        let workspace = try ScriptWorkspace()
        defer { try? workspace.remove() }
        try workspace.prepareRelease()
        #expect(!FileManager.default.fileExists(atPath: workspace.directory.appending(path: ".git").path))
        let original = try String(contentsOf: workspace.directory.appending(path: "build/release/manifest.txt"), encoding: .utf8)
        let result = try package(workspace)
        #expect(result.status == 0, "\(result.text)")
        let output = workspace.directory.appending(path: "build/dist")
        let manifests = try FileManager.default.contentsOfDirectory(atPath: output.path).filter { $0.hasSuffix(".manifest.txt") }
        let manifest = try #require(manifests.first)
        #expect(manifests.count == 1)
        let text = try String(contentsOf: output.appending(path: manifest), encoding: .utf8)
        #expect(text.hasPrefix(original))
        #expect(text.contains("dmg_verification=checksum-and-staged-signatures\n"))
        #expect(try String(contentsOf: output.appending(path: "existing-output"), encoding: .utf8) == "keep this output")
        let images = try FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "dmg" }
        let image = try #require(images.first)
        #expect(images.count == 1)
        let icon = try iconBitmap(at: image.path)
        for (x, y) in [(0, 0), (127, 0), (0, 127), (127, 127)] {
            #expect(try #require(icon.colorAt(x: x, y: y)).alphaComponent == 0,
                    "The DMG icon must retain the application icon's transparent corners.")
        }
        #expect(try #require(icon.colorAt(x: 64, y: 64)).alphaComponent > 0.9)
    }
}
