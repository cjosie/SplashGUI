import Foundation

// The taskbar widget's stat set: which engine/hardware readouts the menu bar surface can
// show. Pure, headless-safe logic (no AppKit) so the harness drives it; the NSStatusItem
// plumbing lives in TaskbarController.swift.
//
// Visibility is stored as a Set<String> of stat ids in AppConfig (tolerant of unknown ids
// written by a future build). Default: every stat visible -- the master `taskbarEnabled`
// flag is the off switch; the per-stat set is the display tuning.

enum TaskbarStat: String, CaseIterable {
    // Engine side -- read from AppModel's @Published state, no extra requests.
    case status        // phase + endpoint line
    case prefill       // prefill tok/s
    case decode        // decode tok/s
    case context       // context-window occupancy
    case ttft          // last request TTFT
    case scheduler     // total requests in the scheduler
    case cacheHit      // cache hit rate
    // Hardware side -- read from HardwareSampler (read-only; the module's consent rule is
    // untouched: the widget never launches or installs macmon).
    case power         // package watts
    case cpu           // CPU active ratio
    case gpu           // GPU scaled ratio
    case temp          // hottest sensor
    case fans          // first fan rpm (or battery)
    case memory        // RAM in use (GiB); also drives the pressure light under the serve light

    var label: String {
        switch self {
        case .status: return "Status"
        case .prefill: return "Prefill"
        case .decode: return "Decode"
        case .context: return "Context"
        case .ttft: return "TTFT"
        case .scheduler: return "Scheduler"
        case .cacheHit: return "Cache hit"
        case .power: return "Power"
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .temp: return "Temp"
        case .fans: return "Fans"
        case .memory: return "Memory"
        }
    }

    var isHardware: Bool {
        switch self {
        case .power, .cpu, .gpu, .temp, .fans, .memory: return true
        default: return false
        }
    }

    // One-letter prefix for the compact menu-bar title (the dropdown uses the full `label`).
    // The title is a uniform grid: prefix column 1, right-aligned numeric field, unit hugging
    // the right edge. Letters are unique across the stat set; `status` renders as a colored dot
    // instead. Prefill/decode carry NO letter (owner): their `tk/s` unit already names them, and
    // the two rows never show live values at once, so position identifies the stage.
    var barLabel: String {
        switch self {
        case .status: return ""
        case .prefill: return ""
        case .decode: return ""
        case .context: return "X"
        case .ttft: return "Q"      // Q for latency; T belongs to temp (owner)
        case .scheduler: return "S"
        case .cacheHit: return "H"
        case .power: return "W"
        case .cpu: return "C"
        case .gpu: return "G"
        case .temp: return "T"
        case .fans: return "F"
        case .memory: return "M"   // owner: M for memory (was R)
        }
    }

    // A "Show in the bar" unit: either a stacked pair (two stats sharing one cell across the
    // two rows) or a single stat. This is the toggle granularity the menu offers -- one checkbox
    // per group, not per stat -- so the menu stays short as the stat count grows. Toggling a
    // group adds or removes all of its stats together.
    enum Group: Equatable {
        case pair(TaskbarStat, TaskbarStat)
        case single(TaskbarStat)

        var stats: [TaskbarStat] {
            switch self {
            case let .pair(a, b): return [a, b]
            case let .single(a): return [a]
            }
        }
        // Menu label for the group's checkbox.
        var title: String {
            switch self {
            case let .pair(a, b): return "\(a.label) / \(b.label)"
            case let .single(a): return a.label
            }
        }
    }

    // The bar's groups in left-to-right order (the two lights are always furthest left, so this
    // list starts immediately to their right). context/memory leads -- the context counter is the
    // one people keep up with (owner); then prefill/decode (prefill on top, decode below), then
    // the hardware stats. Fans ride alone right after and are hidden by default.
    static let barGroups: [Group] = [
        .pair(.context, .memory),
        .pair(.prefill, .decode),
        .pair(.cpu, .gpu),
        .pair(.power, .temp),
        .single(.fans),
        .single(.scheduler),
        .single(.ttft),
        .single(.cacheHit),
    ]

    // Uniform title-grid geometry: every cell is exactly its stat's `barCellWidth` chars -- prefix
    // in column 1, numeric value right-aligned into its fixed field width, unit suffix hugging
    // the right edge -- so columns line up across rows and within a group whatever is enabled. A
    // per-group width table (the previous design) still left cells of different lengths side by
    // side, which read as misaligned even when each cell padded consistently. The prefill/decode
    // pair occupies `cellWidth` + 1 by design (owner, session 14): raw tok/s needs 4 digits and
    // the placeholder pads to match, so a swap never shifts the bar.
    // 7, not 8: the widest cell (power, "W 99.9") is exactly 6 chars, so 7 leaves one pad
    // space per cell -- at 8 the trailing padding read as a ~4-char gap between entries (owner).
    static let cellWidth = 7

    // The bar slot width for one stat. prefill/decode run one wider than the base grid: their
    // raw tok/s needs 4 digits at busy rates ("2000tk/s" = 8 chars, owner accepted the extra
    // char), and the idle placeholder pads to the same width so the placeholder↔live swap never
    // shifts the bar. Every other stat fits cellWidth.
    var barCellWidth: Int {
        self == .prefill || self == .decode ? TaskbarStat.cellWidth + 1 : TaskbarStat.cellWidth
    }

    // The numeric field width and unit suffix for a stat's title token. The controller pads the
    // raw value right-aligned into `numericField`, appends `unit`, and right-pads the whole token
    // to the stat's `barCellWidth` (prefix + field + unit must fit `cellWidth`; the harness pins
    // that). Digits are the worst case: a value can only exceed its field by growing (a 4-digit
    // prefill rate uses the pair slot's extra char), which pushes right, never back.
    var numericField: Int {
        switch self {
        case .prefill, .decode, .context, .ttft, .scheduler, .cacheHit: return 3
        // Power carries no unit suffix (owner: the "W" prefix already marks watts -- a trailing
        // "W" repeated the marker). The field is 5 wide so the right-aligned value keeps one
        // pad space after the prefix at full width: "W 99.9".
        case .power: return 5      // " 99.9" -- space + one digit wider at 100 W
        case .cpu, .gpu, .temp: return 3
        case .fans: return 3
        case .memory: return 3
        case .status: return 0
        }
    }

    var unit: String {
        switch self {
        case .prefill, .decode: return "tk/s"
        case .context: return "K"
        case .ttft: return "ms"
        case .cacheHit: return "%"
        case .cpu, .gpu: return "%"
        case .temp: return "°C"   // owner: the C suffix lines the cell's right edge up with power's value above
        case .memory: return "G"
        default: return ""
        }
    }

    // The stats that start out in the menu-bar title. A deliberately small set -- the bar can only
    // hold a few before macOS hides it for being too wide; everything else lives in the drop-down.
    // Fans are hidden by default (owner). The two lights (serve + memory pressure) are always
    // shown and are not part of this set.
    static var defaultBar: Set<TaskbarStat> { [.power, .temp] }

    // The groups the menu offers as toggles (owner, 2026-12-08: the settled pairs keep their
    // toggles; Fans/Scheduler/TTFT/Cache hit dropped theirs and live as drop-down rows only --
    // a stale saved id for those never renders in the bar). Order mirrors barGroups so the
    // checkbox list reads top-to-bottom exactly as the bar reads left-to-right (owner).
    static let menuGroups: [Group] = [
        .pair(.context, .memory),
        .pair(.prefill, .decode),
        .pair(.cpu, .gpu),
        .pair(.power, .temp),
    ]

    // Ids in a stored set, filtered to known stats -- a config written by a future build with
    // an unknown id must not crash the widget or resurrect a deleted stat.
    static func parse(_ raw: Set<String>) -> Set<TaskbarStat> {
        Set(raw.compactMap { TaskbarStat(rawValue: $0) })
    }

    // Collapse rule for the menu-bar title: a stat whose data does not exist right now skips its
    // cell instead of printing idle zeros, so the bar only spends space on readouts that mean
    // something at this moment. The dropdown always carries every stat's full value regardless.
    // Pure inputs (the controller feeds them from AppModel/HardwareSampler state) so the harness
    // drives the same rule the widget runs.
    // NOTE: prefill/decode gate on their OWN live scheduler counters, not on one request-stage
    // flag -- continuous batching prefills a new prompt while existing sessions decode, and a
    // single stage value collapsed the other phase's cell (owner, session 13). The gauges report
    // 0 (not nil) whenever a status sample exists, so "has a gauge" is true while idle and would
    // never collapse; the per-phase counters are what make the readout mean something.
    static func hasData(_ stat: TaskbarStat, serverReady: Bool, statusPresent: Bool,
                        prefillActive: Bool, decodeActive: Bool,
                        ttft: Double?, hardwareSampled: Bool) -> Bool {
        if stat.isHardware { return hardwareSampled }
        switch stat {
        case .prefill: return serverReady && prefillActive
        case .decode: return serverReady && decodeActive
        case .context, .cacheHit, .scheduler: return statusPresent
        case .ttft: return ttft != nil
        default: return false   // .status is the light, never a bar cell
        }
    }
}
