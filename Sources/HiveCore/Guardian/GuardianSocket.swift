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

    /// Manda todo, esperando lo que haga falta (para el lado que puede esperar).
    static func sendAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let count = write(fd, buffer.baseAddress! + sent, buffer.count - sent)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw failure() }
                sent += count
            }
        }
    }
}

/// Con quién se está hablando. Quien le habla al guardián puede abrir programas con los permisos que le diste a
/// Havebee (el micrófono, tus carpetas), así que tiene que ser Havebee.
public struct GuardianTrust: Sendable {
    /// Lo que tiene que cumplir la firma del otro lado; nil si la de este programa no dice de quién es (una copia
    /// compilada para probar): ahí alcanza con que sea tu usuario.
    private let requirement: String?

    init(requirement: String?) { self.requirement = requirement }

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
              let signed = information as? [String: Any],
              let team = signed[kSecCodeInfoTeamIdentifier as String] as? String,
              let identifier = signed[kSecCodeInfoIdentifier as String] as? String else { return GuardianTrust(requirement: nil) }
        return GuardianTrust(requirement: requirement(for: identifier, team: team))
    }

    static func requirement(for identifier: String, team: String) -> String {
        let app = identifier.hasSuffix(menuSuffix) ? String(identifier.dropLast(menuSuffix.count)) : identifier
        return "anchor apple generic and (identifier \"\(app)\" or identifier \"\(app)\(menuSuffix)\") and certificate leaf[subject.OU] = \"\(team)\""
    }

    func accepts(_ fd: Int32) -> Bool {
        var user = uid_t.max
        var group = gid_t.max
        guard getpeereid(fd, &user, &group) == 0, user == geteuid() else { return false }
        guard let requirement else { return true }
        var token = audit_token_t()
        guard guardian_peer_token(fd, &token) == 0 else { return false }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        var rule: SecRequirement?
        return SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) == errSecSuccess
            && SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess
            && code.map { SecCodeCheckValidity($0, [], rule) == errSecSuccess } == true
    }
}
