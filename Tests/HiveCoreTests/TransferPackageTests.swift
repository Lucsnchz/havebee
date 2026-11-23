import Foundation
import Testing
@testable import HiveCore

@Suite("El paquete del traspaso")
struct TransferPackageTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("havebee-transfer-\(UUID().uuidString)")

    @Test("Del otro lado queda igual: mismos archivos, mismas rutas, mismo contenido")
    func roundTrip() throws {
        let source = folder.appendingPathComponent("origen")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("SESION/claude"), withIntermediateDirectories: true)
        try Data("{\"items\":[]}".utf8).write(to: source.appendingPathComponent("manifest.json"))
        try Data((0..<5000).map { UInt8($0 % 251) }).write(to: source.appendingPathComponent("SESION/claude/a.jsonl.lzfse"))
        try Data().write(to: source.appendingPathComponent("SESION/vacio"))
        let (content, list) = try TransferPackage.pack(source)
        let target = folder.appendingPathComponent("destino")
        try TransferPackage.unpack(content, list: list, into: target)
        for path in ["manifest.json", "SESION/claude/a.jsonl.lzfse", "SESION/vacio"] {
            #expect(try Data(contentsOf: target.appendingPathComponent(path)) == Data(contentsOf: source.appendingPathComponent(path)))
        }
    }

    @Test("No acepta rutas que se salen de la carpeta, ni tamaños que no suman", arguments: [
        #"[{"path":"../afuera","size":1}]"#,
        #"[{"path":"/etc/afuera","size":1}]"#,
        #"[{"path":"a/./b","size":1}]"#,
        #"[{"path":"a","size":2}]"#,
        #"no es json"#,
    ])
    func rejects(list: String) throws {
        let target = folder.appendingPathComponent("destino")
        #expect(throws: HandoffError.self) { try TransferPackage.unpack(Data("x".utf8), list: list, into: target) }
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("afuera").path))
    }

    @Test("El pedido de «Seguir acá» vence a los 15 minutos, y no cuenta si ya hay paquete")
    func requestExpires() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let asked = Int64(now.timeIntervalSince1970 * 1000)
        let lease = SessionLease(holder: "oficina", request: "casa", requestedAt: asked)
        #expect(lease.pendingRequest(now: now.addingTimeInterval(60)) == "casa")
        #expect(lease.pendingRequest(now: now.addingTimeInterval(16 * 60)) == nil)
        var sent = lease
        sent.transfer = "paquete"
        #expect(sent.pendingRequest(now: now) == nil)
        #expect(SessionLease.decode(lease.encoded()) == lease)
    }
}
