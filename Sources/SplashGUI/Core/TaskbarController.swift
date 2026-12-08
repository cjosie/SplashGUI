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
            // Every cell is exactly TaskbarStat.cellWidth chars — uniform across groups, so the
            // title is one aligned grid no matter which groups are enabled (per-group widths left
            // cells of different lengths side by side, which read as misaligned). A stat whose
            // data does not exist right now COLLAPSES: its cell is skipped and the remaining
            // cells shift left (sizeToFit re-fits the item), so the bar only spends space on
            // readouts that mean something at this moment.
            let w = TaskbarStat.cellWidth
            let blank = String(repeating: " ", count: w)
            switch group {
            case .pdStack:
                // The leading column (owner): prefill/decode TAG-TEAM the top row by stage — the
                // row the engine indicator lives in — and GPU reads on the bottom. While no stage
                // is active the top row holds a "P/D" placeholder that shuffles to real values as
                // requests arrive. The cell collapses only when nothing in it can render at all.
                guard bar.contains(.prefill) || bar.contains(.decode) || bar.contains(.gpu)
                else { continue }
                let showPre = hasData(.prefill)
                let showDec = hasData(.decode)
                let showGpu = hasData(.gpu)
                if !showPre && !showDec && !showGpu { continue }
                let top = showPre ? token(.prefill) : (showDec ? token(.decode) : "P/D")
                topCells.append(padEnd(top, w))
                bottomCells.append(padEnd(showGpu ? token(.gpu) : blank, w))
            case let .pair(a, b):
                let showA = bar.contains(a) && hasData(a)
                let showB = bar.contains(b) && hasData(b)
                if !showA && !showB { continue }
                topCells.append(padEnd(showA ? token(a) : blank, w))
                bottomCells.append(padEnd(showB ? token(b) : blank, w))
            case let .single(a):
                guard bar.contains(a), hasData(a) else { continue }
                topCells.append(padEnd(token(a), w))
                bottomCells.append(blank)
            }
        }

        // One space between cells (owner: two read as ~4 at the bar's size — the cells are
        // already right-padded to cellWidth, so the gap only needs to separate, not breathe).
        let topLine = topCells.joined(separator: " ")
        let bottomLine = bottomCells.joined(separator: " ")
        let full = topLine + "\n" + bottomLine

        let attr = NSMutableAttributedString(string: full, attributes: [.font: font, .paragraphStyle: para])
        // Line 1 glyph 0 = serve light; line 2 glyph 0 = memory-pressure light.
        attr.addAttribute(.foregroundColor, value: phaseColor(), range: NSRange(location: 0, length: 1))
        let memIndex = (topLine + "\n").utf16.count
        attr.addAttribute(.foregroundColor, value: memPressureColor(), range: NSRange(location: memIndex, length: 1))
        return attr
    }

    // The collapse rule for one stat, fed from live state — TaskbarStat.hasData owns the logic.
    private func hasData(_ stat: TaskbarStat) -> Bool {
        TaskbarStat.hasData(
            stat,
            serverReady: model.phase == .ready,
            statusPresent: model.status != nil,
            currentStageIsPrefill: model.currentStage == .prefill,
            currentStageIsDecode: model.currentStage == .decode,
            ttft: model.lastRequestTTFT,
            hardwareSampled: model.hardware.latest != nil)
    }

    // Plain (unstyled) token text for a stat in the bar; the dot is colored after assembly.
    // Grid layout inside the cell: prefix in column 1, raw value right-aligned into its numeric
    // field, unit suffix hugging the right edge, right-padded to `cellWidth` — every token lands
    // on the same columns whatever stat sits beside it.
    private func token(_ stat: TaskbarStat) -> String {
        if stat == .status { return "●" }
        var value = barValue(for: stat)
        // The field is the grid's alignment unit: a value longer than it (1000+ tok/s decode,
        // 1000+ ms TTFT) is compacted so EVERY cell keeps its columns — the dropdown carries
        // full precision for anything not in the bar.
        if stat == .decode, let tps = Int(value), tps >= 1000 {
            value = String(format: "%.1fk", Double(tps) / 1000)
        }
        if stat == .ttft, let ms = Int(value), ms >= 1000 { value = "999" }
        // Uniform cell: prefix + right-aligned field + unit, right-padded to cellWidth. Every
        // numeric column therefore lands on the same character position whatever sits beside it.
        let cell = stat.barLabel
            + String(repeating: " ", count: max(0, stat.numericField - value.count))
            + value + stat.unit
        return padEnd(cell, TaskbarStat.cellWidth)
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

    // Memory-pressure light (sits under the serve light): green = normal, yellow = warn, red =
    // critical — macmon's pressure_level, the kernel notify state Activity Monitor shows. NOT
    // pressure_percent: that field is RAM USAGE percent and reads ~71% on a healthy machine
    // (owner caught this light yellow while both Activity Monitor and Vorssaint read normal).
    // Swap usage rides along as a coarse secondary signal; gray when there is no sample yet so
    // the light never falsely reads green.
    private func memPressureColor() -> NSColor {
        guard let m = model.hardware.latest?.memory else { return .systemGray }
        if let level = m.pressureLevel {
            switch level {
            case 0: return .systemGreen
            case 1: return .systemYellow
            default: return .systemRed
            }
        }
        // Older macmon without the field: fall back to swap only (usage percent is not pressure).
        let swapGiB = Double(m.swapUsage) / 1_073_741_824
        if swapGiB >= 4 { return .systemRed }
        if swapGiB >= 1 { return .systemYellow }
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
            // "RAM x%" not "pressure x%": macmon's pressure_percent is usage percent — calling
            // it pressure next to a green light read as a contradiction (owner).
            let p = s.memory.pressurePercent.map { " · RAM \($0)%" } ?? ""
            return String(format: "%.1f of %.0f GiB · swap %.1f GiB", used, total, swap) + p
        }
    }

    // Raw value for the menu-bar title — NO padding and NO unit suffix here: the controller lays
    // each token out on the uniform grid (prefix, right-aligned numeric field, unit), so the
    // widths live in TaskbarStat.numericField/unit, not baked into the string. Idle / no-sample
    // reads as a bare digit; the full state text ("off", "unavailable") lives in the drop-down
    // rows via value(for:).
    private func barValue(for stat: TaskbarStat) -> String {
        switch stat {
        case .status:
            return ""
        case .prefill:
            return "\(model.currentStage == .prefill ? Int(model.prefillGaugeValue ?? 0) : 0)"
        case .decode:
            return "\(model.currentStage == .decode ? Int(model.decodeGaugeValue ?? 0) : 0)"
        case .context:
            return "\(Int(model.lastContextUsedTokens ?? 0) / 1000)"
        case .ttft:
            return "\(Int(model.lastRequestTTFT ?? 0))"
        case .scheduler:
            let total = model.status.map { ($0.queued ?? 0) + ($0.prefilling ?? 0) + ($0.decoding ?? 0) } ?? 0
            return "\(total)"
        case .cacheHit:
            return "\(Int((model.status?.cacheHitRate ?? 0) * 100))"
        case .power:
            return String(format: "%.1f", model.hardware.latest?.allPower ?? 0)
        case .cpu:
            return "\(Int((model.hardware.latest?.cpuActiveRatio ?? 0) * 100))"
        case .gpu:
            return "\(Int((model.hardware.latest?.gpuScaledRatio ?? 0) * 100))"
        case .temp:
            guard let s = model.hardware.latest else { return "0" }
            return "\(Int(max(s.temp.cpuTempAvg ?? 0, s.temp.gpuTempAvg ?? 0)))"
        case .fans:
            if let fan = model.hardware.latest?.fans?.first { return "\(fan.rpm)" }
            if let pct = model.hardware.latest?.batteryPercent { return "\(pct)" }
            return "0"
        case .memory:
            guard let s = model.hardware.latest else { return "0" }
            return "\(Int(s.memory.ramUsage >> 30))"
        }
    }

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
