import Foundation

struct MagpieImportReader: MagpieReading {
    func read(root: URL, scope: MagpieImport.Scope) async throws -> MagpieImport.Facts {
        throw MagpieImport.ReadProblem.notImplemented
    }
}
