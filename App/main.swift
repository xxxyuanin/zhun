import AppKit

let application = NSApplication.shared
let controller = PanelController()
application.delegate = controller
application.run()
