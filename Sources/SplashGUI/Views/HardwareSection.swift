import SwiftUI

// The Status tab's hardware readout -- the macmon module's live surface.
//
// Opt-in rule (moved 2026-12-08, owner): enable/disable lives in the ⌘, Settings scene -- that
// flip is still the only consent action (AppModel's handler installs macmon when reached through
// it). This view shows the readout while enabled and a slim pointer to Settings while off, so the
// feature stays discoverable without costing the trimmed status page real vertical space.
// Turning it off also lives in the row's context menu.

struct HardwareSection: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var sampler: HardwareSampler

    var body: some View {
        Group {
            if model.config.hardwareStatsEnabled {
                switch sampler.state {
                case .running, .starting, .stopped:   // .stopped only exists between the toggle and the launch
                    if let s = sampler.latest {
                        liveRow(s)
                    } else {
                        pendingCard("starting…",
                                    note: "first sample lands in about a second")
                    }
                case .failed(let msg):
                    failedCard(msg)
                }
            } else {
                offHintCard
            }
        }
    }

    // MARK: states

    // Off. The enable/disable control lives in Settings (⌘,) now; this is just the pointer.
    private var offHintCard: some View {
        chrome(title: "Hardware stats",
               value: "off",
               note: "enable in Settings (⌘,)",
               help: "Package power, core clocks, GPU, temperatures and fans, read sudoless through macmon, the open-source Apple Silicon monitor (MIT licensed). Enable it in Settings (⌘,); enabling installs macmon if nothing is found and runs it as a child process of this app only while enabled.")
            .cardFace()
    }

    private func pendingCard(_ value: String, note: String) -> some View {
        chrome(title: "Hardware stats", value: value, note: note,
               help: "macmon is streaming; the row replaces itself once the first sample decodes.")
    }

    private func failedCard(_ msg: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            chrome(title: "Hardware stats", value: "unavailable", note: msg,
                   help: msg + "\n\nRetry installs the pinned macmon if it is missing; a macmon that keeps crashing usually means a macOS update moved the counters. Check for a newer SplashGUI.")
            HStack(spacing: 8) {
                Spacer()
                Button("Retry") {
                    Task { await sampler.installAndStart() }
                }
                .controlSize(.small)
                Button("Turn off") { model.config.hardwareStatsEnabled = false }
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .cardFace()
    }

    // MARK: live row -- four cards, same grid rhythm as the latency rows

    private func liveRow(_ s: MacmonSample) -> some View {
        VStack(alignment: .leading, spacing: 10) {
        HStack(alignment: .top, spacing: 10) {
            Card("Chip power", watts(s.allPower),
                 note: "cpu \(watts(s.cpuPower)) · gpu \(watts(s.gpuPower)) · ane \(watts(s.anePower))",
                 help: """
                 Power the package (CPU+GPU+ANE+DRAM controllers) is drawing right now, from \
                 Apple's chip-level counters, the same source powermetrics reports. This is the \
                 compute number to watch during a generation run; it is not wall draw (the SMC \
                 system-total reading updates seconds behind load, so it is not shown here). \
                 Desktop adapters and battery flow are visible in `macmon pipe` output. \
                 Session peak: \(sampler.maxima.powerW.map { String(format: "%.1f W", $0) } ?? "–").
                 """)
            Card("CPU usage", pctBig(s.cpuActiveRatio),
                 note: clockNote(s),
                 help: """
                 Share of the last second with at least one core active, the headline \
                 busyness number. The line below gives each cluster's current clock; the \
                 per-cluster busy shares are in the chart underneath. Clusters idle down to \
                 their floor between tokens; a generation run should hold high usage and top \
                 clocks. Session peak: \(sampler.maxima.cpuUtil.map { String(format: "%.0f%%", $0 * 100) } ?? "–").
                 """)
            Card("GPU usage", pctBig(s.gpuScaledRatio),
                 note: "\(s.gpuFreqMhz) MHz",
                 help: "Frequency-weighted GPU utilization: how hard the GPU worked, counting how fast it ran. Inference load mostly shows up here: Splash runs compute on Metal. The clock line below is where the GPU idles between tokens. Session peak: \(sampler.maxima.gpuUtil.map { String(format: "%.0f%%", $0 * 100) } ?? "–").")
            Card("SoC temp", hottest(s).map { String(format: "%.0f °C", $0) },
                 note: tempNote(s),
                 help: """
                 The HOTTEST part of the package right now, whichever of the CPU-core or GPU \
                 sensor averages (SMC) is higher, with both spelled out on the line below and \
                 the first fan's RPM. Session peak: \(sampler.maxima.hottestTempC.map { String(format: "%.0f °C", $0) } ?? "–"). \
                 Apple Silicon throttles well above this. Treat it as a trend line, not an \
                 alarm; the engine caps itself via the system thermal state anyway.
                 """)
        }
        .contextMenu {
            Button("Clear recorded peaks…") { confirmClearPeaks() }
                .help("Forget the all-time power and temperature maxima (the chart axes' scale) and this session's peaks, for example after a sensor glitch recorded an impossible reading. The axes rescale from what is measured next.")
            Button("Turn off hardware stats") { model.config.hardwareStatsEnabled = false }
        }

        // Power / heat / utilization on the same 1 s cadence the engine chart samples at:
        // reading a tok/s dip against a power or clock line is the whole point of the module.
        TimeSeriesChart(samples: sampler.history, defs: [
            .init(name: "Power", color: .yellow,
                  extract: { $0.allPower }, format: { String(format: "%.1f W", $0) },
                  peakValue: sampler.maxima.powerW,
                  fullScale: powerAxis),
            .init(name: "Hottest °C", color: .red,
                  extract: { hottest($0) },
                  format: { String(format: "%.0f°C", $0) },
                  peakValue: sampler.maxima.hottestTempC,
                  fullScale: tempAxis),
            .init(name: "CPU", color: .teal,
                  extract: { $0.cpuActiveRatio }, format: { String(format: "%.0f%%", $0 * 100) },
                  peakValue: sampler.maxima.cpuUtil, fullScale: 1.0),
            .init(name: "GPU", color: .indigo,
                  extract: { $0.gpuScaledRatio }, format: { String(format: "%.0f%%", $0 * 100) },
                  peakValue: sampler.maxima.gpuUtil, fullScale: 1.0),
        ], helpText: "Rolling 8 min of macmon hardware samples, one per second, continuous; idle time renders too (the flat baseline before a request is the reference line). Power and temperature are drawn against real axes: each top is this Mac's LEARNED peak rounded up to the next 10 W / 10 °C; that peak is the highest ever recorded here, remembered across launches (no hard tables: the same chip draws different boost power in different machines). It only ever grows, so the idle baseline sinks toward the floor over the first few heavy runs; a derped record can be forgotten with Clear recorded peaks (the cards' context menu). CPU/GPU utilization are fixed 0–100 %. The legend peak beside each live value is THIS SESSION's peak.")
        }
    }

    // MARK: formatting

    private func watts(_ v: Double?) -> String {
        v.map { String(format: "%.1f W", $0) } ?? "–"
    }
    private func pctBig(_ v: Double) -> String {
        String(format: "%.0f%%", v * 100)
    }
    // Power axis top: the learned machine peak (persisted all-time, or this session if that
    // one runs higher) rounded UP to the next 10 W, floored at 10 W. Monotonic forever now --
    // maxima never shrink and the record survives relaunches -- so the idle baseline sinks
    // toward the floor across the first few heavy runs and stays put after that.
    private var powerAxis: Double {
        (max(10, sampler.axisPowerW) / 10).rounded(.up) * 10
    }
    // Temp axis top: the highest EVER recorded hottest-sensor reading (persisted all-time, or
    // this session if that one runs higher) rounded UP to the next 10 °C, floored at 20 °C.
    // Same learned-axis rule as power; a derped record is cleared via the cards' context menu.
    private var tempAxis: Double {
        (max(20, sampler.axisTempC) / 10).rounded(.up) * 10
    }
    // The owner's escape hatch for an impossible recorded peak (sensor glitch → 256 °C): confirm,
    // drop the persisted + session maxima, restart sampling so both axes rescale from what is
    // measured next. Restarting also clears the session maxima and the chart window.
    private func confirmClearPeaks() {
        let alert = NSAlert()
        alert.messageText = "Clear the recorded peaks?"
        alert.informativeText = "Forgets the all-time power and temperature maxima (the chart axes' scale) and this session's peaks. The axes rescale from what is measured next; use this when a reading was clearly wrong."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        sampler.clearPeaks()
        if case .running = sampler.state { sampler.start() }
    }
    private func clockNote(_ s: MacmonSample) -> String {
        s.cpuTiers.map { "\($0.label) \($0.freqMhz) MHz" }.joined(separator: " · ")
    }
    private func hottest(_ s: MacmonSample) -> Double? {
        switch (s.temp.cpuTempAvg, s.temp.gpuTempAvg) {
        case (let a?, let b?): return max(a, b)
        case (let a?, nil): return a
        case (nil, let b?): return b
        case (nil, nil): return nil
        }
    }
    // Units belong on each number, not the line: a shared " °C" suffix used to hang off the
    // end and turned "fan 2317" into 2317 °C.
    private func tempNote(_ s: MacmonSample) -> String {
        var parts = [
            "cpu " + (s.temp.cpuTempAvg.map { String(format: "%.0f°", $0) } ?? "–"),
            "gpu " + (s.temp.gpuTempAvg.map { String(format: "%.0f°", $0) } ?? "–"),
        ]
        if let fan = s.fans?.first {
            parts.append("fan \(fan.rpm) rpm")
        } else if let pct = s.batteryPercent {
            parts.append("batt \(pct)%")   // desktops have no fans; laptops show battery beside heat
        }
        return parts.joined(separator: " · ")
    }

    // The faceless half of a Card, for the prompt/pending/failed states: the shared text
    // stack (CardTexts), no face -- the wrapper applies cardFace() (or nothing, for the
    // pending state), and a trailing button bolts on under it without Card growing a button
    // parameter every other card would carry.
    private func chrome(title: String, value: String?, note: String, help: String) -> some View {
        CardTexts(title: title, value: value, note: note)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .help(help)
    }
}

// The shared Card face (design.md: controlBackgroundColor fill, separator stroke, radius 8),
// for the prompt/failure cards that outgrow what `Card` can hold.
extension View {
    func cardFace() -> some View {
        self.frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
    }
}
