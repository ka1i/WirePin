import Foundation

/// Local installation evidence only; a present file does not prove the service is healthy.
enum HelperInstallationPresence: Equatable {
    case missing, present, residue, unknown

    static func observe(paths: [String], stagingPath: String) -> Self {
        guard !paths.isEmpty else { return .unknown }
        var uncertain = false
        let candidates = [(stagingPath, Self.residue)] + paths.map { ($0, Self.present) }
        for (path, presence) in candidates {
            do {
                _ = try FileManager.default.attributesOfItem(atPath: path)
                return presence
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                continue
            } catch {
                uncertain = true
            }
        }
        return uncertain ? .unknown : .missing
    }
}
