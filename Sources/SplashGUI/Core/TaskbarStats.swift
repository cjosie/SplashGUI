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

    // Short prefix used only in the compact menu-bar title (the dropdown uses the full `label`).
    // Stats whose value already carries an unambiguous unit suffix (context K, power W, ttft ms,
    // cache-hit %) carry no prefix; the rest get a single letter + space. cpu/gpu/temp use C/G/T so
    // the hardware trio reads as a matched set. `status` renders as a colored dot, no prefix.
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
        case .cpu: return "C "
        case .gpu: return "G "
        case .temp: return "T "
        case .fans: return "F "
        case .memory: return "M "
        }
    }

    // A "Show in the bar" unit: either a stacked pair (first stat on top, second below) or a
    // single stat. This is the toggle granularity the menu offers — one checkbox per group, not per
    // stat — so the menu stays short as the stat count grows. Toggling a pair adds or removes both
    // of its stats together.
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
    // list starts immediately to their right). context/memory leads because it pairs the model's
    // working set with the machine's RAM and sits beside the memory-pressure light. Pairs still
    // without a natural partner (fans for now) stay single until one is chosen.
    static let barGroups: [Group] = [
        .pair(.context, .memory),
        .pair(.prefill, .decode),
        .pair(.cpu, .gpu),
        .pair(.power, .temp),
        .single(.scheduler),
        .single(.ttft),
        .single(.cacheHit),
        .single(.fans),
    ]

    // The stats that start out in the menu-bar title. A deliberately small set — the bar can only
    // hold a few before macOS hides it for being too wide; everything else lives in the drop-down.
    // The two lights (serve + memory pressure) are always shown and are not part of this set.
    static var defaultBar: Set<TaskbarStat> { [.power, .temp] }

    // Ids in a stored set, filtered to known stats — a config written by a future build with
    // an unknown id must not crash the widget or resurrect a deleted stat.
    static func parse(_ raw: Set<String>) -> Set<TaskbarStat> {
        Set(raw.compactMap { TaskbarStat(rawValue: $0) })
    }
}
