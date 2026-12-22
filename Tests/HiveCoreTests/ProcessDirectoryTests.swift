import Foundation
import Testing
@testable import HiveCore

@Suite("Carpeta de un proceso")
struct ProcessDirectoryTests {
    @Test("La de este proceso, y nil si no existe")
    func current() {
        #expect(ProcessDirectory.current(of: getpid()).map(TempDir.realPath) == TempDir.realPath(FileManager.default.currentDirectoryPath))
        #expect(ProcessDirectory.current(of: 0) == nil)
        #expect(ProcessDirectory.current(of: -1) == nil)
        // Los identificadores de macOS no pasan de 99998.
        #expect(ProcessDirectory.current(of: 4_000_000) == nil)
    }
}
