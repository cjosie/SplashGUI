import SwiftUI
import AppKit

// The Serve tab: how the endpoint behaves and who connects — access (LAN, hosts, origins, key),
// the served name, effort and server-side sampling defaults, request timing and limits, then the
// client configs that carry the app's per-request sampling. Up top the short stack (Effort +
// Timing) sits left of the tall Access card so the columns end near-equal (the old Requests card
// left ~300 pt of dead space under Access); below, two full-width boxes: the limit fields tiled
// by LazyVGrid (3-up at the minimum window width, 4-up at the default one), then Client configs.
// Engine
// hardware (SSD cache, Neural Engine) is on the Engine tab; anything that IS the model is on
// the Model tab.
struct ServeTab: View {
    @EnvironmentObject var model: AppModel
    // The client picker and LAN toggle live in AppModel (serveClient/serveUseLAN): @State
    // here reset to the defaults on every tab switch.
    // The generated config text is rebuilt only when one of its inputs changes (configKeyNow),
    // not on every render — the 1 s status poll repaints this tab while the server runs.
    @State private var configText = ""

    var body: some View {
        SettingsPage {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 20) {
                    effortSection
                    timingSection
                }
                accessSection
            }
            limitsSection
            clientSection
        }
    }

    // One box for the client story: the per-request sampling fields (left, they ride the model
    // profile) and the generated config (right, the client picker sits over it like tabs). The
    // LAN-IP toggle leads the left column — it rewrites the endpoint inside every config on the
    // right.
    private var clientSection: some View {
        SettingsSection("Client configs") {
            HStack(alignment: .top, spacing: 20) {
                samplingColumn
                    .frame(width: 300, alignment: .leading)
                configColumn
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Access

    private var accessSection: some View {
        SettingsSection("Access") {
            Toggle("Serve on LAN", isOn: $model.config.run.lanAccess)
                .help("Let other machines on your network connect: the server binds every network interface instead of this Mac only. Restart to apply. Without an API key (below), anyone on the network can use the model and the chat page. macOS may ask you to allow incoming connections for the Splash engine. This Mac keeps connecting over 127.0.0.1 either way.")
            if model.config.run.lanAccess {
                HStack(spacing: 6) {
                    Text("Other machines connect to")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("http://" + (MachineInfo.lanIPv4Address ?? "no leased address") + ":"
                         + String(model.config.run.port) + "/v1")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                }
            }
            StringListEditor(
                title: "Allowed host names",
                prompt: "e.g. host.docker.internal",
                values: $model.config.run.allowedHosts)
                .help("Extra HTTP Host names the server accepts (serve --allowed-host, repeatable). The engine's allow-list is its bind address plus loopback, so a client reaching it by any other name must be named here — e.g. host.docker.internal lets a Docker container on this Mac connect. The LAN address is added automatically when Serve on LAN is on; you do not need to list it. Restart to apply.")
            StringListEditor(
                title: "Allowed origins",
                prompt: "e.g. tauri://localhost",
                values: $model.config.run.allowedOrigins)
                .help("Origins whose pages may call the API from a browser or webview (serve --allowed-origin, repeatable), e.g. tauri://localhost. * allows any origin. Leave empty unless a web client is refused by the engine's origin check. Restart to apply.")
            HStack(spacing: 6) {
                Text("API key")
                    .fixedSize(horizontal: true, vertical: false)
                SecureField("none (no key required)", text: $model.config.run.apiKey)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: 260)
                Spacer()
            }
            .help("Require this key as a bearer token or x-api-key on every route but the chat page, /health and /ready (serve --api-key). It is passed to the engine through its environment, never on its command line, so it does not show in the process list. Leave empty to require no key. Restart to apply.")
            // Served name names the endpoint, next to the port field in the title bar. It rides
            // the model's profile even though it is edited here — the tab is presentation.
            LabeledField("Served name", $model.config.run.servedModelName, width: 120)
                .help("An additional model name the API answers to, e.g. qwen27, so client configs stay short and stable across quants. The configs below write it in place of the full Hub ID; /status keeps reporting the loaded model ID. Every model keeps its own name. Restart to apply.")
            Toggle("Report served name in responses", isOn: $model.config.run.announceServedName)
                .disabled(model.config.run.servedModelName.isEmpty)
                .help("Responses report the served name and /v1/models lists it first; off (the engine default) they report the loaded model ID. Needs a served name. Restart to apply.")
            HStack(spacing: 6) {
                Toggle("Built-in web chat page", isOn: $model.config.run.showWebUI)
                    .help("Serve Splash's built-in chat page at the server URL.")
                // The button only shows when the page is served (--no-webui means no URL to open).
                if model.config.run.showWebUI, model.phase == .ready {
                    Button("Open built-in chat") { openWebChat() }
                }
                Spacer()
            }
            Toggle("Serve offline (skip Hub check)", isOn: $model.config.run.offline)
                .help("Start without contacting Hugging Face: the model loads straight from the local cache. Use it on a plane or when the Hub is unreachable; a model that has never been downloaded cannot start this way. Restart to apply.")
        }
    }

    // MARK: Effort & serve sampling

    private var effortSection: some View {
        SettingsSection("Effort & serve sampling") {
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
                    ForEach(CatalogModel.allEfforts, id: \.self) { e in
                        Text(e).tag(e)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .help("Force one reasoning effort on EVERY chat/responses/messages request whatever the request itself asks (serve --reasoning-effort); none turns thinking off. Leave off for normal use — it overrules the clients above, which is rarely what you want. The engine refuses both at once, so setting the override holds the Default effort back while it is on. Restart to apply.")
                Spacer()
            }
            StringListEditor(
                title: "Serve sampling defaults",
                prompt: "e.g. temperature=1.0",
                values: $model.config.run.samplingDefaults)
                .help("The SERVER's fallback value of a sampling parameter for requests that name none (serve --sampling-default, repeatable), as NAME=VALUE. Names: temperature, top_p, top_k, presence_penalty, frequency_penalty, repetition_penalty, min_p. Not a duplicate of the sampling fields below: those are what the client configs this app writes SEND; a client that sends nothing at all gets these. Leave empty to let the engine use the served model family's published sampling. Restart to apply.")
            HStack(spacing: 6) {
                Text("Chat template file")
                    .fixedSize(horizontal: true, vertical: false)
                TextField("the model's own", text: $model.config.run.chatTemplateFile)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: .infinity)
                Button("Choose…") { chooseChatTemplate() }
            }
            .help("A Jinja chat template that renders every request in place of the model's own (serve --chat-template-file), read once at serve start. For experiments and parity work; leave blank to serve the model as its card intends. Restart to apply.")
        }
    }

    // MARK: Requests

    // The duration fields — the short card that balances the left column against Access.
    private var timingSection: some View {
        SettingsSection("Timing") {
            LabeledField("Idle release", $model.config.run.idleRelease, width: 120)
                .help("How long the engine keeps its memory wired without a request: a duration such as 30m or 2h, or off. The engine's own default is 10m, after which the next request pays a weight restore and a slower first prefill. off keeps the weights resident until POST /v1/memory/release.")
            LabeledField("Request timeout", $model.config.run.requestTimeout, width: 120, prompt: "e.g. 30m")
                .help("Time before a queued or in-flight request expires with 504 (serve --request-timeout): seconds, or with an s, m or h suffix, e.g. 30m. Blank means no timeout (the engine default). Restart to apply.")
            LabeledField("Stop grace", $model.config.run.shutdownTimeout, width: 120, prompt: "e.g. 10s")
                .help("On a stop, the time requests already running get to finish while new ones get 503 (serve --shutdown-timeout): seconds or s, at most 15; 0 or off ends them at once. Blank leaves the engine default (5s). Restart to apply.")
        }
    }

    // Full-width on purpose: the narrow limit fields tile 3-up at the minimum window width
    // (1040) and 4-up at the default one (1240) — the 230 pt adaptive minimum is what makes
    // it so — which is what keeps the top row's columns near-equal height.
    private var limitsSection: some View {
        SettingsSection("Limits & concurrency") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 16)], alignment: .leading, spacing: 12) {
                LabeledField("Max request size", $model.config.run.maxRequestSize, width: 120, prompt: "e.g. 128M")
                    .help("Maximum HTTP request body size (serve --max-request-size), e.g. 128M. Blank leaves the engine default (128M); the shared input budget is max(512M, twice this). Restart to apply.")
                LabeledField("Max image pixels", $model.config.run.maxImagePixels, width: 120, prompt: "e.g. 4194304")
                    .help("Most resized pixels per image (serve --max-image-pixels); bounds the vision scratch one image needs. Blank leaves the engine default (4194304). Acts on vision models; a text-only model ignores it. Restart to apply.")
                LabeledField("Queue limit", $model.config.run.queueSize, width: 120, prompt: "e.g. 32")
                    .help("Requests admitted at once, running or waiting; more get 503 (serve --queue-size). Blank leaves the engine default (32). Restart to apply.")
                LabeledField("Max concurrent", $model.config.run.maxConcurrentRequests, width: 120, prompt: "1–8")
                    .help("Requests the engine runs at once, 1 to 8 (serve --max-concurrent-requests). More let more clients be answered together, each a little slower, and take memory for their states; where that leaves less context, the start logs it. Blank leaves the engine default (4). Restart to apply.")
            }
            SliderNumberField(
                label: "Decode share",
                value: $model.config.run.decodeShare,
                range: 0...1, step: 0.05, digits: 2
            )
            .frame(maxWidth: 420, alignment: .leading)
            .help("When a long prompt prefills while other requests decode, each prefill slice owes this fraction of its own duration to the decoding lanes. 0.5 default; higher keeps in-flight outputs fast at the cost of the new prompt's TTFT; 0 alternates one command each. Only matters under concurrency.")
            Toggle("Let the Mac sleep while requests run", isOn: $model.config.run.allowIdleSleep)
                .help("Stop asking macOS to keep the machine awake during requests (serve --allow-idle-sleep). Off (the default) the Mac stays awake until requests finish; the display may still sleep. Restart to apply.")
        }
    }

    private func openWebChat() {
        if let url = URL(string: "http://127.0.0.1:" + String(model.config.run.port)) {
            NSWorkspace.shared.open(url)
        }
    }

    private func chooseChatTemplate() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the Jinja chat template to render every request with."
        let current = model.config.run.chatTemplateFile
        if !current.isEmpty, FileManager.default.fileExists(atPath: current) {
            panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent()
        }
        if panel.runModal() == .OK, let url = panel.url {
            model.config.run.chatTemplateFile = url.path
        }
    }

    private var samplingColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Use LAN IP for other machines", isOn: $model.serveUseLAN)
                .disabled(!lanConfigAvailable)
                .help("Write the configs with this Mac's LAN address instead of 127.0.0.1, so another machine on the same network can point at this server. Needs Serve on LAN (above). The API has no key, so only use it on a trusted network.")
            if !model.config.run.lanAccess {
                Text("Serve on LAN is off (above); these configs only work on this Mac.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if let ip = MachineInfo.lanIPv4Address {
                // verbatim: a LocalizedStringKey Text would group the port as "8,095".
                Text(verbatim: model.serveUseLAN
                     ? "Configs point at http://\(ip):\(model.config.run.port). Keep this Mac on the same network."
                     : "Configs point at http://127.0.0.1:\(model.config.run.port) (this Mac). Turn the toggle on for another machine.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("No LAN address is leased right now; configs keep 127.0.0.1.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Button("Reset to model card") { model.resetModelProfile() }
                    .buttonStyle(.link)
                    .help(resetHelp)
                Spacer()
            }
            SamplingFieldRow(label: "Temperature",
                             value: clamped($model.config.sampling.temperature, 0...2),
                             enabled: model.serveClient.carries(.temperature),
                             help: "Sampling temperature, 0 = greedy (deterministic). Every model card in the catalog recommends 1.0 for thinking mode, and the app starts there. Written into the client config; each model keeps its own value.")
            SamplingFieldRow(label: "Top-p",
                             value: clamped($model.config.sampling.topP, 0...1),
                             enabled: model.serveClient.carries(.topP),
                             help: "Nucleus sampling cutoff: keep the smallest set of tokens whose probabilities sum to top-p. The model cards recommend 0.95.")
            SamplingFieldRow(label: "Top-k",
                             value: clamped(Binding(
                                get: { Double(model.config.sampling.topK) },
                                set: { model.config.sampling.topK = Int($0.rounded()) }), 1...100),
                             digits: 0,
                             enabled: model.serveClient.carries(.topK),
                             help: "Keep only the k most likely tokens before sampling. The model cards recommend 20; Splash honours larger values (verified to 200).")
            SamplingFieldRow(label: "Presence penalty",
                             value: clamped($model.config.sampling.presencePenalty, -2...2),
                             enabled: model.serveClient.carries(.presencePenalty),
                             help: "Penalizes tokens that have already appeared, which curbs repetition. Splash accepts −2 to 2. The Qwen3.8 card asks for 1.5 with thinking off.")
            SamplingFieldRow(label: "Min-p",
                             value: clamped($model.config.sampling.minP, 0...1),
                             enabled: model.serveClient.carries(.minP),
                             help: "Drops tokens whose probability is below this fraction of the most likely token's. Splash accepts 0 to 1. The Bonsai card asks for 0.05 in thinking mode.")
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
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                Text("logit_bias isn't supported: Splash refuses any request that sets it")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
            Text("The app sends no requests itself; these values reach Splash through the config beside them.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var configColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The client list as tabs directly over the JSON it regenerates.
            Picker("Client", selection: $model.serveClient) {
                ForEach(ProviderClient.allCases) { c in
                    Text(c.rawValue).tag(c)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help(model.serveClient.tooltip)
            Text(configCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(configText)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: 300)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            )
            HStack(spacing: 10) {
                Button("Copy") {
                    copyToClipboard(configText)
                }
                Button("Save…") { saveConfig() }
                Spacer()
            }
            if model.serveClient == .opencode {
                Text("Paste the providers block into ~/.config/opencode/opencode.jsonc. It adds SplashGUI to /models and its efforts to /variants; it does not set your default model, small model, or agents.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.serveClient == .zed {
                Text("Zed keeps API keys out of settings.json: export SPLASH_API_KEY=local before launching Zed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.serveClient == .claudeCode {
                Text("Merge the env block into ~/.claude/settings.json, and unset ANTHROPIC_API_KEY in the shell so Claude Code uses the local token.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.serveClient == .codex {
                Text("Add this to ~/.codex/config.toml, and export SPLASH_API_KEY=local before launching Codex.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.serveClient == .pi {
                Text("Merge the providers block into ~/.pi/agent/models.json. `splash pi` writes the same entry and launches Pi with --provider splash. Sampling rides in samplingParams; the card's thinking-off set rides in samplingParamsByThinkingLevel.off.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { refreshConfigText() }
        // The text embeds the port, sampling, served name and model ID as well as the client
        // and LAN toggle, so the key covers all of them: the cache rebuilds when any input
        // changes, never on the 1 s poll repaints.
        .onChange(of: configKeyNow) { refreshConfigText() }
    }

    // The inputs clientConfigText embeds; Equatable so one onChange watches them all.
    private struct ConfigKey: Equatable {
        let client: ProviderClient
        let useLAN: Bool
        let port: Int
        let sampling: SamplingDefaults
        let servedModelName: String
        let modelID: String
        let lanAccess: Bool
        let languageOnly: Bool
        let modalities: [String]?
        let rendersLaterSystem: Bool?
    }

    private var configKeyNow: ConfigKey {
        ConfigKey(client: model.serveClient,
                  useLAN: model.serveUseLAN,
                  port: model.config.run.port,
                  sampling: model.config.sampling,
                  servedModelName: model.config.run.servedModelName,
                  modelID: model.config.run.modelID,
                  lanAccess: model.config.run.lanAccess,
                  languageOnly: model.config.run.languageOnly,
                  modalities: model.status?.inputModalities,
                  rendersLaterSystem: model.status?.rendersLaterSystem)
    }

    private func refreshConfigText() {
        configText = model.clientConfigText(for: model.serveClient, useLAN: model.serveUseLAN)
    }

    private var lanConfigAvailable: Bool {
        model.config.run.lanAccess && MachineInfo.lanIPv4Address != nil
    }

    private var configCaption: String {
        var text = model.serveClient.configCaption
        if model.providerContextTokens.estimate {
            text += " · the context limit is an estimate until the server runs"
        }
        return text
    }

    // Shown only when thinking is actually off AND the model is in the catalog, i.e. only where
    // there is a card to quote.
    private var cardOffLinkLabel: String? {
        guard model.config.sampling.reasoningEffort == "none", let e = model.catalogEntry else { return nil }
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

    private func saveConfig() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = model.serveClient.saveName
        panel.allowedContentTypes = model.serveClient == .codex ? [.plainText] : [.json]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            try? configText.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

// The sampling column's label width, shared by every field in it so the fields align.
private let samplingLabelWidth: CGFloat = 112

// One sampling row: label (112 pt, shared so the fields align) + numeric text field, greyed
// when the selected client cannot carry the value.
// Local draft text, committed on Enter or focus loss — deliberately not TextField(value:format:).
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

    // "1", "0.95", "0.7" — trailing zeros trimmed, so the display matches what the formatted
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
