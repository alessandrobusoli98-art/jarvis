import AppKit

signal(SIGPIPE, SIG_IGN)

let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
