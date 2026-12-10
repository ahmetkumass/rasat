// Rasat: shows a camera pointed at your workbench and takes photos of it while you
// dictate, so a coding agent can see what you are talking about. The Claude Code plugin in
// ../plugin attaches the photos to your message, lets Claude take a fresh look on its own, and
// keeps every question, its photos and the answer as a dataset.

import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
