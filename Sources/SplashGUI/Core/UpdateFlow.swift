import AppKit

// The update flow's floating surfaces (owner backlog, session 20): the menu-bar path used to
// download invisibly -- progress lived only in the ⚙, pane -- never asked to restart when that
// pane was closed, and its relaunch was a no-op because LaunchServices still saw the
// terminating app as running. AppModel's step watcher drives all three from here; the HUD is
// gated off under SPLASHGUI_TEST like every other destructive-at-init path.

final class UpdateHUDController {
    private let panel: NSPanel
    private let status: NSTextField
    private let bar: NSProgressIndicator
    private var currentStep: AppUpdater.Step = .idle

    init() {
        status = NSTextField(labelWithString: "")
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        bar = NSProgressIndicator()
        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 100
        bar.doubleValue = 0
        let title = NSTextField(labelWithString: "Updating SplashGUI")
        title.font = .boldSystemFont(ofSize: 12)
        let stack = NSStackView(views: [title, status, bar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bar.widthAnchor.constraint(equalToConstant: 288),
        ])
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 96),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.contentView = stack
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.center()
    }

    func show(step: AppUpdater.Step, progress: Double) {
        currentStep = step
        render(progress: progress)
        bar.isHidden = step != .downloading
        panel.orderFrontRegardless()
    }

    func setProgress(_ progress: Double) {
        // Re-render the text too: it carries the percentage during download, and the step and
        // progress sinks deliver as separate async Tasks -- a text rendered once at show() would
        // freeze at whatever stale mirror value that Task saw.
        render(progress: progress)
    }

    private func render(progress: Double) {
        status.stringValue = Self.statusText(step: currentStep, progress: progress)
        bar.doubleValue = progress * 100
    }

    func hide() {
        panel.orderOut(nil)
    }

    // Same wording the ⚙, pane's inline status uses -- one vocabulary for both surfaces.
    static func statusText(step: AppUpdater.Step, progress: Double) -> String {
        switch step {
        case .downloading: return "Downloading… \(Int(progress * 100))%"
        case .verifying: return "Verifying checksum…"
        case .staging: return "Preparing update…"
        case .installing: return "Installing…"
        default: return ""
        }
    }
}

// The restart pair, moved out of AppSettingsView so the global step watcher can prompt from
// any entry point (the pane's own buttons call these too).

func promptRestart() {
    let alert = NSAlert()
    alert.messageText = "Restart SplashGUI to finish the update?"
    alert.informativeText = "The new version is installed. Restarting stops the server and reloads the model; in-flight requests are lost. Choose Later to restart the app yourself."
    alert.addButton(withTitle: "Restart now")
    alert.addButton(withTitle: "Later")
    if alert.runModal() == .alertFirstButtonReturn { restartApp() }
}

func restartApp() {
    // Terminate FIRST: willTerminate's config flush must land before the new instance loads
    // config.json. The relaunch waits for THIS process to actually exit before `open`:
    // willTerminate drains the engine synchronously (up to the ~8 s kill grace), so any fixed
    // delay would open the new instance while the old one still owns the port. (An immediate
    // open is also eaten by LaunchServices while the app is still registered as running --
    // owner: the dead dock icon after an update.) The 30 s cap bounds a hung termination;
    // past it we open anyway -- best-effort relaunch beats a dead icon.
    let pid = ProcessInfo.processInfo.processIdentifier
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/sh")
    proc.arguments = ["-c",
                      "i=0; while kill -0 \"$1\" 2>/dev/null && [ \"$i\" -lt 150 ]; do sleep 0.2; i=$((i+1)); done; exec /usr/bin/open \"$2\"",
                      "sh", String(pid), Bundle.main.bundleURL.path]
    do { try proc.run() }
    catch {
        // /bin/sh spawn failed (theoretical): a direct launch may still be swallowed by
        // LaunchServices while we exit, but best-effort beats the dead icon.
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                                           configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }
    NSApp.terminate(nil)
}
