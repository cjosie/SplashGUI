import AppKit

// Menu bar readout (the taskbar widget): an NSStatusItem whose title shows a compact token for
// each stat kept in the bar, and whose drop-down shows the full value of every stat not in the
// bar — so each stat lives in exactly one place and the title stays narrow enough to render. Pure display — the
// widget reads AppModel's @Published state and HardwareSampler's latest sample and can never
// launch or install macmon (hardware consent stays on the Status tab).
//
// Lifecycle: created in AppModel.init (inert in the headless harness, where NSApp is nil),
// shown when config.taskbarEnabled is true, destroyed on toggle-off and at quit. The menu
// is built once (fixed rows) and retitled each tick — no per-second menu reconstruction,
// and no re-adding items while the user has it open.

// Draws a (possibly two-line) title vertically centered in its frame. The stock NSStatusBarButton
// cell anchors a multi-line title to the top of the bar; this recenters it so stacked mode sits
// in the middle instead of leaving a gap underneath.
final class CenteredStatusCell: NSButtonCell {
    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
        let h = title.size().height
        let centered = NSRect(x: frame.minX, y: frame.midY - h / 2, width: frame.width, height: h)
        return super.drawTitle(title, withFrame: centered, in: controlView)
    }
}

@MainActor
final class TaskbarController: NSObject {
    private let model: AppModel
    private var statusItem: NSStatusItem?
    private var menu: NSMenu?
    private var timer: Timer?

    private var headerItem: NSMenuItem?
    private var statusRow: NSMenuItem?
    private var statRows: [TaskbarStat: NSMenuItem] = [:]
    private var toggleItems: [TaskbarStat: NSMenuItem] = [:]
    private var stackItem: NSMenuItem?

    init(model: AppModel) { self.model = model }

    // The headless harness constructs AppModel with no NSApplication; never build one there.
    private var available: Bool { NSApp != nil }

    func applyEnabled() {
        guard available, model.config.taskbarEnabled else { destroy(); return }
        if statusItem == nil { build() }
        tick()
    }

    func destroy() {
        timer?.invalidate(); timer = nil
        statusItem?.menu = nil
        statusItem = nil
        menu = nil
        headerItem = nil; statusRow = nil; stackItem = nil
        statRows.removeAll(); toggleItems.removeAll()
    }

    private func build() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.autoenablesItems = false

        let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        headerItem = header

        let statusRow = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        statusRow.isEnabled = false
        menu.addItem(statusRow)
        self.statusRow = statusRow

        menu.addItem(.separator())

        for stat in TaskbarStat.allCases {
            let row = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            row.isEnabled = false
            menu.addItem(row)
            statRows[stat] = row
        }

        menu.addItem(.separator())
        let configHeader = NSMenuItem(title: "Show in the bar", action: nil, keyEquivalent: "")
        configHeader.isEnabled = false
        menu.addItem(configHeader)
        for stat in TaskbarStat.allCases {
            let item = NSMenuItem(title: stat.label, action: #selector(toggleStat(_:)), keyEquivalent: "")
            item.target = self
            item.tag = 0
            item.state = .on
            item.representedObject = stat
            menu.addItem(item)
            toggleItems[stat] = item
        }

        menu.addItem(.separator())
        let stackItem = NSMenuItem(title: "Stack pairs (2 rows)", action: #selector(toggleStack), keyEquivalent: "")
        stackItem.target = self
        menu.addItem(stackItem)
        self.stackItem = stackItem

        menu.addItem(.separator())
        let offItem = NSMenuItem(title: "Disable taskbar widget", action: #selector(disableWidget), keyEquivalent: "")
        offItem.target = self
        menu.addItem(offItem)
        let openItem = NSMenuItem(title: "Open SplashGUI", action: #selector(openApp), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)
        let quitItem = NSMenuItem(title: "Quit SplashGUI", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        item.button?.title = ""
        // The stock status-bar cell top-anchors a two-line title, leaving a gap at the bottom of
        // the bar in stacked mode. Swap in a cell that draws the title vertically centered.
        let titleCell = CenteredStatusCell(textCell: "")
        titleCell.isBordered = false
        item.button?.cell = titleCell
        // Stacked mode puts a newline in the title; let the button cell render both lines.
        titleCell.wraps = true
        titleCell.isScrollable = false
        titleCell.lineBreakMode = .byWordWrapping
        self.statusItem = item
        self.menu = menu

        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    @objc private func toggleStat(_ sender: NSMenuItem) {
        guard let stat = sender.representedObject as? TaskbarStat else { return }
        var set = model.config.taskbarStats
        if set.contains(stat.rawValue) { set.remove(stat.rawValue) } else { set.insert(stat.rawValue) }
        model.config.taskbarStats = set
        tick()
    }

    @objc private func toggleStack() { model.config.taskbarStacked.toggle() }

    @objc private func disableWidget() { model.config.taskbarEnabled = false }

    @objc private func openApp() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.isVisible }?.makeKeyAndOrderFront(nil)
    }

    @objc private func quitApp() { NSApp.terminate(nil) }

    // Retitle the headline + every row from the model's current state. Called on build, on
    // config change, and once a second from the timer.
    func tick() {
        guard statusItem != nil, menu != nil else { return }
        let bar = TaskbarStat.parse(model.config.taskbarStats)

        statusItem?.button?.attributedTitle = headline(bar: bar)
        // Re-fit the item to the current title: variableLength grows for a wide title but does not
        // always shrink when the layout narrows (e.g. stack toggled off then back on), which would
        // leave the content left-aligned in an over-wide item. The title is fixed-width, so this
        // is stable and does not jitter as values change.
        statusItem?.button?.sizeToFit()

        let version = model.engineVersion ?? "not installed"
        headerItem?.title = "SplashGUI · engine \(version)"
        statusRow?.title = statusLine()

        // The drop-down carries the full-value detail for every stat NOT in the title, so a
        // stat always lives in exactly one place (bar or menu) and none is ever hidden.
        for (stat, row) in statRows {
            let inBar = bar.contains(stat)
            row.isHidden = inBar
            if !inBar { row.title = "\(stat.label) — \(value(for: stat))" }
        }
        for (stat, item) in toggleItems {
            item.state = bar.contains(stat) ? .on : .off
        }
        stackItem?.state = model.config.taskbarStacked ? .on : .off
    }

    // The menu-bar title. Unstacked: one line, every kept stat as a fixed-width token. Stacked:
    // each defined pair collapses into a two-row cell (top / bottom) so the bar is roughly half as
    // wide. Stacked uses a fully monospaced font (every glyph the same advance, not just digits) and
    // pads each pair cell to its longer row, so the two rows line up column for column. `status` is
    // always a single-line colored dot.
    private func headline(bar: Set<TaskbarStat>) -> NSAttributedString {
        let stacked = model.config.taskbarStacked
        let font = NSFont.monospacedSystemFont(ofSize: stacked ? 9 : 0, weight: .regular)
        let para = NSMutableParagraphStyle()
        if stacked { para.maximumLineHeight = 11; para.minimumLineHeight = 11 }
        let kept = TaskbarStat.allCases.filter { bar.contains($0) }
        let list = kept.isEmpty ? [TaskbarStat.status] : kept

        var cells: [(top: String, bottom: String)] = []
        var consumed = Set<TaskbarStat>()
        for stat in list where !consumed.contains(stat) {
            if stacked, let partner = TaskbarStat.stackPairs.first(where: { $0.0 == stat && list.contains($0.1) })?.1 {
                consumed.insert(partner)
                let t = token(stat), b = token(partner)
                let w = max(t.count, b.count)
                cells.append((padEnd(t, w), padEnd(b, w)))
            } else {
                let t = token(stat)
                cells.append((t, stacked ? String(repeating: " ", count: t.count) : ""))
            }
        }
        let full = stacked
            ? cells.map(\.top).joined(separator: "  ") + "\n" + cells.map(\.bottom).joined(separator: "  ")
            : cells.map(\.top).joined(separator: "  ")

        let attr = NSMutableAttributedString(string: full, attributes: [.font: font, .paragraphStyle: para])
        if let r = full.range(of: "●") {
            attr.addAttribute(.foregroundColor, value: phaseColor(), range: NSRange(r, in: full))
        }
        return attr
    }

    // Plain (unstyled) token text for a stat in the bar; the dot is colored after assembly.
    private func token(_ stat: TaskbarStat) -> String {
        stat == .status ? "●" : stat.barLabel + barValue(for: stat)
    }

    private func padEnd(_ s: String, _ width: Int) -> String {
        s.count >= width ? s : s + String(repeating: " ", count: width - s.count)
    }

    private func phaseColor() -> NSColor {
        switch model.phase {
        case .ready: return .systemGreen
        case .starting, .stopping: return .systemYellow
        case .exited, .stopped: return .systemRed
        }
    }

    private func statusLine() -> String {
        switch model.phase {
        case .ready:
            let m = model.effectiveModel ?? model.effectiveModelID
            if let launched = model.launchedRunConfig {
                let host = MachineInfo.effectiveHost(lanEnabled: launched.lanAccess)
                return "Ready · \(m) · \(host):\(launched.port)"
            }
            return "Ready · \(m)"
        case .starting: return "Starting…"
        case .stopping: return "Stopping…"
        case .exited(let why): return "Exited: \(why)"
        case .stopped:
            if let err = model.lastError { return "Stopped: \(err)" }
            return "Stopped"
        }
    }

    private func value(for stat: TaskbarStat) -> String {
        switch stat {
        case .status:
            return statusLine()
        case .prefill:
            return model.currentStage == .prefill ? fmtTps(model.prefillGaugeValue ?? 0) : "–"
        case .decode:
            return model.currentStage == .decode ? fmtTps(model.decodeGaugeValue ?? 0) : "–"
        case .context:
            guard let frac = model.lastContextUsedFraction else { return "–" }
            let tok = model.lastContextUsedTokens
            if let t = tok { return String(format: "%.0f%% · %dK tok", frac * 100, t / 1000) }
            return String(format: "%.0f%%", frac * 100)
        case .ttft:
            guard let ms = model.lastRequestTTFT else { return "–" }
            return String(format: "%.0f ms", ms)
        case .scheduler:
            guard let snap = model.status else { return "–" }
            let total = (snap.queued ?? 0) + (snap.prefilling ?? 0) + (snap.decoding ?? 0)
            return "\(total) (\(snap.queued ?? 0)q · \(snap.prefilling ?? 0)p · \(snap.decoding ?? 0)d)"
        case .cacheHit:
            guard let rate = model.status?.cacheHitRate else { return "–" }
            return String(format: "%.0f%%", rate * 100)
        case .power:
            guard let s = model.hardware.latest else { return hardwareState() }
            return String(format: "%.1f W", s.allPower)
        case .cpu:
            guard let s = model.hardware.latest else { return hardwareState() }
            return String(format: "%.0f%%", s.cpuActiveRatio * 100)
        case .gpu:
            guard let s = model.hardware.latest else { return hardwareState() }
            return String(format: "%.0f%%", s.gpuScaledRatio * 100)
        case .temp:
            guard let s = model.hardware.latest else { return hardwareState() }
            let hot = max(s.temp.cpuTempAvg ?? 0, s.temp.gpuTempAvg ?? 0)
            guard hot > 0 else { return "–" }
            return String(format: "%.0f °C", hot)
        case .fans:
            guard let s = model.hardware.latest else { return hardwareState() }
            if let fan = s.fans?.first { return "\(fan.rpm) rpm" }
            if let pct = s.batteryPercent { return "\(pct)%" }
            return "–"
        }
    }

    // Fixed-width value for the menu-bar title — every numeral zero-padded to a set digit count so
    // the title width stays constant as values change (paired with the monospaced-digit title
    // font). Idle / no-sample reads as zeros; the full state text ("off", "unavailable") lives in
    // the drop-down rows via value(for:).
    private func barValue(for stat: TaskbarStat) -> String {
        switch stat {
        case .status:
            return ""
        case .prefill:
            return pad(model.currentStage == .prefill ? Int(model.prefillGaugeValue ?? 0) : 0, 3)
        case .decode:
            return pad(model.currentStage == .decode ? Int(model.decodeGaugeValue ?? 0) : 0, 3)
        case .context:
            return pad(Int(model.lastContextUsedTokens ?? 0) / 1000, 4) + "K"
        case .ttft:
            return pad(Int(model.lastRequestTTFT ?? 0), 4) + "ms"
        case .scheduler:
            let total = model.status.map { ($0.queued ?? 0) + ($0.prefilling ?? 0) + ($0.decoding ?? 0) } ?? 0
            return pad(total, 3)
        case .cacheHit:
            return pad(Int((model.status?.cacheHitRate ?? 0) * 100), 3) + "%"
        case .power:
            return String(format: "%05.1fW", model.hardware.latest?.allPower ?? 0)
        case .cpu:
            return pad(Int((model.hardware.latest?.cpuActiveRatio ?? 0) * 100), 3) + "%"
        case .gpu:
            return pad(Int((model.hardware.latest?.gpuScaledRatio ?? 0) * 100), 3) + "%"
        case .temp:
            guard let s = model.hardware.latest else { return "000°" }
            return pad(Int(max(s.temp.cpuTempAvg ?? 0, s.temp.gpuTempAvg ?? 0)), 3) + "°"
        case .fans:
            if let fan = model.hardware.latest?.fans?.first { return pad(fan.rpm, 4) }
            if let pct = model.hardware.latest?.batteryPercent { return pad(pct, 4) }
            return "0000"
        }
    }

    // Zero-pad an Int to `width` digits (grows past it only if the value exceeds the field).
    private func pad(_ v: Int, _ width: Int) -> String { String(format: "%0\(width)d", max(0, v)) }

    private func hardwareState() -> String {
        switch model.hardware.state {
        case .stopped: return "off"
        case .starting: return "starting…"
        case .failed: return "unavailable"
        case .running: return "–"
        }
    }

    private func fmtTps(_ v: Double) -> String {
        v >= 1000 ? String(format: "%.1fk tok/s", v / 1000) : String(format: "%.0f tok/s", v)
    }
}
