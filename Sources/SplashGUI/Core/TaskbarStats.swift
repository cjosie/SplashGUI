import Foundation

// The taskbar widget's stat set: which engine/hardware readouts the menu bar surface can
// show. Pure, headless-safe logic (no AppKit) so the harness drives it; the NSStatusItem
// plumbing lives in TaskbarController.swift.
//
// Visibility is stored as a Set<String> of stat ids in AppConfig (tolerant of unknown ids
// written by a future build). Default: every stat visible — the master `taskbarEnabled`
// flag is the off switch; the per-stat set is the display tuning.

enum TaskbarStat: String, CaseIterable {
    // Engine side — read from AppModel's @Published state, no extra requests.
    case status        // phase + endpoint line
    case prefill       // prefill tok/s
    case decode        // decode tok/s
    case context       // context-window occupancy
    case ttft          // last request TTFT
    case scheduler     // total requests in the scheduler
    case cacheHit      // cache hit rate
    // Hardware side — read from HardwareSampler (read-only; the module's consent rule is
    // untouched: the widget never launches or installs macmon).
    case power         // package watts
    case cpu           // CPU active ratio
    case gpu           // GPU scaled ratio
    case temp          // hottest sensor
    case fans          // first fan rpm (or battery)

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
        }
    }

    var isHardware: Bool {
        switch self {
        case .power, .cpu, .gpu, .temp, .fans: return true
        default: return false
        }
    }

    // Short prefix used only in the compact menu-bar title (the dropdown uses the full `label`).
    // Stats with a natural unit suffix (context K, power W, temp °, ttft ms, cache/cpu/gpu %) carry
    // no prefix; unit-less ones get a letter + space. `status` renders as a colored dot, no prefix.
    var barLabel: String {
        switch self {
        case .status: return ""
        case .prefill: return "P "
        case .decode: return "D "
        case .context: return ""
        case .ttft: return ""
        case .scheduler: return "S "
        case .cacheHit: return ""
        case .power: return ""
        case .cpu: return "CPU "
        case .gpu: return "GPU "
        case .temp: return ""
        case .fans: return "F "
        }
    }

    // The stats that start out in the menu-bar title. A deliberately small set — the bar can
    // only hold a few before macOS hides it for being too wide; everything else lives in the
    // drop-down. The user tunes this via the widget's "Show in the bar" checkboxes.
    static var defaultBar: Set<TaskbarStat> { [.status, .power] }

    // Pairs that collapse into one two-row cell when the bar is in stacked mode — the first on
    // top, the second below. Chosen because they read as natural pairs and their fixed-width
    // tokens are the same length, so the two rows stay column-aligned.
    static let stackPairs: [(TaskbarStat, TaskbarStat)] = [(.prefill, .decode), (.cpu, .gpu), (.temp, .fans)]

    // Ids in a stored set, filtered to known stats — a config written by a future build with
    // an unknown id must not crash the widget or resurrect a deleted stat.
    static func parse(_ raw: Set<String>) -> Set<TaskbarStat> {
        Set(raw.compactMap { TaskbarStat(rawValue: $0) })
    }
}
