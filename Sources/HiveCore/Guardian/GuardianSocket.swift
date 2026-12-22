import CGuardian
import Foundation
import Security

/// El socket del guardián: un archivo en una carpeta tuya que nadie más puede abrir. No escucha en la red.
enum GuardianSocket {
    static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    /// macOS no acepta direcciones más largas.
    static let longestPath = 103

    static func listen(at path: String) throws -> Int32 {
        let fd = try open()
        do {
            unlink(path)
            try withAddress(path) { address, length in
                guard bind(fd, address, length) == 0 else { throw failure() }
            }
            guard chmod(path, 0o600) == 0, Darwin.listen(fd, 64) == 0 else { throw failure() }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    static func connect(to path: String) throws -> Int32 {
        let fd = try open()
        do {
            try withAddress(path) { address, length in
                guard Darwin.connect(fd, address, length) == 0 else { throw failure() }
            }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private static func open() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw failure() }
        prepare(fd)
        return fd
    }

    /// Que no lo hereden los programas que se abran después, y que escribirle a alguien que ya se fue sea un error y no
    /// el final del programa.
    static func prepare(_ fd: Int32) {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var size: Int32 = 256 << 10
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> Void) throws {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count <= longestPath else { throw POSIXError(.ENAMETOOLONG) }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// Cuánto se espera al otro lado. Pasado eso, leer o escribir falla con `ETIMEDOUT`; 0 es sin límite.
    static func limit(_ fd: Int32, reading: TimeInterval? = nil, writing: TimeInterval? = nil) {
        for (option, seconds) in [(SO_RCVTIMEO, reading), (SO_SNDTIMEO, writing)] {
            guard let seconds else { continue }
            var limit = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - seconds.rounded(.down)) * 1_000_000))
            setsockopt(fd, SOL_SOCKET, option, &limit, socklen_t(MemoryLayout<timeval>.size))
        }
    }

    /// Por qué falló leer o escribir en un socket con `limit`.
    static func timedFailure() -> POSIXError { errno == EAGAIN ? POSIXError(.ETIMEDOUT) : failure() }

    /// Manda todo, esperando lo que haga falta (para el lado que puede esperar).
    static func sendAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let count = write(fd, buffer.baseAddress! + sent, buffer.count - sent)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw timedFailure() }
                sent += count
            }
        }
    }
}

/// Con quién se está hablando. Quien le habla al guardián puede abrir programas con los permisos que le diste a
/// Havebee (el micrófono, tus carpetas), así que tiene que ser Havebee.
public struct GuardianTrust: Sendable {
    private enum Rule: Equatable {
        /// Alcanza con que sea tu usuario: la firma de este programa no dice de quién es (una copia compilada para probar).
        case anyOfYours
        case signed(String)
        /// No se pudo saber quién es este programa: mejor no hablar con nadie.
        case nobody
    }

    private let rule: Rule

    private init(_ rule: Rule) { self.rule = rule }

    /// Lo que tiene que cumplir la firma del otro lado; nil: nada.
    init(requirement: String?) { rule = requirement.map(Rule.signed) ?? .anyOfYours }

    /// El ícono de la barra de menú no puede llevar el identificador de Havebee: macOS lo tomaría por otra Havebee.
    static let menuSuffix = ".menu"

    /// La misma firma que este programa, y el identificador de Havebee o el de su ícono.
    public static func sameSigner() -> GuardianTrust {
        var code: SecCode?
        var still: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let signed = information as? [String: Any] else { return GuardianTrust(.nobody) }
        guard let team = signed[kSecCodeInfoTeamIdentifier as String] as? String else { return GuardianTrust(.anyOfYours) }
        guard let identifier = signed[kSecCodeInfoIdentifier as String] as? String else { return GuardianTrust(.nobody) }
        return GuardianTrust(requirement: requirement(for: identifier, team: team))
    }

    static func requirement(for identifier: String, team: String) -> String {
        let app = identifier.hasSuffix(menuSuffix) ? String(identifier.dropLast(menuSuffix.count)) : identifier
        return "anchor apple generic and (identifier \"\(app)\" or identifier \"\(app)\(menuSuffix)\") and certificate leaf[subject.OU] = \"\(team)\""
    }

    func accepts(_ fd: Int32) -> Bool { identity(of: fd) != nil }

    /// Quién está del otro lado, si se le puede hacer caso. macOS dice quién usó el socket por última vez, y cambia
    /// también si ese proceso pasa a correr otro programa.
    func identity(of fd: Int32) -> Data? {
        var user = uid_t.max
        var group = gid_t.max
        var token = audit_token_t()
        guard getpeereid(fd, &user, &group) == 0, user == geteuid(), guardian_peer_token(fd, &token) == 0 else { return nil }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        guard case .signed(let text) = rule else { return rule == .anyOfYours ? data : nil }
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess else { return nil }
        return data
    }
}
