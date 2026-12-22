import Foundation
import Testing
@testable import HiveCore

@Suite("Leer el historial mientras llegan mensajes")
struct ReadingPositionTests {
    @Test("Al final acompaña lo que llega, aunque el final se aleje")
    func follows() {
        var position = ReadingPosition()
        #expect(position.followsEnd)
        position.moved(top: 1000, distanceToEnd: 0)
        // Llegó un mensaje largo: el final quedó lejos, pero no te moviste.
        position.moved(top: 1000, distanceToEnd: 700)
        #expect(position.followsEnd && !position.isAtEnd)
        position.moved(top: 1700, distanceToEnd: 0)
        #expect(position.followsEnd && position.isAtEnd)
    }

    @Test("Subir deja de acompañar; volver al final, vuelve")
    func leavesAndReturns() {
        var position = ReadingPosition()
        position.moved(top: 1000, distanceToEnd: 0)
        position.moved(top: 990, distanceToEnd: 10)
        #expect(position.followsEnd, "un movimiento mínimo no cuenta")
        position.moved(top: 800, distanceToEnd: 200)
        #expect(!position.followsEnd)
        // Bajar sin llegar no alcanza.
        position.moved(top: 900, distanceToEnd: 100)
        #expect(!position.followsEnd)
        position.moved(top: 985, distanceToEnd: 15)
        #expect(position.followsEnd)
    }

    @Test("Ir a un mensaje deja la lista ahí, salvo que sea el final")
    func jump() {
        var position = ReadingPosition()
        position.stay()
        position.moved(top: 500, distanceToEnd: 900)
        #expect(!position.followsEnd)
        position.stay()
        position.moved(top: 1400, distanceToEnd: 0)
        #expect(position.followsEnd)
        position.stay()
        position.follow()
        #expect(position.followsEnd)
    }

    @Test("Yendo al final, que se midan las filas no es subir; después, sí")
    func arriving() {
        var position = ReadingPosition()
        position.follow()
        position.moved(top: 5000, distanceToEnd: 0)
        // Las filas eran más bajas que lo estimado: todo se corre y falta un poco.
        position.moved(top: 4600, distanceToEnd: 40)
        #expect(position.followsEnd && !position.isAtEnd)
        // Salvo que lo estés moviendo vos.
        var byHand = position
        byHand.moved(top: 4500, distanceToEnd: 140, byHand: true)
        #expect(!byHand.followsEnd)
        position.moved(top: 4640, distanceToEnd: 0)
        position.arrived()
        position.moved(top: 4500, distanceToEnd: 140)
        #expect(!position.followsEnd)
    }

    @Test("Cuenta los mensajes nuevos sin las divisorias, también si cambió el ID del último visto")
    func counts() {
        func entry(_ seconds: TimeInterval, _ role: HistoryEntry.Role = .assistant) -> HistoryEntry {
            HistoryEntry(date: Date(timeIntervalSince1970: seconds), role: role, text: "\(seconds)")
        }
        let entries = [entry(1, .user), entry(2), entry(3, .marker), entry(4, .user), entry(5)]
        #expect(ReadingPosition.newMessages(in: entries, after: entries[1]) == 2)
        #expect(ReadingPosition.newMessages(in: entries, after: entries[2]) == 2)
        #expect(ReadingPosition.newMessages(in: entries, after: entries[4]) == 0)
        #expect(ReadingPosition.newMessages(in: entries, after: nil) == 0)
        #expect(ReadingPosition.newMessages(in: entries, after: entry(2)) == 2)
    }
}
