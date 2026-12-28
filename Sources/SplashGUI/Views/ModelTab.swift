import SwiftUI
import UniformTypeIdentifiers

// The Model tab: which model this Mac serves and everything that IS the model -- sizing, KV and
// state precisions, sampling, reasoning effort, memory knobs, thinking, verification. Tab flow:
// Engine → Model → Serve → Start (toolbar). Server-wide behavior lives on the Serve tab;
// engine/SSD/ANE/timing on the Engine tab.
struct ModelTab: View {
    @EnvironmentObject var model: AppModel
    @State private var showAddLocal = false

    var body: some View {
        // The server controls (Start/Stop, port, chips, context slot) live in the custom
        // title bar -- see ServerToolbarControls in StatusWidgets.swift + RootView.titleBar.
        SettingsPage {
            // No card chrome (owner, session 10): the whole tab is one block -- the border and
            // title cost ~60 pt of vertical padding and forced the scrollbar at small window
            // sizes. Columns: identity/sizing/precision + run options left; sampling, reasoning
            // and vision right -- how the model thinks and sees, separate from how it runs. The
            // stock-Splash import moved to the ⌘, Settings pane (a one-time thing, not a tab fixture).
            HStack(alignment: .top, spacing: 20) {
                modelColumnLeft
                modelColumnRight
            }
        }
        .sheet(isPresented: $showAddLocal) {
            AddLocalModelSheet().environmentObject(model)
        }
    }

    // Left column: the picker, the identity rows, Auto + sizing, KV, weights, the state and
    // activation precisions, and the model-run options (loop adapter, PLE, expert/sparse-KV
    // memory, verify rows -- each gated per model).
    private var modelColumnLeft: some View {
        // One read per render -- each memoryKnobs call resolves the engine-version key on disk.
        let knobs = model.memoryKnobs
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Model")
                    .fixedSize(horizontal: true, vertical: false)
                Picker("Model", selection: model.modelPickerSelection) {
                    Section("Splash suggested") {
                        ForEach(CatalogModel.catalog.filter { $0.id != "custom" }) { m in
                            modelRow(label: m.label, id: m.id)
                        }
                    }
                    if !model.config.savedModels.isEmpty {
                        Section("Saved") {
                            ForEach(model.config.savedModels) { s in
                                modelRow(label: s.label, id: s.id)
                            }
                        }
                    }
                    Text("Custom…").tag("custom")
                }
                .labelsHidden()
            }
            .help("Hub ID, owner/repo[:variant], shown so you know exactly whose upload you're pulling. The DFlash2 draft model pairs automatically. First start downloads weights and prepares them; later starts map from disk. Each model keeps its own sampling and context settings, saved under its full ID including the :variant; switching models swaps them in, and a model you have not tuned starts on its card's sampling.")
            if model.catalogEntry == nil, model.savedEntry == nil {
                customRows
            }
            if let saved = model.savedEntry {
                savedRows(saved)
            }
            if let entry = model.catalogEntry {
                catalogStatusRow(entry)
            } else if let local = model.localEntry {
                localStatusRow(local)
            } else if let saved = model.savedEntry, !saved.isLocal {
                hubSavedStatusRow(saved)
            }
            Toggle(isOn: $model.config.run.auto) {
                HStack(spacing: 6) {
                    Text("Auto")
                    if model.catalogEntry == nil && model.config.run.auto {
                        Text("custom models fill auto settings once Splash launches")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .help("Size context, memory and KV precision from this Mac's GPU memory ceiling and the selected model's weights, and let the engine size the SSD cache. The greyed fields show what Auto picked; turn it off to use your own values.")
            LabeledField("Max context", autoAwareText($model.config.run.maxContext, model.autoContextText, auto: model.config.run.auto), width: 120)
                .disabled(model.config.run.auto)
                .help("Context limit: a number with optional K, e.g. 100K or 131072. Lower frees KV memory. With Auto on, the app sizes it from this Mac's GPU memory and the model's weights, up to the model's native window (Mistral 5 and Qwen4 support up to 1M tokens).")
            LabeledField("Max memory", autoAwareText($model.config.run.maxMemory, model.autoMemoryText, auto: model.config.run.auto), width: 120)
                .disabled(model.config.run.auto)
                .help("Cap on Metal allocations, e.g. 28G. Lower it to leave room for other GPU work. With Auto on, the app uses this Mac's GPU memory ceiling: \(MachineInfo.gb(MachineInfo.metalMaxWorkingSet)) here, of \(MachineInfo.gb(MachineInfo.physicalRAM)) physical RAM (recommendedMaxWorkingSetSize).")
            // The SSD cache (size, persistence, write limit, folder) lives on the Engine tab;
            // Auto still sizes it and the Engine tab's field greys with Auto.
            HStack(spacing: 6) {
                Text("KV cache")
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Picker("KV cache", selection: kvSelection) {
                    Text("BF16").tag("bf16")
                    Text("INT8").tag("int8")
                    // NVFP4 only where the family was trained with it (Qwen4-35B-A3B alone at
                    // the 1.8.0 pin; the engine refuses the value elsewhere).
                    if knobs.nvfp4 {
                        Text("NVFP4").tag("nvfp4")
                    }
                    // Q4 (q4_gs32_zpf16) only where the family was trained with it (Muse Glimmer
                    // alone at the 1.9.1 pin; its sliding windows stay bf16).
                    if knobs.q4 {
                        Text("Q4").tag("q4_gs32_zpf16")
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(model.config.run.auto)
                .help("KV cache precision. BF16 is fastest at long contexts and exact; INT8 halves KV memory for RAM-constrained machines, but slows decode at depth and can cost accuracy. NVFP4 (Qwen4-35B-A3B alone) stores the 4-bit KV the model was trained with in about 0.58× INT8's memory; Q4 (Muse Glimmer alone) is that model's trained 4-bit KV, its sliding windows staying BF16. With Auto on, the app picks BF16 and only drops to INT8 when BF16 would leave under a 32K window. Restart to apply.")
            }
            // Schema-10 model-shape pickers. Each shows the engine's own default as the first
            // segment; at that value nothing is passed on the command line.
            pickerRow("Weights", $model.config.run.weights, options: [("original", "original"), ("auto", "auto")])
                .help("How this model's weights load (serve --weights). Original: weights load exactly as on-disk. Auto: BF16/F16 are loaded at Q8_0, about half their memory and the bytes a token reads. Smaller tensors and MXFP8 tensors are left alone. Restart to apply.")
            // The state/activation precisions moved back from the right column (owner, session
            // 10): they belong with the other sizing/precision rows.
            if knobs.state {
                pickerRow("Recurrent state", $model.config.run.stateFormat, options: [("fp32", "fp32"), ("bf16", "bf16")])
                    .help("Storage precision of the running requests' recurrent state (serve --state-format). bf16 halves each state's memory; cached states store int8 codes in either format unless Cached state below says exact. Restart to apply.")
                pickerRow("Cached state", $model.config.run.cachedStates, options: [("int8", "int8"), ("exact", "exact")])
                    .help("Storage precision of the SSD-cached recurrent states (serve --cached-states). int8 takes about a quarter of an fp32 state, and a restored state can differ at near ties; exact keeps the Recurrent state format's own, so a restore is bit-for-bit. Restart to apply.")
            }
            pickerRow("Activations", $model.config.run.activations, options: [("engine default", ""), ("auto", "auto"), ("bf16", "bf16")])
                .help("Activation precision (serve --activations). engine default: the model's own, bf16 for Inkling-2 since engine 1.9.3 and auto for every other model; auto rounds activations to 8 bits on the GPUs that multiply twice as fast that way (M5 and later). bf16 keeps every activation bf16, for evaluations and bf16 parity. Restart to apply.")
            // The run options moved from the right column (owner, session 10): how the model
            // runs, not how it thinks.
            if model.capabilityFlags.loops {
                HStack(spacing: 6) {
                    LabeledField("Loop adapter", $model.config.run.loopAdapter, width: 220, prompt: "owner/repo:folder")
                    Button("Choose…") { chooseLoopDir() }
                }
                .help("A looped-Qwen4 adapter's folder (serve --loop-adapter), local or a Hub repository as OWNER/REPO:FOLDER. Example: sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t2 runs the loop it names over this Qwen4-35B-A3B model, repeating its middle layers two or three times a token. Blank serves the model unlooped. Restart to apply.")
            }
            // Engine 1.8.1's runtime LoRA. No family fact gates it: the engine applies PEFT
            // adapters at inference time across the formats it loads.
            HStack(spacing: 6) {
                LabeledField("LoRA adapter", $model.config.run.loraDir, width: 220, prompt: "path or owner/repo[:folder]")
                Button("Choose…") { chooseLoraDir() }
            }
            .help("A PEFT LoRA adapter (launcher serve --lora, engine 1.8.1), applied at runtime without changing the model's weights. A local folder, or a Hub repository as OWNER/REPO[:FOLDER] - the app fetches a Hub adapter into its cache before starting, and a complete download works offline. Choose… picks a local folder. Blank serves the model unadapted. Restart to apply.")
            if knobs.ple {
                LabeledField("PLE memory", $model.config.run.pleMemory, width: 120, prompt: "e.g. 2G")
                    .help("RAM held for the PLE n-gram table of a model that has one (Qwen3.8-Flash-Next, Qwen4-35B-A3B and Mistral 5 Nano), e.g. 2G; the rest streams from the SSD. Blank leaves it to the engine, which streams when RAM cannot hold the whole table. Restart to apply.")
                pickerRow("PLE file cache", $model.config.run.pleFileCache,
                          options: [("auto", "auto"), ("off", "off"), ("on", "on")])
                    .help("Read the streamed PLE table's rows through the macOS file cache, so rows read before - by this server or an earlier one - are copies of their kept pages instead of SSD reads (serve --ple-file-cache). Auto (the engine default since 1.8.1) keeps an MLX checkpoint's table cached on a Mac of 48 GB or more while its file cache is above its floor; on forces it; off reads every row uncached. Restart to apply.")
            }
            if knobs.expert {
                LabeledField("Expert memory", $model.config.run.expertMemory, width: 120, prompt: "e.g. 16G")
                    .help("RAM slots for the routed experts of a MoE model, e.g. 16G; the others read from the SSD when a token routes them. Blank leaves it to the engine, which loads every expert that fits. Restart to apply.")
                pickerRow("Expert file cache", $model.config.run.expertFileCache,
                          options: [("off", "off"), ("on", "on")])
                    .help("Read the streamed experts a decode step waits for through the macOS file cache while memory pressure is normal (serve --expert-file-cache, engine 1.9.1), so an expert read before is a copy of its kept pages instead of an SSD read; a read that finds no page can take longer. Off (the engine default) reads uncached. Restart to apply.")
            }
            if knobs.sparseKv {
                LabeledField("Sparse-KV memory", $model.config.run.sparseKvMemory, width: 120, prompt: "e.g. 1200M")
                    .help("RAM cache of the KV blocks this block-sparse model reads from the SSD, e.g. 1200M; never below the engine's floor. Blank keeps the floor. Restart to apply.")
            }
            Toggle("Verify all draft rows", isOn: $model.config.run.verifyRowsAll)
                .help("Decode-verify every row of each draft block instead of a learned subset. A MoE model's greedy and seeded outputs then repeat run to run, like a dense model's; the full check costs some decode speed. Off leaves it to the engine. Restart to apply.")
        }
    }

    // Right column -- how the model thinks and sees (owner, session 10): the sampling fields
    // (they ride the model profile; the client configs that carry them are on Serve), the effort
    // pickers, thinking knobs and language-only. The run options live in the left column.
    private var modelColumnRight: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The per-request sampling fields (moved from Serve's Client configs, owner session
            // 10): each edit rides the model profile AND mirrors into the serve sampling defaults.
            HStack(spacing: 6) {
                Button("Reset to model card") { model.resetModelProfile() }
                    .buttonStyle(.link)
                    .help(resetHelp)
                Spacer()
            }
            SamplingFieldRow(label: "Temperature",
                             value: clamped(model.samplingBinding("temperature", \.temperature), 0...2),
                             enabled: model.serveClient.carries(.temperature),
                             help: "Sampling temperature, 0 = greedy (deterministic). Every model card in the catalog recommends 1.0 for thinking mode, and the app starts there. Written into the client config and mirrored as the serve default; each model keeps its own value.")
            SamplingFieldRow(label: "Top-p",
                             value: clamped(model.samplingBinding("top_p", \.topP), 0...1),
                             enabled: model.serveClient.carries(.topP),
                             help: "Nucleus sampling cutoff: keep the smallest set of tokens whose probabilities sum to top-p. Many cards recommend 0.95; Mistral 5 uses 1.0.")
            SamplingFieldRow(label: "Top-k",
                             value: clamped(Binding(
                                get: { Double(model.config.sampling.topK) },
                                set: {
                                    let k = Int($0.rounded())
                                    model.config.sampling.topK = k
                                    model.setSamplingDefault("top_k", String(k))
                                }), -1...200),
                             digits: 0,
                             enabled: model.serveClient.carries(.topK),
                             help: "Keep only the k most likely tokens before sampling. 0 or -1 disables top-k; positive values keep that many (verified to 200). Mistral 5 uses 0.")
            SamplingFieldRow(label: "Presence penalty",
                             value: clamped(model.samplingBinding("presence_penalty", \.presencePenalty), -2...2),
                             enabled: model.serveClient.carries(.presencePenalty),
                             help: "Penalizes tokens that have already appeared, which curbs repetition. Splash accepts −2 to 2. The Qwen3.8 card asks for 1.5 with thinking off.")
            SamplingFieldRow(label: "Min-p",
                             value: clamped(model.samplingBinding("min_p", \.minP), 0...1),
                             enabled: model.serveClient.carries(.minP),
                             help: "Drops tokens whose probability is below this fraction of the most likely token's. Splash accepts 0 to 1. Bonsai 2.5 asks for 0.0; Mistral 5 uses 0.005.")
            HStack(spacing: 10) {
                Text("Seed")
                    .lineLimit(1)
                    .frame(width: samplingLabelWidth, alignment: .leading)
                OptionalNumberField(value: $model.config.sampling.seed, placeholder: "random", fallback: 42)
                    .disabled(!model.serveClient.carries(.seed))
                    .opacity(model.serveClient.carries(.seed) ? 1 : 0.4)
                Spacer()
            }
            .help("Fixed seed reproduces outputs, reliably only when the request runs alone with identical cached prefixes; concurrency changes batching and can change results. Written into the OpenCode config's model options and Pi's samplingParams.")
            if let off = cardOffLinkLabel {
                HStack(spacing: 6) {
                    Button(off) { model.applyCardOffSampling() }
                        .buttonStyle(.link)
                        .help(cardOffLinkHelp)
                    Spacer()
                }
            }
            // The effort pickers moved from Serve's "Effort & serve sampling" (owner, session
            // 10): the default rides the model profile; the override is the global force-every-
            // request flag that sits beside it.
            HStack(spacing: 6) {
                Text("Default reasoning effort")
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Picker("Default reasoning effort", selection: model.reasoningEffortBinding) {
                    Text("model default").tag(String?.none)
                    ForEach(model.supportedEfforts, id: \.self) { e in
                        Text(e).tag(String?.some(e))
                    }
                }
                .labelsHidden()
                .fixedSize()
                .help("The effort Splash uses for requests that don't set one, such as the web chat on Default or OpenCode with no variant picked. Clients that ask for an effort get what they ask for, and Anthropic-style clients like Claude Code always say. Every model keeps its own (it rides the model profile). Restart to apply.")
                Spacer()
            }
            HStack(spacing: 6) {
                Text("Override reasoning effort")
                    .fixedSize(horizontal: true, vertical: false)
                Picker("Override reasoning effort", selection: $model.config.run.reasoningEffortOverride) {
                    Text("off").tag("")
                    ForEach(model.supportedEfforts, id: \.self) { e in
                        Text(e).tag(e)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .help("Force one reasoning effort on EVERY chat/responses/messages request whatever the request itself asks (serve --reasoning-effort); none turns thinking off where the model supports it (Mistral 5 and Muse Glimmer serve none as low). Leave off for normal use. It overrules the clients above, which is rarely what you want. The engine refuses both at once, so setting the override holds the Default effort back while it is on. Restart to apply.")
                Spacer()
            }
            LabeledField("Thinking budget", $model.config.run.thinkingTokenBudget, width: 150)
                .help("Thinking tokens for requests that set no budget of their own, e.g. 16384; when it runs out the thinking closes and the answer follows. Blank means no cap (the engine default). Restart to apply.")
            LabeledField("Thinking end text", $model.config.run.thinkingEndText, width: 220, prompt: "engine default")
                .help("Text that ends thinking where the thinking budget runs out (serve --thinking-end-text), e.g. a sentence that turns to the answer, then </think> as its last token. Blank leaves the close the model's chat template writes. Restart to apply.")
            if model.capabilityFlags.strictThinking {
                pickerRow("Finish thinking", $model.config.run.strictThinking,
                          options: [("off", "off"), ("auto", "auto"), ("on", "on")])
                    .help("Never let a reply end inside its opening thinking block (serve --strict-thinking): while the thinking is open, a stop token cannot end the output, so the answer always follows the reasoning. Auto holds only the requests that offer tools; on holds every thinking request; off (the engine default) none. Restart to apply.")
            }
            Toggle("Language only (skip vision)", isOn: $model.config.run.languageOnly)
                .help("Serve text only: skips loading the vision projector, saving memory. Restart to apply.")
        }
    }

    // Directories-only panel for the adapter fields: starts at the current value when it is a
    // local folder (a Hub repo spelling has no directory to start from).
    private func chooseAdapterDirectory(message: String, current: String, assign: (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = message
        if !current.isEmpty, FileManager.default.fileExists(atPath: current) {
            panel.directoryURL = URL(fileURLWithPath: current)
        }
        if panel.runModal() == .OK, let url = panel.url {
            assign(url.path)
        }
    }

    private func chooseLoraDir() {
        chooseAdapterDirectory(message: "Choose the LoRA adapter's folder.",
                               current: model.config.run.loraDir) { model.config.run.loraDir = $0 }
    }

    private func chooseLoopDir() {
        chooseAdapterDirectory(message: "Choose the loop adapter's folder.",
                               current: model.config.run.loopAdapter) { model.config.run.loopAdapter = $0 }
    }

    // Shown only when thinking is actually off AND the model is in the catalog, i.e. only where
    // there is a card to quote.
    private var cardOffLinkLabel: String? {
        guard model.config.sampling.reasoningEffort == "none", let e = model.catalogEntry,
              model.supportedEfforts.contains("none") else { return nil }
        return String(format: "card set for thinking off: %.2f / %.2f / %d · presence %.1f",
                      e.cardOffTemperature, e.cardOffTopP, e.cardOffTopK, e.cardOffPresencePenalty)
    }

    private var cardOffLinkHelp: String {
        guard let e = model.catalogEntry else { return "" }
        return String(format: "Your model card recommends this set when thinking is off: temperature %.2f, top-p %.2f, top-k %d and presence penalty %.1f. Nothing changes until you click it.",
                      e.cardOffTemperature, e.cardOffTopP, e.cardOffTopK, e.cardOffPresencePenalty)
    }

    private var resetHelp: String {
        let serve = " Reasoning effort goes back to model default, Auto goes back on, and language-only resets with it. Other models keep their own settings."
        if let e = model.catalogEntry {
            return "Forget this model's saved settings and go back to its card: temperature \(e.cardTemperature), top-p \(e.cardTopP), top-k \(e.cardTopK), presence \(e.cardPresencePenalty), min-p \(e.cardMinP)." + serve
        }
        return "Forget this model's saved settings and go back to the shipped defaults: the sampling every card in the catalog publishes." + serve
    }

    private func clamped(_ value: Binding<Double>, _ range: ClosedRange<Double>) -> Binding<Double> {
        Binding(
            get: { value.wrappedValue },
            set: { value.wrappedValue = snap($0, range: range) }
        )
    }

    private func modelRow(label: String, id: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(id)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .tag(id)
    }

    // The Custom… slot: the typed ID, the field, and the two ways to keep a model.
    private var customRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                let displayName = model.config.run.servedModelName.isEmpty
                    ? model.config.run.modelID
                    : model.config.run.servedModelName
                Text(model.config.run.modelID.isEmpty
                     ? "no model ID set; pick Custom… and type owner/repo[:variant]"
                     : displayName)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            TextField("owner/repo[:variant]", text: model.customIDBinding)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
            HStack(spacing: 6) {
                if SavedModel.validID(model.config.run.modelID) {
                    Button("Save to list") { saveCustomToList() }
                        .help("Keeps this ID in the picker's Saved section, so switching away and back restores it with its own settings, no retyping.")
                }
                Button("Add local model…") { showAddLocal = true }
                    .help("Serve a GGUF file or model directory already on this Mac, no Hugging Face download.")
                Spacer()
            }
        }
    }

    private func saveCustomToList() {
        let id = model.config.run.modelID
        let repo = id.split(separator: ":").first.map(String.init) ?? id
        let label = repo.split(separator: "/").last.map(String.init) ?? repo
        model.saveModel(id: id, label: label)
    }

    // A selected saved entry: rename inline, or remove from the list (its settings stay
    // saved under the model ID, exactly like a catalog row you stop showing).
    private func savedRows(_ saved: SavedModel) -> some View {
        HStack(spacing: 6) {
            TextField("Name", text: savedLabelBinding(saved.id))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)
            Button("Remove") { model.removeSavedModel(id: saved.id) }
                .help("Removes it from the Saved list. Its sampling and serve settings stay saved under the model ID; re-adding it restores them.")
            Spacer()
        }
    }

    private func savedLabelBinding(_ id: String) -> Binding<String> {
        Binding(
            get: { model.config.savedModels.first { $0.id == id }?.label ?? "" },
            set: { model.renameSavedModel(id: id, to: $0) }
        )
    }

    private func catalogStatusRow(_ entry: CatalogModel) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: entry.onDisk ? "checkmark.circle.fill" : "arrow.down.circle")
                    .foregroundStyle(entry.onDisk ? Color.green : Color.orange)
                // One Text, not two: separate Texts wrap independently, so on a narrow window
                // the note dropped to its own line instead of flowing after the status.
                Text("\(entry.onDisk ? "installed, maps from disk" : "not installed, first start pulls it from Hugging Face") · \(entry.note)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .help((entry.downloadURL.map { "pulls, pinned to commit \($0). " } ?? "")
                  + "serve --revision pins the download to this exact commit, so a later re-upload under the same file name cannot change what loads. The catalog also carries its sha256; the app checks it against the digest Splash records before starting.")
            if !entry.fitsThisMac {
                Label("too large for this Mac's memory, expected to fail",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    // A saved Hub entry reads its installed state off the same disk layout as a catalog row;
    // it tracks the repository's default branch (no revision pin in v1).
    private func hubSavedStatusRow(_ saved: SavedModel) -> some View {
        let onDisk = MachineInfo.weightsDir(for: saved.id) != nil
        return HStack(spacing: 6) {
            Image(systemName: onDisk ? "checkmark.circle.fill" : "arrow.down.circle")
                .foregroundStyle(onDisk ? Color.green : Color.orange)
            Text(onDisk
                 ? "installed, maps from disk"
                 : "not installed, first start pulls it from Hugging Face")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .help("Saved Hub ID, pulled from the repository's default branch. Its full ID and settings stay under \(saved.id).")
    }

    private func localStatusRow(_ local: SavedModel) -> some View {
        let status = Self.localStatus(local)
        return HStack(spacing: 6) {
            Image(systemName: status.ok ? "checkmark.circle.fill" : "exclamationmark.triangle")
                .foregroundStyle(status.ok ? Color.green : Color.red)
            Text(status.text)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
        }
        .help("Served from disk with serve --model-dir; the API reports \(local.id). No Hugging Face download. A GGUF serves text only unless a vision projector is attached; the DFlash2 draft pairs from the Hugging Face cache when one is recorded for the family.")
    }

    // One line about a local entry's files: "local · <path> · <size>", or what is wrong.
    // The (path, mmproj)-keyed cache with a TTL lives in Core (LocalStatusCache) so AppModel
    // can clear it when a download finishes and the harness can test expiry; the sheet's own
    // @State statusKey caching (refreshStatus) sits on top of this.
    static func localStatus(_ local: SavedModel) -> (ok: Bool, text: String) {
        LocalStatusCache.status(local)
    }

    // The KV picker follows the same rule: Auto's pick while Auto is on, the typed value below.
    private var kvSelection: Binding<String> {
        Binding(
            get: { model.config.run.auto ? model.autoKVFormat : model.config.run.kvFormat },
            set: { if !model.config.run.auto { model.config.run.kvFormat = $0 } }
        )
    }
}

struct LabeledField: View {
    let title: String
    // The field's placeholder. Defaults to the title; pass a short hint (e.g. "e.g. 100G") when
    // the title is too long to fit the field's width.
    var prompt: String
    @Binding var text: String
    // nil = the field fills the row to the container's edge (the ⌘, pane's custom-pin URL/SHA
    // rows, owner); a number pins it, as every tab caller does.
    var width: CGFloat?

    init(_ title: String, _ text: Binding<String>, width: CGFloat? = nil, prompt: String? = nil) {
        self.title = title
        self.prompt = prompt ?? title
        self._text = text
        self.width = width
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            if let width {
                field.frame(width: width)
            } else {
                field.frame(maxWidth: .infinity)
            }
        }
    }

    private var field: some View {
        TextField(prompt, text: $text)
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .font(.system(.body, design: .monospaced))
    }
}

// The Add-local-model form: pick the GGUF file or model directory already on disk, name it,
// and keep it in the Saved list. Paths are stored as plain strings -- the app is not sandboxed.
struct AddLocalModelSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var path = ""
    @State private var label = ""
    @State private var apiID = ""
    @State private var mmproj = ""
    // Typing in Name or API ID stops the auto-fill from the file name; re-picking a file
    // resets both.
    @State private var labelEdited = false
    @State private var apiEdited = false
    // localStatus walks the model directory (localWeightsSize); it used to re-run on every
    // keystroke because body re-evaluated. The walk now runs only when apiID/path/mmproj --
    // the inputs it actually reads -- change.
    @State private var statusKey = ""
    @State private var statusResult: (ok: Bool, text: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add local model").font(.headline)
            HStack(spacing: 6) {
                Text("Model")
                    .fixedSize(horizontal: true, vertical: false)
                Text(path.isEmpty ? "no file or directory picked" : path)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(path.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Choose…") { chooseModel() }
                Spacer()
            }
            HStack(spacing: 6) {
                Text("Projector")
                    .fixedSize(horizontal: true, vertical: false)
                Text(mmproj.isEmpty ? "none (a GGUF serves text only)" : mmproj)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(mmproj.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if mmproj.isEmpty {
                    Button("Attach…") { chooseProjector() }
                } else {
                    Button("Detach") { mmproj = "" }
                }
                Spacer()
            }
            .help("A GGUF vision projector file (mmproj-*.gguf) that lets a GGUF target serve images. MLX directories carry their vision tower in the checkpoint and need none.")
            LabeledField("Name", labelBinding, width: 300)
            LabeledField("API ID", apiBinding, width: 300)
                .help("The model name the API reports, like a Hub ID. It defaults to local/<file name>; clients address the model by it.")
            statusLine
            HStack(spacing: 6) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") { add() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canAdd)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onChange(of: apiID) { refreshStatus() }
        .onChange(of: path) { refreshStatus() }
        .onChange(of: mmproj) { refreshStatus() }
    }

    private var statusKeyNow: String { apiID + "\u{1}" + path + "\u{1}" + mmproj }

    private func refreshStatus() {
        statusKey = statusKeyNow
        statusResult = path.isEmpty
            ? nil
            : ModelTab.localStatus(SavedModel(id: apiID, label: label, path: path, mmproj: mmproj))
    }

    private var statusLine: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Cached (refreshStatus): the directory walk must not re-run on Name/API-ID
            // keystrokes or the model's per-second republish while the sheet is open.
            if !path.isEmpty, statusKey == statusKeyNow, let status = statusResult {
                Text(status.text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(status.ok ? Color.secondary : Color.red)
            }
            if !SavedModel.validID(apiID) {
                Text("API ID must be owner/repo[:variant], e.g. local/my-model:Q4_K_M")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if !mmproj.isEmpty, model.config.run.languageOnly {
                Text("Language only is on, which refuses a projector. Turn it off on the Model tab or detach it.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if canAdd, model.config.savedModels.contains(where: { $0.id == apiID }) {
                Text("An entry with this ID already exists; Add updates its path and name.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var canAdd: Bool {
        !path.isEmpty && !label.trimmingCharacters(in: .whitespaces).isEmpty
            && SavedModel.validID(apiID)
            && MachineInfo.localLooksLikeModel(path: path)
    }

    private var labelBinding: Binding<String> {
        Binding(
            get: { label },
            set: { labelEdited = true; label = $0 }
        )
    }

    private var apiBinding: Binding<String> {
        Binding(
            get: { apiID },
            set: { apiEdited = true; apiID = $0 }
        )
    }

    private func chooseModel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if let gguf = UTType(filenameExtension: "gguf") {
            panel.allowedContentTypes = [.directory, gguf]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        path = url.path
        if !labelEdited {
            label = Self.defaultLabel(forPath: path)
        }
        if !apiEdited {
            apiID = SavedModel.localID(forPath: path)
        }
    }

    private func chooseProjector() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let gguf = UTType(filenameExtension: "gguf") {
            panel.allowedContentTypes = [gguf]
        }
        if panel.runModal() == .OK, let url = panel.url {
            mmproj = url.path
        }
    }

    // The file or directory name without its .gguf ending -- what the user calls this model.
    static func defaultLabel(forPath path: String) -> String {
        var name = (path as NSString).lastPathComponent
        if name.lowercased().hasSuffix(".gguf") { name = String(name.dropLast(".gguf".count)) }
        return name
    }

    private func add() {
        guard model.saveModel(id: apiID, label: label, path: path, mmproj: mmproj) else { return }
        model.selectModelID(apiID)
        dismiss()
    }
}

// The sampling rows' label width, shared by every field so they align.
private let samplingLabelWidth: CGFloat = 112

// One sampling row: label (112 pt, shared so the fields align) + numeric text field, greyed
// when the selected client cannot carry the value.
// Local draft text, committed on Enter or focus loss -- deliberately not TextField(value:format:).
// While the server runs, the 1s status poll republishes AppModel, and every redraw re-parses a
// formatted field editor mid-keystroke: a half-typed value came back as a bare integer ("0.7" → 7)
// and the caller's clamp then pinned it to the range ceiling, which is why temperature showed 2.
// Editing while stopped was fine only because nothing was repainting the field.
private struct SamplingFieldRow: View {
    let label: String
    @Binding var value: Double
    var digits: Int = 2
    let enabled: Bool
    let help: String

    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .lineLimit(1)
                .frame(width: samplingLabelWidth, alignment: .leading)
            TextField("", text: $draft)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 90)
                .monospacedDigit()
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.4)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, editing in
                    if !editing { commit() }
                }
            Spacer()
        }
        .help(help)
        .onAppear { draft = Self.text(value, digits: digits) }
        // Focused means the typing belongs to the user; otherwise the field follows the model,
        // since model switches, card resets and per-model profiles all rewrite these values.
        .onChange(of: value) { _, new in
            if !focused { draft = Self.text(new, digits: digits) }
        }
    }

    private func commit() {
        let typed = draft.trimmingCharacters(in: .whitespaces)
                            .replacingOccurrences(of: ",", with: ".")
        guard let parsed = Double(typed) else {
            draft = Self.text(value, digits: digits)   // not a number: restore the current value
            return
        }
        value = parsed                                 // the caller's binding clamps to its range
        draft = Self.text(value, digits: digits)
    }

    // "1", "0.95", "0.7" -- trailing zeros trimmed, so the display matches what the formatted
    // field used to show (fractionLength 0...digits).
    private static func text(_ v: Double, digits: Int) -> String {
        let s = String(format: "%.\(digits)f", v)
        guard digits > 0, s.contains(".") else { return s }
        var out = Substring(s)
        while out.last == "0" { out = out.dropLast() }
        if out.last == "." { out = out.dropLast() }
        return String(out)
    }
}
