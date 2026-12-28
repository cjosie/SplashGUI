import AppKit

// Menu bar readout (the taskbar widget): an NSStatusItem whose title shows a compact token for
// each stat kept in the bar, and whose drop-down pairs that title with a fixed two-column
// readout dashboard (engine stats left, hardware + config rows right) plus the bar toggles.
// Pure display -- the widget reads AppModel's @Published state and HardwareSampler's latest
// sample and can never launch or install macmon (hardware consent stays on the Status tab).
//
// Lifecycle: created in AppModel.init (inert in the headless harness, where NSApp is nil),
// shown when config.taskbarEnabled is true, destroyed on toggle-off and at quit. The menu
// is built once (fixed rows) and retitled each tick -- no per-second menu reconstruction,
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

// A non-interactive menu row: full-strength menu text, inert to the mouse. The stock routes
// both fail the owner's ask -- disabled items grey out even with attributed titles (AppKit
// forces it), and enabled actionless ones still catch the blue hover highlight.
final class MenuTextView: NSView {
    private var lines: [String] = []
    private let rowHeight: CGFloat = 18
    private let pad: CGFloat = 4
    private let leftInset: CGFloat = 24

    override var isFlipped: Bool { true }

    func setLines(_ newLines: [String]) {
        guard newLines != lines else { return }
        lines = newLines
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.menuFont(ofSize: 0)]
        let widest = lines.map { ($0 as NSString).size(withAttributes: attrs).width }.max() ?? 0
        frame = NSRect(x: frame.minX, y: frame.minY, width: leftInset + widest + 8,
                       height: pad * 2 + CGFloat(lines.count) * rowHeight)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.menuFont(ofSize: 0),
            .foregroundColor: NSColor.labelColor,
        ]
        var y = pad
        for line in lines {
            (line as NSString).draw(at: NSPoint(x: leftInset, y: y), withAttributes: attrs)
            y += rowHeight
        }
    }
}

// A clickable menu row drawn as a light accent-filled rounded box (owner: makes the action
// rows read as buttons beside the inert readouts). Native menu items cannot carry a background,
// so these draw and handle their own clicks. The pill hugs its content -- the checkmark slot
// exists only while checked, so toggling resizes the pill (owner).
final class MenuButtonView: NSView {
    private var titleText: String
    private var checked = false
    private var enabled = true
    private let onTap: () -> Void
    private let rowHeight: CGFloat = 24
    private let leftInset: CGFloat = 24
    private let hPad: CGFloat = 10
    private let vPad: CGFloat = 2   // a smidge of separation between stacked pills (owner)
    private let checkSlot: CGFloat = 16

    init(title: String, onTap: @escaping () -> Void) {
        self.titleText = title
        self.onTap = onTap
        super.init(frame: NSRect(x: 0, y: 0, width: 10, height: rowHeight))
        resizeToFit()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    func setState(title: String? = nil, checked: Bool, enabled: Bool = true) {
        if let title, title != titleText { titleText = title; resizeToFit() }
        // The pill hugs its content (owner): the checkmark slot exists ONLY while checked, so
        // toggling resizes the pill instead of leaving a leading gap on unchecked rows.
        if checked != self.checked { self.checked = checked; resizeToFit() }
        self.enabled = enabled
        needsDisplay = true
    }

    private func resizeToFit() {
        frame = NSRect(x: frame.minX, y: frame.minY,
                       width: leftInset + (checked ? checkSlot : 0) + textWidth(titleText) + hPad * 2 + 8,
                       height: rowHeight)
    }

    private func textWidth(_ s: String) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: NSFont.menuFont(ofSize: 0)]).width
    }

    override func draw(_ dirtyRect: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.menuFont(ofSize: 0),
            .foregroundColor: NSColor.labelColor,
        ]
        let box = NSRect(x: leftInset, y: vPad,
                         width: (checked ? checkSlot : 0) + textWidth(titleText) + hPad * 2,
                         height: rowHeight - vPad * 2)
        NSColor.controlAccentColor.withAlphaComponent(enabled ? 0.18 : 0.08).setFill()
        NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        // Center the text vertically in the box (flipped view: draw(at:) is the top-left).
        let textH = (titleText as NSString).size(withAttributes: attrs).height
        let textY = box.minY + (box.height - textH) / 2
        var x = box.minX + hPad
        if checked {
            ("✓" as NSString).draw(at: NSPoint(x: x, y: textY), withAttributes: attrs)
            x += checkSlot
        }
        (titleText as NSString).draw(at: NSPoint(x: x, y: textY), withAttributes: attrs)
    }

    override func mouseDown(with event: NSEvent) {
        if enabled { onTap() }
    }
}

// The readout grid (owner): two columns of static rows -- engine-side stats left, hardware stats
// right. One custom view keeps the columns aligned and the text full-strength.
final class ReadoutGridView: NSView {
    private var leftLines: [String] = []
    private var rightLines: [String] = []
    private let rowHeight: CGFloat = 18
    private let pad: CGFloat = 4
    private let leftInset: CGFloat = 24
    private let columnGap: CGFloat = 28

    override var isFlipped: Bool { true }

    func setColumns(left: [String], right: [String]) {
        guard left != leftLines || right != rightLines else { return }
        leftLines = left; rightLines = right
        frame = NSRect(x: frame.minX, y: frame.minY,
                       width: leftInset + columnWidth(left) + columnGap + columnWidth(right) + 8,
                       height: pad * 2 + CGFloat(max(left.count, right.count)) * rowHeight)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.menuFont(ofSize: 0),
            .foregroundColor: NSColor.labelColor,
        ]
        var y = pad
        for i in 0..<max(leftLines.count, rightLines.count) {
            if i < leftLines.count {
                (leftLines[i] as NSString).draw(at: NSPoint(x: leftInset, y: y), withAttributes: attrs)
            }
            if i < rightLines.count {
                (rightLines[i] as NSString).draw(
                    at: NSPoint(x: leftInset + columnWidth(leftLines) + columnGap, y: y),
                    withAttributes: attrs)
            }
            y += rowHeight
        }
    }

    private func columnWidth(_ lines: [String]) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.menuFont(ofSize: 0)]
        return lines.map { ($0 as NSString).size(withAttributes: attrs).width }.max() ?? 0
    }
}

@MainActor
final class TaskbarController: NSObject {
    private let model: AppModel
    private var statusItem: NSStatusItem?
    private var menu: NSMenu?
    private var timer: Timer?

    private var headerView: MenuTextView?
    private var statusView: MenuTextView?
    private var readoutGrid: ReadoutGridView?
    private var startStopView: MenuButtonView?
    private var groupViews: [MenuButtonView] = []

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
        headerView = nil; statusView = nil; readoutGrid = nil; startStopView = nil
        groupViews.removeAll()
    }

    private func build() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.autoenablesItems = false

        // Static readouts are custom-drawn views (owner): disabled menu items grey out even
        // with attributed titles, and enabled actionless ones still catch the blue hover.
        // Custom-view rows are inert -- no highlight, no response -- at full-strength text.
        let headerView = MenuTextView()
        let headerRow = NSMenuItem()
        headerRow.view = headerView
        menu.addItem(headerRow)
        self.headerView = headerView

        let statusView = MenuTextView()
        let statusRowItem = NSMenuItem()
        statusRowItem.view = statusView
        menu.addItem(statusRowItem)
        self.statusView = statusView

        // Start/stop right under the status line (owner): eyeball the configured model, whack
        // Start from the taskbar instead of opening the app.
        let startStop = MenuButtonView(title: "Start") { [weak self] in self?.toggleEngine() }
        let startStopRow = NSMenuItem()
        startStopRow.view = startStop
        menu.addItem(startStopRow)
        self.startStopView = startStop

        menu.addItem(.separator())

        // The readout grid: two static columns (engine stats left, hardware stats right).
        let grid = ReadoutGridView()
        let gridRow = NSMenuItem()
        gridRow.view = grid
        menu.addItem(gridRow)
        self.readoutGrid = grid

        menu.addItem(.separator())
        let configHeaderView = MenuTextView()
        configHeaderView.setLines(["Show in the bar"])
        let configHeader = NSMenuItem()
        configHeader.view = configHeaderView
        menu.addItem(configHeader)
        for (index, group) in TaskbarStat.menuGroups.enumerated() {
            let v = MenuButtonView(title: group.title) { [weak self] in self?.toggleGroup(at: index) }
            let row = NSMenuItem()
            row.view = v
            menu.addItem(row)
            groupViews.append(v)
        }

        menu.addItem(.separator())
        // Every action row is a boxed button view now (owner); Quit gives up its ⌘Q key
        // equivalent -- custom-view rows cannot carry one.
        let offView = MenuButtonView(title: "Disable taskbar widget") { [weak self] in self?.model.config.taskbarEnabled = false }
        let offRow = NSMenuItem(); offRow.view = offView; menu.addItem(offRow)
        // No Settings… here (owner): the app-name menu already carries it under About.
        let openView = MenuButtonView(title: "Open SplashGUI") { [weak self] in self?.openApp() }
        let openRow = NSMenuItem(); openRow.view = openView; menu.addItem(openRow)
        let quitView = MenuButtonView(title: "Quit SplashGUI") { NSApp.terminate(nil) }
        let quitRow = NSMenuItem(); quitRow.view = quitView; menu.addItem(quitRow)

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

    // One toggle drives a whole group -- a pair adds/removes both of its stats together -- which is
    // what keeps the menu short as the stat count grows.
    private func toggleGroup(at index: Int) {
        guard index >= 0, index < TaskbarStat.menuGroups.count else { return }
        let ids = TaskbarStat.menuGroups[index].stats.map { $0.rawValue }
        var set = model.config.taskbarStats
        if ids.allSatisfy({ set.contains($0) }) { ids.forEach { set.remove($0) } } else { ids.forEach { set.insert($0) } }
        model.config.taskbarStats = set
    }

    private func toggleEngine() {
        switch model.phase {
        case .ready, .starting, .stopping: model.stop()
        default: model.start()
        }
    }

    private func openApp() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.isVisible }?.makeKeyAndOrderFront(nil)
    }


    // Retitle the headline + every row from the model's current state. Called on build, on
    // config change, and once a second from the timer.
    func tick() {
        guard statusItem != nil, menu != nil else { return }
        // Effective bar = the permanent stats plus whatever toggleable stats the saved config
        // opts in. A stale saved id outside those (e.g. "fans" from an older build) never
        // renders in the bar -- there is no toggle for it any more.
        let toggleable = Set(TaskbarStat.menuGroups.flatMap { $0.stats })
        let bar = TaskbarStat.parse(model.config.taskbarStats).intersection(toggleable)

        statusItem?.button?.attributedTitle = headline(bar: bar)
        // Re-fit the item to the current title: variableLength grows for a wide title but does not
        // always shrink when the layout narrows (e.g. a group toggled off), which would leave the
        // content left-aligned in an over-wide item. The title is fixed-width, so this is stable
        // and does not jitter as values change.
        statusItem?.button?.sizeToFit()

        // The engine's name is Splash (owner) -- SplashGUI is the app wrapping it. The served
        // address rides on this line (owner): on the status line a long model name widens the
        // menu past the screen and pushes the address off its end.
        let version = model.engineVersion ?? "not installed"
        var header = "Splash · engine \(version)"
        if let launched = model.launchedRunConfig {
            let host = MachineInfo.effectiveHost(lanEnabled: launched.lanAccess)
            header += " · \(host):\(launched.port)"
        }
        headerView?.setLines([header])
        statusView?.setLines([statusLine()])

        let running = model.phase == .ready || model.phase == .starting || model.phase == .stopping
        startStopView?.setState(title: running ? "Stop" : "Start", checked: false,
                                enabled: model.phase != .starting && model.phase != .stopping)

        readoutGrid?.setColumns(left: readoutLeft(), right: readoutRight())
        for (index, v) in groupViews.enumerated() {
            v.setState(checked: TaskbarStat.menuGroups[index].stats.allSatisfy { bar.contains($0) })
        }
    }

    // The menu-bar title. Always two rows: a leading lights cell (serve light = engine phase on
    // top, memory-pressure light below) followed by one cell per enabled group. A pair fills both
    // rows (first stat on top, second below); a single fills the top row and leaves the bottom
    // blank. Every cell is padded to a fixed width and the font is monospaced, so the rows line up
    // column for column and the bar never reflows as values change. The two lights are permanent --
    // they are the widget's identity, not a toggleable stat.
    private func headline(bar: Set<TaskbarStat>) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
        let para = NSMutableParagraphStyle()
        para.maximumLineHeight = 11; para.minimumLineHeight = 11

        // Leading lights cell (always present): serve light top, memory-pressure light bottom.
        var topCells = ["●"]
        var bottomCells = ["●"]

        for group in TaskbarStat.barGroups {
            // Every cell is exactly its stat's barCellWidth chars -- the base cellWidth for all
            // stats but prefill/decode, whose raw 4-digit rate runs one wider and whose idle
            // placeholder pads to match, so a placeholder↔live swap never shifts the bar (owner,
            // session 14). A stat whose data does not exist right now COLLAPSES: its cell is
            // skipped and the remaining cells shift left (sizeToFit re-fits the item), so the bar
            // only spends space on readouts that mean something at this moment.
            switch group {
            case let .pair(a, b):
                // Prefill/decode/context never collapse while enabled (owner): an idle row
                // reads its stat's name and swaps to the live token when it has data. Memory
                // carries no placeholder -- it rides the hardware sample. Placeholders are
                // lowercased for the bar only (owner: long-form words read as shouting in
                // uppercase; acronyms/units are fine either way). The dropdown keeps the
                // title-case labels.
                let phA = a == .prefill || a == .decode || a == .context
                let phB = b == .prefill || b == .decode || b == .context
                let showA = bar.contains(a) && hasData(a)
                let showB = bar.contains(b) && hasData(b)
                if phA || phB {
                    guard bar.contains(a) || bar.contains(b) else { continue }
                } else if !showA && !showB {
                    continue
                }
                topCells.append(padEnd(showA ? token(a) : (phA ? a.label.lowercased() : ""), a.barCellWidth))
                bottomCells.append(padEnd(showB ? token(b) : (phB ? b.label.lowercased() : ""), b.barCellWidth))
            case let .single(a):
                guard bar.contains(a), hasData(a) else { continue }
                topCells.append(padEnd(token(a), a.barCellWidth))
                bottomCells.append(padEnd("", a.barCellWidth))
            }
        }

        // One space between cells (owner: two read as ~4 at the bar's size -- the cells are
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

    // The collapse rule for one stat, fed from live state -- TaskbarStat.hasData owns the logic.
    private func hasData(_ stat: TaskbarStat) -> Bool {
        TaskbarStat.hasData(
            stat,
            serverReady: model.phase == .ready,
            statusPresent: model.status != nil,
            prefillActive: model.prefillActive,
            decodeActive: model.decodeActive,
            ttft: model.lastRequestTTFT,
            hardwareSampled: model.hardware.latest != nil)
    }

    // Plain (unstyled) token text for a stat in the bar; the dot is colored after assembly.
    // Grid layout inside the cell: prefix in column 1, raw value right-aligned into its numeric
    // field, unit suffix hugging the right edge, right-padded to `cellWidth` -- every token lands
    // on the same columns whatever stat sits beside it.
    private func token(_ stat: TaskbarStat) -> String {
        if stat == .status { return "●" }
        var value = barValue(for: stat)
        // The field is the grid's alignment unit; the dropdown carries full precision. TTFT
        // compacts at 1000+ ms. Prefill/decode show their raw tok/s instead (owner, session 14):
        // a 4-digit rate makes the cell 8 chars ("2000tk/s") -- the one-char shift past cellWidth
        // buys parseability over "2ktk/s", which read as one blob at bar size.
        if stat == .ttft, let ms = Int(value), ms >= 1000 { value = "999" }
        if stat == .prefill || stat == .decode, let tps = Int(value), tps >= 10000 {
            // Raw digits stop at 4 -- the owner's clarity regime. Past 10k (unreachable on this
            // machine class) whole-k returns so the cell can never exceed barCellWidth: "12k"
            // + tk/s pads to 8, and the "999+" sentinel caps past 99k.
            let k = tps / 1000
            value = k >= 100 ? "999+" : String(format: "%.0fk", Double(k))
        }
        // Uniform cell: prefix + right-aligned field + unit, right-padded to the stat's slot
        // width. Every numeric column therefore lands on the same character position whatever
        // sits beside it.
        let cell = stat.barLabel
            + String(repeating: " ", count: max(0, stat.numericField - value.count))
            + value + stat.unit
        return padEnd(cell, stat.barCellWidth)
    }

    private func padEnd(_ s: String, _ width: Int) -> String {
        s.count >= width ? s : s + String(repeating: " ", count: width - s.count)
    }

    private func phaseColor() -> NSColor {
        switch model.phase {
        case .ready: return .systemGreen
        case .starting, .stopping: return .systemYellow
        case .exited, .failed, .stopped: return .systemRed
        }
    }

    // Memory-pressure light (sits under the serve light): green = normal, yellow = warn, red =
    // critical -- macmon's pressure_level, the kernel notify state Activity Monitor shows. NOT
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
        // Prefer the configured served name (short, stable); fall back to what the engine
        // reports, then the config's model ID.
        let displayName: String
        if !model.config.run.servedModelName.isEmpty {
            displayName = model.config.run.servedModelName
        } else {
            displayName = model.effectiveModel ?? model.effectiveModelID
        }
        switch model.phase {
        case .ready:
            // The served address moved to the header line (owner) -- here a long model name
            // pushes it off the menu's width.
            return "Ready · \(displayName)"
        case .starting: return "Starting…"
        case .stopping: return "Stopping…"
        case .exited(let why): return "Exited: \(why)"
        // The reason leads here (owner, session 9): the menu's width is too narrow for
        // model + reason, and why it failed matters more than which model.
        case .failed(let why): return "Failed · \(why)"
        case .stopped:
            // Name the configured model so the user can eyeball "yes, that's the one I set up"
            // before hitting Start (owner).
            if let err = model.lastError {
                return displayName.isEmpty ? "Stopped · \(err)" : "Stopped · \(displayName) · \(err)"
            }
            return displayName.isEmpty ? "Stopped" : "Stopped · \(displayName)"
        }
    }

    // The readout grid's two columns (owner): engine-side stats left, hardware stats right
    // plus the config rows that fill the right column's empty slots. Every line is
    // "Label -- values"; missing data reads "–".
    private func readoutLeft() -> [String] {
        var lines: [String] = []
        if let ms = model.lastRequestTTFT {
            lines.append("TTFT · \(Int(ms)) ms")
        } else {
            lines.append("TTFT · _ ms")
        }
        lines.append("Prefill · " + tpsLine(
            current: model.prefillActive ? Int(model.prefillGaugeValue ?? 0) : nil,
            peak5m: model.prefillMax5m, session: model.prefillTpsSessionMax))
        lines.append("Decode · " + tpsLine(
            current: model.decodeActive ? Int(model.decodeGaugeValue ?? 0) : nil,
            peak5m: model.decodeMax5m, session: model.decodeTpsSessionMax))
        if let d = model.draftAcceptance {
            lines.append(String(format: "Draft · %.0f%%", d * 100))
        } else {
            lines.append("Draft · _%")
        }
        if let rate = model.status?.cacheHitRate {
            lines.append(String(format: "Cache hit · %.0f%%", rate * 100))
        } else {
            lines.append("Cache hit · _%")
        }
        if let snap = model.status {
            let total = (snap.queued ?? 0) + (snap.prefilling ?? 0) + (snap.decoding ?? 0)
            lines.append("Scheduler · \(total) (\(snap.queued ?? 0)q · \(snap.prefilling ?? 0)p · \(snap.decoding ?? 0)d)")
        } else {
            lines.append("Scheduler · _")
        }
        return lines
    }

    // "440 · 5m 460 · ses 512" -- the current stage value (nil outside the stage), the rolling
    // 5-minute max, and the session max. Missing reads "_" (owner); values ≥1000 compact to "1.2k".
    private func tpsLine(current: Int?, peak5m: Double?, session: Double?) -> String {
        func fmt(_ v: Double?) -> String {
            guard let v else { return "_" }
            return v >= 1000 ? String(format: "%.1fk", v / 1000) : String(format: "%.0f", v)
        }
        let cur: String
        if let current {
            cur = current >= 1000 ? String(format: "%.1fk", Double(current) / 1000) : "\(current)"
        } else {
            cur = "_"
        }
        return "\(cur) · 5m \(fmt(peak5m)) · ses \(fmt(session))"
    }

    private func readoutRight() -> [String] {
        guard let s = model.hardware.latest else {
            let st = hardwareState()
            return ["Power · \(st)", "CPU · \(st)", "GPU · \(st)", "Temps · \(st)"] + configRows()
        }
        var lines: [String] = []
        // ANE dropped (owner: never seen it report wattage) -- CPU, GPU, and the SMC system total.
        var power = "Power · CPU \(String(format: "%.1f", s.cpuPower)) · GPU \(String(format: "%.1f", s.gpuPower))"
        if let sys = s.sysPower { power += " · sys \(String(format: "%.1f", sys))" }
        lines.append(power + " W")
        var cpu = "CPU · \(Int(s.cpuActiveRatio * 100))%"
        for tier in s.cpuTiers { cpu += " · \(tier.label) \(tier.freqMhz)" }
        lines.append(cpu + " MHz")
        lines.append("GPU · \(Int(s.gpuScaledRatio * 100))% · \(s.gpuFreqMhz) MHz")
        var temps = "Temps"
        if let c = s.temp.cpuTempAvg { temps += " · CPU \(Int(c))°" }
        if let g = s.temp.gpuTempAvg { temps += " · GPU \(Int(g))°" }
        if let fan = s.fans?.first { temps += " · fan \(fan.rpm) rpm" }
        lines.append(temps)
        return lines + configRows()
    }

    // The right column's two empty slots (owner): the configured max context and the logging
    // scope. AppModel state, not macmon -- both read the same with hardware sampling off.
    private func configRows() -> [String] {
        let logging: String
        if !model.config.loggingEnabled {
            logging = "off"
        } else {
            logging = model.config.loggingLanClients ? "local + LAN" : "local-only"
        }
        return ["Max context · \(model.config.run.maxContext)", "Logging · \(logging)"]
    }

    // Raw value for the menu-bar title -- NO padding and NO unit suffix here: the controller lays
    // each token out on the uniform grid (prefix, right-aligned numeric field, unit), so the
    // widths live in TaskbarStat.numericField/unit, not baked into the string. Idle / no-sample
    // reads as a bare digit; the full state text ("off", "unavailable") lives in the drop-down
    // readout grid.
    private func barValue(for stat: TaskbarStat) -> String {
        switch stat {
        case .status:
            return ""
        case .prefill:
            return "\(model.prefillActive ? Int(model.prefillGaugeValue ?? 0) : 0)"
        case .decode:
            return "\(model.decodeActive ? Int(model.decodeGaugeValue ?? 0) : 0)"
        case .context:
            // The field is 3 wide in K units, so a 1M+ context ("1048") would shift its
            // digits out of the column; compacts to whole k with a 999+ sentinel.
            let kTokens = Int(model.lastContextUsedTokens ?? 0) / 1000
            if kTokens >= 1000 {
                let k = kTokens / 1000
                return k >= 100 ? "999+" : String(format: "%.0fk", Double(k))
            }
            return "\(kTokens)"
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

}
