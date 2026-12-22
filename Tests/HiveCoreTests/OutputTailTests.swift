import Foundation
import Testing
@testable import HiveCore

@Suite("Cola de la salida de un proceso")
struct OutputTailTests {
    @Test("Conserva el final y descarta lo anterior")
    func keepsEnd() {
        var tail = OutputTail(limit: 10)
        tail.append(Array("uno ".utf8)[...])
        #expect(tail.text == "uno ")
        for word in ["dos ", "tres ", "cuatro ", "cinco"] { tail.append(Array(word.utf8)[...]) }
        #expect(tail.text == "atro cinco")
        tail.append(Array(String(repeating: "x", count: 50).utf8)[...])
        #expect(tail.text == String(repeating: "x", count: 10))
        tail.clear()
        #expect(tail.text.isEmpty && tail.reservedBytes == 0)
    }

    @Test("No crece con lo que imprime el proceso", arguments: [1_000, 65_536, 300_000])
    func bounded(chunk: Int) {
        let limit = 256 * 1024
        var tail = OutputTail(limit: limit)
        let bytes = [UInt8](repeating: 0x61, count: chunk)
        var peak = 0
        for _ in 0..<(32 * 1_048_576 / chunk) {
            tail.append(bytes[...])
            peak = max(peak, tail.reservedBytes)
        }
        #expect(peak <= limit * 4, "ocupó \(peak) bytes para guardar \(limit)")
        #expect(tail.text.utf8.count == limit)
    }
}
