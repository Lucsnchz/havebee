// El ícono de la barra de menú mientras los agentes siguen sin Havebee. Lo abre el guardián.
import AppKit
import HiveCore

guard let menu = MenuApp(CommandLine.arguments, environment: ProcessInfo.processInfo.environment) else { exit(64) }
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.delegate = menu
withExtendedLifetime(menu) { NSApplication.shared.run() }
