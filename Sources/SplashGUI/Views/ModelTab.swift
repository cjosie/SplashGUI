import SwiftUI
import UniformTypeIdentifiers

// The Model tab: which model this Mac serves and everything that IS the model — sizing, KV and
// state precisions, memory knobs, thinking, verification. Tab flow: Engine → Model → Serve →
// Start (toolbar). Server-wide behavior lives on the Serve tab; engine/SSD/ANE on the Engine tab.
struct ModelTab: View {
    @EnvironmentObject var model: AppModel
    @State private var showAddLocal = false
    @State private var importStatus: String?

    var body: some View {
        // The server controls (Start/Stop, port, chips, context slot) live in the custom
        // title bar — see ServerToolbarControls in StatusWidgets.swift + RootView.titleBar.
        SettingsPage {
            SettingsSection("Model") {
                if model.stockSplashAvailable {
                    HStack(spacing: 8) {
                        Button("Import settings from Splash…") { confirmStockImport() }
                            .help("Brings the model, serve settings and local models you set in the stock Splash app into this app. Splash's own API key lives in the macOS Keychain and is never read here.")
                        Text("from the stock Splash app")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let importStatus {
                            Text(importStatus)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                modelColumn
                    .frame(maxWidth: 640, alignment: .leading)
            }
        }
        .safeAreaInset(edge: .bottom) {
            logPane
        }
        .sheet(isPresented: $showAddLocal) {
            AddLocalModelSheet().environmentObject(model)
        }
    }

    // The two columns are separate computed properties: inline they push the GridRow's
    // result-builder tree past the type-checker's complexity limit.

    private var modelColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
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
                .help("Context limit: a number with optional K, e.g. 100K or 131072. Lower frees KV memory. With Auto on, the app sizes it from this Mac's GPU memory and the model's weights, up to 262144 tokens.")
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
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(model.config.run.auto)
                .help("KV cache precision. BF16 is fastest at long contexts and exact; INT8 halves KV memory for RAM-constrained machines, but slows decode at depth and can cost accuracy (4-bit KV exists in Splash but is not offered here). With Auto on, the app picks BF16 and only drops to INT8 when BF16 would leave under a 32K window. Restart to apply.")
            }
            // Schema-10 model-shape pickers. Each shows the engine's own default as the first
            // segment; at that value nothing is passed on the command line.
            pickerRow("Weights", $model.config.run.weights, options: [("original", "original"), ("auto", "auto")])
                .help("How this model's weights load (serve --weights). Original: weights load exactly as on-disk. Auto: BF16/F16 are loaded at Q8_0, about half their memory and the bytes a token reads. Smaller tensors and MXFP8 tensors are left alone. Restart to apply.")
            if model.memoryKnobs.state {
                pickerRow("Recurrent state", $model.config.run.stateFormat, options: [("fp32", "fp32"), ("bf16", "bf16")])
                    .help("Storage precision of the running requests' recurrent state (serve --state-format). bf16 halves each state's memory; cached states store int8 codes in either format unless Cached state below says exact. Restart to apply.")
                pickerRow("Cached state", $model.config.run.cachedStates, options: [("int8", "int8"), ("exact", "exact")])
                    .help("Storage precision of the SSD-cached recurrent states (serve --cached-states). int8 takes about a quarter of an fp32 state, and a restored state can differ at near ties; exact keeps the Recurrent state format's own, so a restore is bit-for-bit. Restart to apply.")
            }
            pickerRow("Activations", $model.config.run.activations, options: [("engine default", ""), ("auto", "auto"), ("bf16", "bf16")])
                .help("Activation precision (serve --activations). engine default: the model's own, bf16 for Inkling-2, auto for every other model, where auto rounds activations to 8 bits on the GPUs that multiply twice as fast that way (M5 and later). bf16 keeps every activation bf16, for evaluations and bf16 parity. Restart to apply.")
            LabeledField("Thinking budget", $model.config.run.thinkingTokenBudget, width: 150)
                .help("Thinking tokens for requests that set no budget of their own, e.g. 16384; when it runs out the thinking closes and the answer follows. Blank means no cap (the engine default). Restart to apply.")
            LabeledField("Thinking end text", $model.config.run.thinkingEndText, width: 220, prompt: "engine default")
                .help("Text that ends thinking where the thinking budget runs out (serve --thinking-end-text), e.g. a sentence that turns to the answer, then </think> as its last token. Blank leaves the close the model's chat template writes. Restart to apply.")
            if model.capabilityFlags.strictThinking {
                Toggle("Finish thinking", isOn: $model.config.run.strictThinking)
                    .help("Never let a reply end inside its opening thinking block (serve --strict-thinking): while the thinking is open, a stop token cannot end the output, so the answer always follows the reasoning. Off is the engine default. Restart to apply.")
            }
            if model.capabilityFlags.loops {
                LabeledField("Loop adapter", $model.config.run.loopAdapter, width: 220, prompt: "owner/repo:folder")
                    .help("A looped-Qwen4 adapter's folder (serve --loop-adapter), local or a Hub repository as OWNER/REPO:FOLDER. Example: sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t2 runs the loop it names over this Qwen4-35B-A3B model, repeating its middle layers two or three times a token. Blank serves the model unlooped. Restart to apply.")
            }
            if model.memoryKnobs.ple {
                LabeledField("PLE memory", $model.config.run.pleMemory, width: 120)
                    .help("RAM held for the PLE n-gram table of a Qwen3.8-Flash-Next GGUF, e.g. 2G; the rest streams from the SSD. Blank leaves it to the engine, which streams when RAM cannot hold the whole table. Restart to apply.")
            }
            if model.memoryKnobs.expert {
                LabeledField("Expert memory", $model.config.run.expertMemory, width: 120)
                    .help("RAM slots for the routed experts of a MoE model, e.g. 16G; the others read from the SSD when a token routes them. Blank leaves it to the engine, which loads every expert that fits. Restart to apply.")
            }
            if model.memoryKnobs.sparseKv {
                LabeledField("Sparse-KV memory", $model.config.run.sparseKvMemory, width: 120)
                    .help("RAM cache of the KV blocks this block-sparse model reads from the SSD, e.g. 1200M; never below the engine's floor. Blank keeps the floor. Restart to apply.")
            }
            Toggle("Verify all draft rows", isOn: $model.config.run.verifyRowsAll)
                .help("Decode-verify every row of each draft block instead of a learned subset. A MoE model's greedy and seeded outputs then repeat run to run, like a dense model's; the full check costs some decode speed. Off leaves it to the engine. Restart to apply.")
            Toggle("Language only (skip vision)", isOn: $model.config.run.languageOnly)
                .help("Serve text only: skips loading the vision projector, saving memory. Restart to apply.")
        }
    }

    // A label + segmented picker row (the schema-10 format pickers). `options` pairs display
    // text with the value stored; the stored value equal to the engine's default emits no flag.
    private func pickerRow(_ title: String, _ selection: Binding<String>, options: [(String, String)]) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Picker(title, selection: selection) {
                ForEach(options, id: \.1) { text, value in
                    Text(text).tag(value)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
        }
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
                Text(model.config.run.modelID.isEmpty
                     ? "no model ID set; pick Custom… and type owner/repo[:variant]"
                     : model.config.run.modelID)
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

    // Preview the stock-Splash import, confirm it in a sheet that lists every change, then
    // apply. The preview runs the same pure merge the apply uses, so what is listed is exactly
    // what lands.
    private func confirmStockImport() {
        guard let result = model.previewStockImport() else { return }
        let alert = NSAlert()
        alert.messageText = "Import settings from Splash?"
        var body = result.changes.isEmpty ? "Nothing importable was found." : result.changes.joined(separator: "\n")
        if !result.skipped.isEmpty {
            body += "\n\nNot imported:\n" + result.skipped.joined(separator: "\n")
        }
        body += "\n\nSettings you never changed in Splash keep this app's own defaults. A running server keeps its current arguments until restarted."
        alert.informativeText = body
        alert.addButton(withTitle: "Import")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let applied = model.importStockSplash() {
            importStatus = "imported \(applied.changes.count) setting\(applied.changes.count == 1 ? "" : "s")"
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

    @ViewBuilder
    private var logPane: some View {
        VStack(spacing: 0) {
            Divider()
            ZStack(alignment: .topTrailing) {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(model.logTail.isEmpty
                             ? "no log output yet"
                             : model.logTail.joined(separator: "\n"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(model.logTail.isEmpty ? .tertiary : .secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .id("logEnd")
                    }
                    .frame(height: 170)
                    .onChange(of: model.logTail.count) {
                        proxy.scrollTo("logEnd", anchor: .bottom)
                    }
                }
                if !model.logTail.isEmpty {
                    Button {
                        let text = model.logTail.joined(separator: "\n")
                        copyToClipboard(text)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Copy the log to the clipboard")
                    .help("Copy the log to the clipboard")
                    .padding(6)
                }
            }
        }
        .background(.bar)
    }
}

struct LabeledField: View {
    let title: String
    // The field's placeholder. Defaults to the title; pass a short hint (e.g. "e.g. 100G") when
    // the title is too long to fit the field's width.
    var prompt: String
    @Binding var text: String
    var width: CGFloat

    init(_ title: String, _ text: Binding<String>, width: CGFloat, prompt: String? = nil) {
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
            TextField(prompt, text: $text)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: width)
                .font(.system(.body, design: .monospaced))
        }
    }
}

// The Add-local-model form: pick the GGUF file or model directory already on disk, name it,
// and keep it in the Saved list. Paths are stored as plain strings — the app is not sandboxed.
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
    // keystroke because body re-evaluated. The walk now runs only when apiID/path/mmproj —
    // the inputs it actually reads — change.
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

    // The file or directory name without its .gguf ending — what the user calls this model.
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
