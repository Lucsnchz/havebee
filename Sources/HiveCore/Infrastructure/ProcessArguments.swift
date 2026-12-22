import Darwin
import Foundation

/// Con qué argumentos corre un proceso, según macOS: lo mismo que muestra `ps`.
public enum ProcessArguments {
    /// nil si el proceso no existe o es de otro usuario (un `sudo`).
    public static func read(_ pid: pid_t) -> [String]? {
        guard pid > 0 else { return nil }
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { return nil }
        return parse(Array(bytes.prefix(size)))
    }

    /// El bloque trae la cantidad de argumentos, la ruta del programa y los argumentos, separados con
    /// ceros. Detrás vienen las variables de entorno, con las claves de cualquiera: no se leen.
    static func parse(_ bytes: [UInt8]) -> [String]? {
        let header = MemoryLayout<Int32>.size
        guard bytes.count > header else { return nil }
        let count = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard count > 0 else { return nil }
        var rest = bytes[header...].drop { $0 != 0 }.drop { $0 == 0 }
        var arguments: [String] = []
        while arguments.count < Int(count), let end = rest.firstIndex(of: 0) {
            arguments.append(String(decoding: rest[..<end], as: UTF8.self))
            rest = rest[(end + 1)...]
        }
        return arguments.isEmpty ? nil : arguments
    }
}
