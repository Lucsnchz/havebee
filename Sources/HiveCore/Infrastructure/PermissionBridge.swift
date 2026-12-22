import Foundation

/// Contestar un permiso de Claude desde el Inicio (viene apagado). Un hook más de PermissionRequest le pasa el
/// pedido a la app por un socket y espera ahí la respuesta (ver `PermissionDesk`).
///
/// Mientras espera, Claude muestra su diálogo de siempre y vale lo que se conteste primero. Que el hook termine
/// sin escribir nada quiere decir «sin decisión», así que ante cualquier duda termina: si la app no está, no
/// contesta enseguida, se cierra o dice algo que no se entiende.
public enum PermissionBridge {
    /// Cuánto espera Claude al hook. Es lo que da por defecto a un comando.
    static let hookTimeout = 600
    /// Cuánto espera el hook tu respuesta, contando que antes pudo tardar en mandar el pedido.
    public static let answerTimeout = 590
    /// Un pedido más grande no se puede leer en una tarjeta: ni se manda.
    static let sizeLimit = 262_144

    static let denial = String(localized: "El usuario rechazó este pedido desde Havebee. No busques otra forma de hacer lo mismo: seguí sin eso o preguntale.")

    /// Lo que lee Claude cuando decís que no, ya entre comillas: el motivo puede traer un apóstrofo («Don't»).
    static func denied(_ reason: String) -> String {
        let decision: [String: String] = ["behavior": "deny", "message": reason]
        let json = (try? JSONSerialization.data(withJSONObject: decision, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return shellQuote(String(decoding: json, as: UTF8.self))
    }

    /// Es zsh porque puede hablar con un socket sin lanzar otro programa que pueda quedar colgado.
    static var script: String {
        #"""
        #!/bin/zsh -f
        # Hive: le pasa un pedido de permiso de Claude a la app y espera la respuesta. Generado automáticamente.
        # Terminar sin escribir nada deja el diálogo de Claude como siempre.
        LC_ALL=C
        IFS=
        trap '' PIPE
        [[ -n $HIVE_PERMISSION_DIR && -n $HIVE_SESSION_ID && -n $HIVE_LAUNCH_ID ]] || exit 0
        zmodload zsh/net/socket zsh/zselect 2>/dev/null || exit 0
        payload=$(/bin/cat)
        size=${#payload}
        (( size > 0 && size <= \#(sizeLimit) )) || exit 0
        # Desde adentro de la carpeta: la dirección de un socket no puede ser larga.
        cd -q -- "$HIVE_PERMISSION_DIR" 2>/dev/null && [[ -O . ]] || exit 0
        zsocket ./\#(PermissionDesk.socketName) 2>/dev/null || exit 0
        app=$REPLY
        id=$(/usr/bin/uuidgen) || exit 0
        tab=$'\t'
        message="\#(PermissionDesk.greeting)$tab$HIVE_SESSION_ID$tab$HIVE_LAUNCH_ID$tab$id$tab$size"$'\n'"$payload"
        # De a poco, para no quedar trabado si la app no lee.
        for (( i = 1; i <= ${#message}; i += 1024 )); do
          zselect -t 300 -w $app 2>/dev/null || exit 0
          print -rn -u $app -- "${message[i,i+1023]}" 2>/dev/null || exit 0
        done
        read -r -t 3 -u $app line 2>/dev/null && [[ $line == "wait $id" ]] || exit 0
        read -r -t \#(answerTimeout) -u $app line 2>/dev/null || exit 0
        case $line in
          "allow $id") decision='{"behavior":"allow"}' ;;
          "deny $id") decision=\#(denied(denial)) ;;
          *) exit 0 ;;
        esac
        print -r -- '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":'"$decision"'}}'
        print -r -u $app -- "ok $id" 2>/dev/null
        exit 0
        """# + "\n"
    }

    /// Unos ajustes de Claude con el hook que espera la respuesta, además del que avisa. Corre con todas las
    /// herramientas: la app suelta enseguida lo que no se contesta desde ahí.
    static func answering(_ settings: JSONValue) -> JSONValue {
        guard case .object(var settings) = settings, case .object(var hooks)? = settings["hooks"] else { return settings }
        let hook: JSONValue = ["type": "command", "command": .string("\"${HIVE_PERMISSION_BIN:-true}\""), "timeout": .number(Double(hookTimeout))]
        hooks["PermissionRequest"] = .array((hooks["PermissionRequest"]?.array ?? []) + [["matcher": "*", "hooks": [hook]]])
        settings["hooks"] = .object(hooks)
        return .object(settings)
    }
}
