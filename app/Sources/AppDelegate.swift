// The window, the menu bar item, and the three things that take a photo: Dictation, the Take
// Photo button, and a `look` request from the Claude Code plugin.
//
// While the app runs it rewrites status.json every second; the plugin reads it to know the app
// is open and which settings are in use. Closing the window keeps the app in the menu bar;
// Quit removes status.json, so the plugin goes silent.

import AppKit
import AVFoundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let camera = Camera()
    private let mic = MicWatcher()
    private var window: NSWindow!
    private var statusItem: NSStatusItem!
    private var captureMenuItem: NSMenuItem!
    private var previewLayer: AVCaptureVideoPreviewLayer!
    private let frameBox = NSView()
    private let dimView = NSView()
    private let flashView = NSView()
    private let overlayTitle = NSTextField(labelWithString: "")
    private let overlaySub = NSTextField(labelWithString: "")
    private let statusChip = Chip(fill: Theme.scrim)
    private let claudeChip = Chip(fill: Theme.card)
    private let shutter = ShutterButton()
    private let detailLabel = NSTextField(labelWithString: "")
    private let cameraPopup = NSPopUpButton()
    private let captureSwitch = NSSwitch()
    private let captureTitle = NSTextField(labelWithString: "Capture while dictating")
    private let captureSub = NSTextField(labelWithString: "")
    private var firstField: StepperField!, intervalField: StepperField!, attachField: StepperField!
    private let archiveWindow = ArchiveWindow()
    private let showPanel = ShowPanel()
    private let settingsPopover = NSPopover()
    private let settingsButton = NSButton()
    private var liveIsLarge = true
    private var claudeState: ClaudeLink.State?
    private var installing = false
    private var knownCameras: [String] = []
    private var settingsLogTimer: Timer?
    private var shotTimer: Timer?
    private var shotsThisDictation = 0
    private var dictationStart: Date?
    private var lastCapture: Date?
    private var activity: NSObjectProtocol?
    private let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()
    private let day: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep timers on time while the window is in the background (no App Nap).
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Rasat is watching for dictation")
        Store.log("app_started", Settings.asFields)
        buildWindow()
        buildStatusItem()
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async {
                guard granted else { self.refresh(); return }
                self.camera.onDevicesChanged = { [weak self] in self?.reloadCameras() }
                self.camera.start()
                self.reloadCameras()
                self.mic.onChange = { [weak self] on in self?.dictationChanged(on) }
                self.mic.start()
            }
        }
        let slow = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(slow, forMode: .common)
        let fast = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.handleRequests() }
        RunLoop.main.add(fast, forMode: .common)
        tick()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        Store.log("app_quit")
        try? FileManager.default.removeItem(at: Store.status)
    }

    // MARK: layout

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 610),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Rasat"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.window
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // An empty unified toolbar makes the title bar tall enough to hold the header row.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 520, height: 560)

        let root = NSView()
        window.contentView = root
        let header = buildHeader()
        buildPicture()
        buildSettings()
        let footer = buildFooter()
        showPanel.attach(live: frameBox)
        for v in [header, showPanel, footer] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        let pad: CGFloat = 16
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 52),

            showPanel.topAnchor.constraint(equalTo: header.bottomAnchor),
            showPanel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: pad),
            showPanel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -pad),

            footer.topAnchor.constraint(equalTo: showPanel.bottomAnchor, constant: 14),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: pad + 2),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -pad),
            footer.heightAnchor.constraint(equalToConstant: 30),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
        showPanel.onLiveSize = { [weak self] large in
            self?.liveIsLarge = large
            self?.refresh()
        }
        showPanel.onConnect = { [weak self] in self?.claudeClicked() }
        updateSettingLabels()
        window.center()
        showWindow()
        refresh()
    }

    /// The row in the title bar: the app's name, and the link to Claude Code on the right.
    private func buildHeader() -> NSView {
        let header = NSView()
        let title = NSTextField(labelWithString: "Rasat")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = Theme.text
        claudeChip.onClick = { [weak self] in self?.claudeClicked() }
        settingsButton.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")
        settingsButton.isBordered = false
        settingsButton.contentTintColor = Theme.secondary
        settingsButton.target = self
        settingsButton.action = #selector(showSettings)
        settingsButton.toolTip = "Capture settings"
        for v in [title, claudeChip, settingsButton] {
            v.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(v)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 84),   // after the traffic lights
            title.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            settingsButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            settingsButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            settingsButton.widthAnchor.constraint(equalToConstant: 24),
            settingsButton.heightAnchor.constraint(equalToConstant: 24),
            claudeChip.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -10),
            claudeChip.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])
        return header
    }

    /// The live picture with its controls on top: status and camera picker above, the shutter below.
    private func buildPicture() {
        previewLayer = AVCaptureVideoPreviewLayer(session: camera.session)
        previewLayer.videoGravity = .resizeAspect
        previewLayer.backgroundColor = NSColor.black.cgColor
        let host = NSView()
        host.layer = previewLayer
        host.wantsLayer = true

        frameBox.wantsLayer = true
        frameBox.layer?.backgroundColor = NSColor.black.cgColor
        frameBox.layer?.masksToBounds = true
        frameBox.layer?.borderColor = Theme.red.cgColor

        dimView.wantsLayer = true
        dimView.layer?.backgroundColor = NSColor(white: 0.07, alpha: 0.92).cgColor
        overlayTitle.font = .systemFont(ofSize: 22, weight: .semibold)
        overlayTitle.textColor = Theme.text
        overlayTitle.alignment = .center
        overlaySub.font = .systemFont(ofSize: 13)
        overlaySub.textColor = Theme.secondary
        overlaySub.alignment = .center
        let overlayText = NSStackView(views: [overlayTitle, overlaySub])
        overlayText.orientation = .vertical
        overlayText.alignment = .centerX
        overlayText.spacing = 8
        overlayText.translatesAutoresizingMaskIntoConstraints = false
        dimView.addSubview(overlayText)

        flashView.wantsLayer = true
        flashView.layer?.backgroundColor = NSColor.white.cgColor
        flashView.alphaValue = 0

        // The flash sits under the controls so it never swallows a click.
        for v in [host, dimView, flashView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            frameBox.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: frameBox.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: frameBox.trailingAnchor),
                v.topAnchor.constraint(equalTo: frameBox.topAnchor),
                v.bottomAnchor.constraint(equalTo: frameBox.bottomAnchor),
            ])
        }

        let picker = NSView()
        picker.wantsLayer = true
        picker.layer?.backgroundColor = Theme.scrim.cgColor
        picker.layer?.cornerRadius = 13
        cameraPopup.isBordered = false
        cameraPopup.font = .systemFont(ofSize: 12, weight: .medium)
        cameraPopup.target = self
        cameraPopup.action = #selector(cameraPicked)
        cameraPopup.setAccessibilityLabel("Camera")
        cameraPopup.translatesAutoresizingMaskIntoConstraints = false
        picker.addSubview(cameraPopup)

        shutter.target = self
        shutter.action = #selector(takePhoto)
        shutter.toolTip = "Take a photo for your next message"

        for v in [statusChip, picker, shutter] {
            v.translatesAutoresizingMaskIntoConstraints = false
            frameBox.addSubview(v)
        }
        NSLayoutConstraint.activate([
            overlayText.centerXAnchor.constraint(equalTo: dimView.centerXAnchor),
            overlayText.centerYAnchor.constraint(equalTo: dimView.centerYAnchor),
            overlayText.widthAnchor.constraint(lessThanOrEqualTo: dimView.widthAnchor, constant: -60),

            statusChip.topAnchor.constraint(equalTo: frameBox.topAnchor, constant: 14),
            statusChip.leadingAnchor.constraint(equalTo: frameBox.leadingAnchor, constant: 14),

            picker.topAnchor.constraint(equalTo: frameBox.topAnchor, constant: 14),
            picker.trailingAnchor.constraint(equalTo: frameBox.trailingAnchor, constant: -14),
            picker.heightAnchor.constraint(equalToConstant: 26),
            picker.widthAnchor.constraint(lessThanOrEqualToConstant: 280),
            cameraPopup.leadingAnchor.constraint(equalTo: picker.leadingAnchor, constant: 8),
            cameraPopup.trailingAnchor.constraint(equalTo: picker.trailingAnchor, constant: -4),
            cameraPopup.centerYAnchor.constraint(equalTo: picker.centerYAnchor),

            shutter.centerXAnchor.constraint(equalTo: frameBox.centerXAnchor),
            shutter.bottomAnchor.constraint(equalTo: frameBox.bottomAnchor, constant: -18),
        ])
    }

    /// The popover behind the gear: the capture switch, and under it its three numbers.
    private func buildSettings() {
        captureSwitch.target = self
        captureSwitch.action = #selector(captureSwitchChanged)
        captureSwitch.setAccessibilityLabel("Capture while dictating")
        captureTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        captureTitle.textColor = Theme.text
        captureSub.font = .systemFont(ofSize: 12)
        captureSub.textColor = Theme.secondary
        let text = NSStackView(views: [captureTitle, captureSub])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let top = NSStackView(views: [text, captureSwitch])
        top.orientation = .horizontal
        top.alignment = .centerY
        top.distribution = .fill
        captureSwitch.setContentHuggingPriority(.required, for: .horizontal)

        firstField = StepperField("First photo", range: Settings.firstRange, step: Settings.firstStep,
                                  current: Settings.firstDelay, target: self, action: #selector(settingChanged))
        intervalField = StepperField("Then every", range: Settings.intervalRange, step: Settings.intervalStep,
                                     current: Settings.interval, target: self, action: #selector(settingChanged))
        attachField = StepperField("Send to Claude", range: Settings.attachRange, step: 1,
                                   current: Double(Settings.attachCount), target: self, action: #selector(settingChanged))
        firstField.toolTip = "Time from the start of Dictation to the first photo"
        intervalField.toolTip = "Time between the photos after the first"
        attachField.toolTip = "How many of the newest photos go with a message. All of them are archived."
        let lines = [hairline(vertical: true), hairline(vertical: true)]
        let numbers = NSStackView(views: [firstField, lines[0], intervalField, lines[1], attachField])
        numbers.orientation = .horizontal
        numbers.alignment = .centerY
        numbers.spacing = 16
        numbers.distribution = .fill
        for line in lines { line.heightAnchor.constraint(equalToConstant: 36).isActive = true }

        let column = NSStackView(views: [top, hairline(vertical: false), numbers])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 14
        column.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            column.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            column.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            column.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            column.widthAnchor.constraint(greaterThanOrEqualToConstant: 400),
            top.widthAnchor.constraint(equalTo: column.widthAnchor),
            column.arrangedSubviews[1].widthAnchor.constraint(equalTo: column.widthAnchor),
            numbers.widthAnchor.constraint(equalTo: column.widthAnchor),
            intervalField.widthAnchor.constraint(equalTo: firstField.widthAnchor),
            attachField.widthAnchor.constraint(equalTo: firstField.widthAnchor),
        ])
        let controller = NSViewController()
        controller.view = content
        settingsPopover.contentViewController = controller
        settingsPopover.behavior = .transient
        settingsPopover.appearance = NSAppearance(named: .darkAqua)
    }

    @objc private func showSettings() {
        if settingsPopover.isShown { settingsPopover.close(); return }
        showWindow()
        settingsPopover.show(relativeTo: settingsButton.bounds, of: settingsButton, preferredEdge: .maxY)
    }

    private func buildFooter() -> NSView {
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = Theme.secondary
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let archive = NSButton(title: "Open Archive", target: self, action: #selector(openArchive))
        archive.bezelStyle = .rounded
        let folder = NSButton(title: "Show Photos", target: self, action: #selector(openFolder))
        folder.bezelStyle = .rounded
        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.spacing = 8
        footer.addView(detailLabel, in: .leading)
        footer.addView(folder, in: .trailing)
        footer.addView(archive, in: .trailing)
        return footer
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Rasat") {
            statusItem.button?.image = image
        } else {
            statusItem.button?.title = "Bench"
        }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
            return item
        }
        _ = add("Show Window", #selector(showWindow))
        menu.addItem(.separator())
        captureMenuItem = add("Capture While Dictating", #selector(toggleCapture))
        _ = add("Take Photo", #selector(takePhoto))
        menu.addItem(.separator())
        _ = add("Open Archive", #selector(openArchive))
        _ = add("Show Photos", #selector(openFolder))
        menu.addItem(.separator())
        _ = add("Capture Settings…", #selector(showSettings))
        _ = add("Claude Code Connection…", #selector(claudeClicked))
        menu.addItem(.separator())
        _ = add("Quit Rasat", #selector(quit), "q")
        statusItem.menu = menu
        captureMenuItem.state = Settings.captureOn ? .on : .off
    }

    @objc private func showWindow() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func openFolder() { NSWorkspace.shared.open(Store.frames) }

    /// The archive page the plugin writes; the folder until the first question is saved.
    @objc private func openArchive() { archiveWindow.show() }

    // MARK: camera picker

    private func reloadCameras() {
        let devices = Camera.devices()
        knownCameras = devices.map(\.uniqueID)
        cameraPopup.removeAllItems()
        if devices.isEmpty {
            cameraPopup.addItem(withTitle: "No camera")
            cameraPopup.isEnabled = false
            return
        }
        cameraPopup.isEnabled = true
        // Items are added to the menu directly: addItem(withTitle:) drops cameras of the same name.
        for d in devices {
            let item = NSMenuItem(title: d.localizedName, action: nil, keyEquivalent: "")
            item.representedObject = d.uniqueID
            cameraPopup.menu?.addItem(item)
        }
        let current = camera.deviceID ?? Camera.preferred()?.uniqueID
        if let i = devices.firstIndex(where: { $0.uniqueID == current }) { cameraPopup.selectItem(at: i) }
    }

    @objc private func cameraPicked() {
        guard let id = cameraPopup.selectedItem?.representedObject as? String, id != camera.deviceID else { return }
        Settings.cameraID = id
        Store.log("camera_picked", ["camera": cameraPopup.selectedItem?.title ?? ""])
        camera.reconnect()
        refresh()
    }

    // MARK: settings

    private func updateSettingLabels() {
        let on = Settings.captureOn
        captureSwitch.state = on ? .on : .off
        captureMenuItem?.state = on ? .on : .off
        captureTitle.textColor = on ? Theme.text : Theme.secondary
        captureSub.stringValue = on ? "Photos are taken while macOS Dictation is on"
                                    : "Messages go without photos. Claude can still look."
        firstField.show(String(format: "%.1f s", Settings.firstDelay), enabled: on)
        intervalField.show(String(format: "%.1f s", Settings.interval), enabled: on)
        attachField.show(Settings.attachCount == 1 ? "1 photo" : "\(Settings.attachCount) photos", enabled: on)
    }

    @objc private func captureSwitchChanged() { setCapture(captureSwitch.state == .on) }

    @objc private func toggleCapture() { setCapture(!Settings.captureOn) }

    /// From the switch, the menu bar, or the plugin's `set_capture` tool.
    private func setCapture(_ on: Bool) {
        guard on != Settings.captureOn else { return }
        Settings.captureOn = on
        Store.log(on ? "capture_on" : "capture_off")
        shotTimer?.invalidate()
        shotTimer = nil
        // Turned on in the middle of a dictation: start from the first photo.
        if on, mic.active { schedule(after: Settings.firstDelay) }
        updateSettingLabels()
        refresh()
        writeStatus()
    }

    @objc private func settingChanged() {
        Settings.firstDelay = firstField.stepper.doubleValue
        Settings.interval = intervalField.stepper.doubleValue
        Settings.attachCount = Int(attachField.stepper.doubleValue.rounded())
        updateSettingLabels()
        refresh()
        writeStatus()
        // Log once the arrows are let go, not on every auto-repeat step.
        settingsLogTimer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: false) { _ in Store.log("settings_changed", Settings.asFields) }
        RunLoop.main.add(t, forMode: .common)
        settingsLogTimer = t
    }

    // MARK: dictation and photos

    private func dictationChanged(_ on: Bool) {
        shotTimer?.invalidate()
        shotTimer = nil
        if on {
            shotsThisDictation = 0
            dictationStart = Date()
            var fields = Settings.asFields
            fields["microphones"] = mic.activeNames
            Store.log("dictation_started", fields)
            if Settings.captureOn { schedule(after: Settings.firstDelay) }
        } else {
            let seconds = dictationStart.map { -$0.timeIntervalSinceNow } ?? 0
            Store.log("dictation_ended", ["seconds": (seconds * 10).rounded() / 10, "photos": shotsThisDictation])
            dictationStart = nil
        }
        refresh()
    }

    /// One-shot timers, re-armed after each photo, so a stop in between cancels cleanly.
    private func schedule(after delay: TimeInterval) {
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self, self.mic.active, Settings.captureOn else { return }
            if self.capture(source: "dictation").url != nil { self.shotsThisDictation += 1 }
            self.schedule(after: Settings.interval)
        }
        RunLoop.main.add(t, forMode: .common)
        shotTimer = t
    }

    @objc private func takePhoto() { _ = capture(source: "manual") }

    /// Take one photo. `look` photos go to their own folder: Claude asked for them in the middle
    /// of a turn, so they belong to that turn and not to the user's next message.
    @discardableResult
    private func capture(source: String) -> (url: URL?, error: String?) {
        let reason: String? = camera.deviceName == nil ? "no_camera" : !camera.isReady ? "no_frames" : nil
        if let reason {
            Store.log("photo_failed", ["reason": reason, "source": source])
            return (nil, reason)
        }
        guard let url = camera.saveSnapshot(in: source == "look" ? Store.looks : Store.frames) else {
            Store.log("photo_failed", ["reason": "write_error", "source": source])
            return (nil, "write_error")
        }
        lastCapture = Date()
        Store.log("photo", ["file": url.lastPathComponent, "source": source])
        flashView.alphaValue = 0.7
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.35
            flashView.animator().alphaValue = 0
        }
        refresh()
        return (url, nil)
    }

    // MARK: requests from the plugin

    /// The plugin drops `<id>.json` into requests/; the answer goes to `<id>.done`.
    ///   {"action": "look"}                    take a photo now
    ///   {"action": "set", "capture": true}    switch capture while dictating on or off
    private func handleRequests() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: Store.requests, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension == "json" {
            let data = try? Data(contentsOf: file)
            try? fm.removeItem(at: file)
            let request = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
            var reply: [String: Any]
            switch request["action"] as? String {
            case "look":
                let shot = capture(source: "look")
                if let url = shot.url {
                    reply = ["ok": true, "file": url.path, "camera": camera.deviceName ?? "", "resolution": camera.frameSize]
                } else {
                    reply = ["ok": false, "error": shot.error ?? "unknown"]
                }
            case "set":
                if let on = request["capture"] as? Bool { setCapture(on) }
                reply = ["ok": true, "capture": Settings.captureOn]
            case "show":
                reply = show(request)
            case "grid":
                reply = grid(request)
            case "archive":
                archiveWindow.show()
                reply = ["ok": true]
            default:
                reply = ["ok": false, "error": "unknown_action"]
            }
            Store.writeJSON(reply, to: file.deletingPathExtension().appendingPathExtension("done"))
        }
    }

    // MARK: what Claude shows

    /// A photo with Claude's marks and words, put in the right half of the window.
    private func show(_ request: [String: Any]) -> [String: Any] {
        guard let path = request["photo"] as? String, FileManager.default.fileExists(atPath: path) else {
            return ["ok": false, "error": "no_photo"]
        }
        var marks = ((request["marks"] as? [[String: Any]]) ?? []).compactMap { Mark($0) }
        // Numbered points: a badge on the photo and a line with the same number beside it.
        var points: [Shown.Point] = []
        for d in (request["points"] as? [[String: Any]]) ?? [] {
            guard let line = d["text"] as? String, !line.isEmpty else { continue }
            let onPhoto = Mark(point: d, number: points.filter { $0.onPhoto }.count + 1)
            if let onPhoto { marks.append(onPhoto) }
            points.append(Shown.Point(text: line, color: Mark.color(d), onPhoto: onPhoto != nil))
        }
        let now = Date()
        let name = "\(day.string(from: now))_\(clock.string(from: now).replacingOccurrences(of: ":", with: "-"))-\(Int(now.timeIntervalSince1970 * 1000) % 1000)"
        let file = Store.shown.appendingPathComponent(name + ".jpg")
        guard Marks.render(photo: URL(fileURLWithPath: path), marks: marks, to: file) else {
            return ["ok": false, "error": "not_an_image"]
        }
        func string(_ key: String) -> String { (request[key] as? String) ?? "" }
        func number(_ key: String) -> Int { (request[key] as? NSNumber)?.intValue ?? 0 }
        let card = Shown(file: file, title: string("title"), caption: string("caption"), warning: string("warning"),
                         guide: string("guide"), points: points, step: number("step"), total: number("steps"), time: now)
        Store.writeJSON(["photo": path, "title": card.title, "caption": card.caption, "warning": card.warning,
                         "guide": card.guide, "step": card.step, "steps": card.total,
                         "points": request["points"] ?? [], "marks": request["marks"] ?? []],
                        to: Store.shown.appendingPathComponent(name + ".json"))
        Store.log("shown", ["file": file.lastPathComponent, "marks": marks.count, "points": points.count])
        showPanel.add(card)
        // The same picture with a grid on it, for Claude only: it checks its marks against the lines.
        let check = Store.check.appendingPathComponent(name + ".jpg")
        let checked = Marks.render(photo: URL(fileURLWithPath: path), marks: marks, to: check, grid: true)
        window.orderFrontRegardless()   // in front, without taking the keyboard from the terminal
        return checked ? ["ok": true, "file": file.path, "check": check.path] : ["ok": true, "file": file.path]
    }

    /// A photo with the coordinate grid on it, so Claude can read positions before it marks.
    private func grid(_ request: [String: Any]) -> [String: Any] {
        guard let path = request["photo"] as? String, FileManager.default.fileExists(atPath: path) else {
            return ["ok": false, "error": "no_photo"]
        }
        let file = Store.check.appendingPathComponent("grid-\(Int(Date().timeIntervalSince1970 * 1000)).jpg")
        guard Marks.render(photo: URL(fileURLWithPath: path), marks: [], to: file, grid: true) else {
            return ["ok": false, "error": "not_an_image"]
        }
        return ["ok": true, "file": file.path]
    }

    /// Answers nobody collected (the plugin timed out or was stopped).
    private func removeStaleReplies() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: Store.requests, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        for file in files where file.pathExtension != "json" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, -modified.timeIntervalSinceNow > 60 { try? fm.removeItem(at: file) }
        }
        // Grid pictures are read once, right after they are made.
        for file in (try? fm.contentsOfDirectory(at: Store.check, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, -modified.timeIntervalSinceNow > 600 { try? fm.removeItem(at: file) }
        }
    }

    // MARK: status

    private func tick() {
        let authorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        // No camera yet, or frames stopped: try again, at most every 8 s.
        if authorized, !camera.isReady, camera.secondsSinceReconnect > 8 { camera.reconnect() }
        if authorized, Camera.devices().map(\.uniqueID) != knownCameras { reloadCameras() }
        // Photos must match what the window shows: no mirroring in the preview.
        if let c = previewLayer.connection, c.isVideoMirroringSupported, c.isVideoMirrored || c.automaticallyAdjustsVideoMirroring {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = false
        }
        removeStaleReplies()
        refresh()
        writeStatus()
    }

    private func refresh() {
        let auth = AVCaptureDevice.authorizationStatus(for: .video)
        let ready = camera.isReady
        let dictating = ready && mic.active && Settings.captureOn

        if auth == .denied || auth == .restricted {
            showOverlay("No camera access", "System Settings → Privacy & Security → Camera → turn on Rasat")
            statusChip.set("No camera access", Theme.red)
        } else if auth == .notDetermined {
            showOverlay("Waiting for camera access", "Allow Rasat to use the camera")
            statusChip.set("Waiting for access", Theme.gray)
        } else if camera.deviceName == nil {
            showOverlay("No camera connected", "Plug in a camera and point it at your bench")
            statusChip.set("No camera", Theme.gray)
        } else if !ready {
            showOverlay("No picture from \(camera.deviceName ?? "the camera")", "Check that it is on and in webcam mode, or replug the cable")
            statusChip.set("No picture", Theme.amber)
        } else if !Settings.captureOn {
            dimView.isHidden = true
            statusChip.set("Capture off", Theme.gray)
        } else if dictating {
            dimView.isHidden = true
            statusChip.set("Dictating  ·  \(shotsThisDictation) photo\(shotsThisDictation == 1 ? "" : "s")", Theme.red)
        } else {
            dimView.isHidden = true
            statusChip.set("Ready", Theme.green)
        }
        frameBox.layer?.borderWidth = dictating ? 4 : 0
        shutter.isEnabled = ready
        // In its small place the live picture is only a picture: no controls, no text.
        shutter.isHidden = !dimView.isHidden || !liveIsLarge
        cameraPopup.superview?.isHidden = cameraPopup.numberOfItems == 0 || !cameraPopup.isEnabled || !liveIsLarge
        statusChip.isHidden = !liveIsLarge
        overlayTitle.superview?.isHidden = !liveIsLarge
        statusItem?.button?.appearsDisabled = !ready

        let prefix = day.string(from: Date())
        let today = (try? FileManager.default.contentsOfDirectory(atPath: Store.frames.path))?
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".jpg") }.count ?? 0
        let records = (try? FileManager.default.contentsOfDirectory(atPath: Store.archive.appendingPathComponent("records").path))?
            .filter { !$0.hasPrefix(".") }.count ?? 0
        var parts = ["\(today) photo\(today == 1 ? "" : "s") today", "\(records) question\(records == 1 ? "" : "s") archived"]
        if let lastCapture { parts.append("last photo \(clock.string(from: lastCapture))") }
        detailLabel.stringValue = parts.joined(separator: "   ·   ")
        refreshClaude()
        showPanel.setGuide(camera: ready ? camera.deviceName : nil, claude: installing ? nil : ClaudeLink.state)
    }

    private func showOverlay(_ title: String, _ sub: String) {
        overlayTitle.stringValue = title
        overlaySub.stringValue = sub
        dimView.isHidden = false
    }

    // MARK: Claude Code

    private func refreshClaude() {
        let state = ClaudeLink.state
        guard state != claudeState, !installing else { return }
        claudeState = state
        switch state {
        case .connected(let n):
            claudeChip.set(n == 1 ? "Claude Code connected" : "Claude Code  ·  \(n) sessions", Theme.green)
            claudeChip.toolTip = "Claude Code can see your bench"
        case .idle:
            claudeChip.set("Claude Code: no session open", Theme.gray)
            claudeChip.toolTip = "The plugin is installed. Open Claude Code to connect."
        case .notInstalled:
            claudeChip.set("Connect to Claude Code", Theme.amber)
            claudeChip.toolTip = "Install the Rasat plugin in Claude Code"
        }
    }

    @objc private func claudeClicked() {
        guard !installing else { return }
        showWindow()
        let alert = NSAlert()
        switch ClaudeLink.state {
        case .connected:
            alert.messageText = "Claude Code can see your bench"
            alert.informativeText = "Dictate a message in Claude Code: the photos taken while you talk go with it. "
                + "Claude can also take a photo on its own when it needs a fresh look."
            alert.addButton(withTitle: "OK")
        case .idle:
            alert.messageText = "No Claude Code session is open"
            alert.informativeText = "The plugin is installed. Start Claude Code, or run /reload-plugins in an open session, "
                + "and this turns green."
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Install Again")
        case .notInstalled:
            alert.messageText = "Connect Rasat to Claude Code?"
            alert.informativeText = "This installs the Rasat plugin in Claude Code. The plugin sends your bench photos "
                + "with your messages and lets Claude take a photo when it needs one. It does nothing while this app is closed."
            alert.addButton(withTitle: "Install Plugin")
            alert.addButton(withTitle: "Cancel")
        }
        let state = ClaudeLink.state
        alert.beginSheetModal(for: window) { [weak self] response in
            let first = response == .alertFirstButtonReturn
            if (state == .notInstalled && first) || (state == .idle && !first) { self?.installPlugin() }
        }
    }

    private func installPlugin() {
        installing = true
        claudeChip.set("Installing plugin…", Theme.gray)
        ClaudeLink.install { [weak self] ok, message in
            guard let self else { return }
            self.installing = false
            self.claudeState = nil
            self.refreshClaude()
            let alert = NSAlert()
            alert.alertStyle = ok ? .informational : .warning
            alert.messageText = ok ? "Plugin installed" : "The plugin was not installed"
            alert.informativeText = message
            alert.beginSheetModal(for: self.window)
        }
    }

    /// Heartbeat for the plugin. `camera` is empty when no camera is open. The settings tell the
    /// plugin how many photos to attach and go into each archive record.
    private func writeStatus() {
        var status = Settings.asFields
        status["pid"] = Int(ProcessInfo.processInfo.processIdentifier)
        status["heartbeat"] = Int(Date().timeIntervalSince1970)
        status["version"] = version
        status["camera"] = camera.deviceName ?? ""
        status["camera_ok"] = camera.isReady
        status["resolution"] = camera.frameSize
        status["dictating"] = mic.active
        Store.writeJSON(status, to: Store.status)
    }
}
