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

// Draws the (always two-line) title vertically centered in its frame. The stock NSStatusBarButton
// cell anchors a multi-line title to the top of the bar; this recenters it so the two-row title
// sits in the middle instead of leaving a gap underneath.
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
    private var groupItems: [NSMenuItem] = []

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
        headerItem = nil; statusRow = nil
        statRows.removeAll(); groupItems.removeAll()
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
        for (index, group) in TaskbarStat.barGroups.enumerated() {
            let item = NSMenuItem(title: group.title, action: #selector(toggleGroup(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = .off
            menu.addItem(item)
            groupItems.append(item)
        }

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
        // The title is always two rows (lights + pairs); let the button cell render both lines.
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

    // One toggle drives a whole group — a pair adds/removes both of its stats together — which is
    // what keeps the menu short as the stat count grows.
    @objc private func toggleGroup(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < TaskbarStat.barGroups.count else { return }
        let ids = TaskbarStat.barGroups[sender.tag].stats.map { $0.rawValue }
        var set = model.config.taskbarStats
        if ids.allSatisfy({ set.contains($0) }) { ids.forEach { set.remove($0) } } else { ids.forEach { set.insert($0) } }
        model.config.taskbarStats = set
        tick()
    }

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
        // always shrink when the layout narrows (e.g. a group toggled off), which would leave the
        // content left-aligned in an over-wide item. The title is fixed-width, so this is stable
        // and does not jitter as values change.
        statusItem?.button?.sizeToFit()

        let version = model.engineVersion ?? "not installed"
        headerItem?.title = "SplashGUI · engine \(version)"
        statusRow?.title = statusLine()

        // The drop-down carries the full-value detail for every stat NOT in the title, so a
        // stat always lives in exactly one place (bar or menu) and none is ever hidden.
        for (stat, row) in statRows {
            let inBar = bar.contains(stat)
            // `status` is carried by the serve light + the status line at the top of the menu, so
            // its per-stat detail row is never shown.
            row.isHidden = inBar || stat == .status
            if !inBar && stat != .status { row.title = "\(stat.label) — \(value(for: stat))" }
        }
        for (index, item) in groupItems.enumerated() {
            item.state = TaskbarStat.barGroups[index].stats.allSatisfy { bar.contains($0) } ? .on : .off
        }
    }

    // The menu-bar title. Always two rows: a leading lights cell (serve light = engine phase on
    // top, memory-pressure light below) followed by one cell per enabled group. A pair fills both
    // rows (first stat on top, second below); a single fills the top row and leaves the bottom
    // blank. Every cell is padded to a fixed width and the font is monospaced, so the rows line up
    // column for column and the bar never reflows as values change. The two lights are permanent —
    // they are the widget's identity, not a toggleable stat.
    private func headline(bar: Set<TaskbarStat>) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
        let para = NSMutableParagraphStyle()
        para.maximumLineHeight = 11; para.minimumLineHeight = 11

        // Leading lights cell (always present): serve light top, memory-pressure light bottom.
        var topCells = ["●"]
        var bottomCells = ["●"]

        for group in TaskbarStat.barGroups {
            // Every cell is laid out at its GROUP's fixed width (widest possible token, see
            // TaskbarStats.fieldWidth) — not the pair's current content — so columns align across
            // rows and across groups whatever values or enabled-groups change.
            let w = TaskbarStat.fieldWidth(for: group)
            switch group {
            case let .pair(a, b):
                let ta = bar.contains(a) ? token(a) : ""
                let tb = bar.contains(b) ? token(b) : ""
                if ta.isEmpty && tb.isEmpty { continue }
                topCells.append(padEnd(ta, w))
                bottomCells.append(padEnd(tb, w))
            case let .single(a):
                guard bar.contains(a) else { continue }
                topCells.append(padEnd(token(a), w))
                bottomCells.append(String(repeating: " ", count: w))
            }
        }

        let topLine = topCells.joined(separator: "  ")
        let bottomLine = bottomCells.joined(separator: "  ")
        let full = topLine + "\n" + bottomLine

        let attr = NSMutableAttributedString(string: full, attributes: [.font: font, .paragraphStyle: para])
        // Line 1 glyph 0 = serve light; line 2 glyph 0 = memory-pressure light.
        attr.addAttribute(.foregroundColor, value: phaseColor(), range: NSRange(location: 0, length: 1))
        let memIndex = (topLine + "\n").utf16.count
        attr.addAttribute(.foregroundColor, value: memPressureColor(), range: NSRange(location: memIndex, length: 1))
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

    // Memory-pressure light (sits under the serve light): green = comfortable, yellow = under
    // pressure, red = swapping hard. Reads macmon's memory-pressure percent and swap usage; gray
    // when the hardware sampler has no sample yet (off / starting / unavailable) so it never
    // falsely reads green.
    private func memPressureColor() -> NSColor {
        guard let m = model.hardware.latest?.memory else { return .systemGray }
        let swapGiB = Double(m.swapUsage) / 1_073_741_824
        let pressure = m.pressurePercent ?? 0
        if pressure >= 80 || swapGiB >= 4 { return .systemRed }
        if pressure >= 50 || swapGiB >= 1 { return .systemYellow }
        return .systemGreen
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
        case .memory:
            guard let s = model.hardware.latest else { return hardwareState() }
            let used = Double(s.memory.ramUsage) / 1_073_741_824
            let total = Double(s.memory.ramTotal) / 1_073_741_824
            let swap = Double(s.memory.swapUsage) / 1_073_741_824
            let p = s.memory.pressurePercent.map { " · pressure \($0)%" } ?? ""
            return String(format: "%.1f of %.0f GiB · swap %.1f GiB", used, total, swap) + p
        }
    }

    // Fixed-width value for the menu-bar title — every numeral right-aligned in a set digit count,
    // space-padded (not zero-padded, so small values read cleanly at the bar's tiny size) so the
    // title width stays constant as values change (paired with the monospaced title font). Idle /
    // no-sample reads as a bare digit; the full state text ("off", "unavailable") lives in the
    // drop-down rows via value(for:).
    private func barValue(for stat: TaskbarStat) -> String {
        switch stat {
        case .status:
            return ""
        case .prefill:
            return pad(model.currentStage == .prefill ? Int(model.prefillGaugeValue ?? 0) : 0, 3)
        case .decode:
            return pad(model.currentStage == .decode ? Int(model.decodeGaugeValue ?? 0) : 0, 4)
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
            return String(format: "%5.1fW", model.hardware.latest?.allPower ?? 0)
        case .cpu:
            return pad(Int((model.hardware.latest?.cpuActiveRatio ?? 0) * 100), 3) + "%"
        case .gpu:
            return pad(Int((model.hardware.latest?.gpuScaledRatio ?? 0) * 100), 3) + "%"
        case .temp:
            guard let s = model.hardware.latest else { return pad(0, 3) + "°" }
            return pad(Int(max(s.temp.cpuTempAvg ?? 0, s.temp.gpuTempAvg ?? 0)), 3) + "°"
        case .fans:
            if let fan = model.hardware.latest?.fans?.first { return pad(fan.rpm, 4) }
            if let pct = model.hardware.latest?.batteryPercent { return pad(pct, 4) }
            return pad(0, 4)
        case .memory:
            guard let s = model.hardware.latest else { return pad(0, 3) + "G" }
            return pad(Int(s.memory.ramUsage >> 30), 3) + "G"
        }
    }

    // Right-align an Int in a `width`-char field, space-padded (grows past it only if the value
    // exceeds the field). Spaces not zeros: at the bar's tiny point size a real digit and a pad
    // glyph stay the same advance under the monospaced font, so width is still fixed but idle
    // values read as " 42" rather than "0042".
    private func pad(_ v: Int, _ width: Int) -> String { String(format: "%\(width)d", max(0, v)) }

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
