import AppKit

let arguments = Array(CommandLine.arguments.dropFirst())
if let result = Diagnostics.run(arguments: arguments) { exit(result) }
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let delegate = MenuController()
application.delegate = delegate
application.run()
