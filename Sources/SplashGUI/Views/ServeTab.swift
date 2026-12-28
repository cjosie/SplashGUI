import SwiftUI
import AppKit

// The Serve tab: how the endpoint behaves and who connects. Chromeless like the Model tab
// (owner, session 12, to save space): access left, request behavior right, client configs
// full-width below. Engine hardware (SSD cache, Neural Engine) is on the Engine tab; anything
// that IS the model is on the Model tab.
struct ServeTab: View {
    @EnvironmentObject var model: AppModel
    // The client picker and LAN toggle live in AppModel (serveClient/serveUseLAN): @State
    // here reset to the defaults on every tab switch.
    // The generated config text is rebuilt only when one of its inputs changes (configKeyNow),
    // not on every render -- the 1 s status poll repaints this tab while the server runs.
    @State private var configText = ""
    // Save… failures were swallowed by `try?`: the panel closed and the user believed the
    // config was written. Surfaced here like the session-9 failure lines elsewhere.
    @State private var saveError: String?

    var body: some View {
        SettingsPage {
            HStack(alignment: .top, spacing: 20) {
                accessColumn
                behaviorColumn
            }
            clientConfigsBlock
        }
    }

    // Client configs sit full-width below the columns (owner, session 12): the picker with the
    // LAN check at its right, then the status line and preview. The old two-column split gave
    // the segmented picker a ~547 pt column against its ~558 pt minimum -- that overflow was the
    // min-width jiggle (known-issues.md); full width removes it. The sampling fields the configs
    // carry live on the Model tab.
    private var clientConfigsBlock: some View {
        configColumn
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Columns (chromeless like the Model tab -- owner, session 12)

    // Left: who connects -- LAN + skip-Hub-check inline on top, then the endpoint's name and API
    // key, host/origin lists, chat page. (Owner, session 12: reordered; the "other
    // machines connect to" line was dropped -- the title bar already shows the address.)
    private var accessColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                Toggle("Serve on LAN", isOn: $model.config.run.lanAccess)
                    .help("Let other machines on your network connect: the server binds every network interface instead of this Mac only. Restart to apply. Without an API key (below), anyone on the network can use the model and the chat page. macOS may ask you to allow incoming connections for the Splash engine. This Mac keeps connecting over 127.0.0.1 either way.")
                Toggle("Skip HuggingFace check", isOn: $model.config.run.offline)
                    .help("Start without contacting Hugging Face: the model loads straight from the local cache. Use it on a plane or when the Hub is unreachable; a model that has never been downloaded cannot start this way. Restart to apply.")
                Spacer()
            }
            // Served name names the endpoint, next to the port field in the title bar. It rides
            // the model's profile even though it is edited here -- the tab is presentation.
            LabeledField("Served name", $model.config.run.servedModelName, width: 120)
                .help("An additional model name the API answers to, e.g. qwen27, so client configs stay short and stable across quants. The configs below write it in place of the full Hub ID; responses report it and /v1/models lists it first; setting a name is how you choose the name it's served under. /status keeps reporting the loaded model ID. Every model keeps its own name. Restart to apply.")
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
            StringListEditor(
                title: "Allowed host names",
                prompt: "e.g. host.docker.internal",
                values: $model.config.run.allowedHosts)
                .help("Extra HTTP Host names the server accepts (serve --allowed-host, repeatable). The engine's allow-list is its bind address plus loopback, so a client reaching it by any other name must be named here, e.g. host.docker.internal lets a Docker container on this Mac connect. The LAN address is added automatically when Serve on LAN is on; you do not need to list it. Restart to apply.")
            StringListEditor(
                title: "Allowed origins",
                prompt: "e.g. tauri://localhost",
                values: $model.config.run.allowedOrigins)
                .help("Origins whose pages may call the API from a browser or webview (serve --allowed-origin, repeatable), e.g. tauri://localhost. * allows any origin. Leave empty unless a web client is refused by the engine's origin check. Restart to apply.")
            HStack(spacing: 6) {
                Toggle("Built-in web chat page", isOn: $model.config.run.showWebUI)
                    .help("Serve Splash's built-in chat page at the server URL.")
                // The button only shows when the page is served (--no-webui means no URL to open).
                if model.config.run.showWebUI, model.phase == .ready {
                    Button("Open built-in chat") { openWebChat() }
                }
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // Right: how requests are served -- the chat template, request limits and concurrency, the
    // decode-share knob, sleep behavior. Rows verbatim from the old Chat template + Limits boxes.
    private var behaviorColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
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
            // In the half column the adaptive 230 pt minimum tiles one field per row at the min
            // window width and two at the default -- the fields are narrow, so vertical stacking
            // reads fine (owner agreed, session 12).
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 16)], alignment: .leading, spacing: 12) {
                LabeledField("Max request size", $model.config.run.maxRequestSize, width: 120, prompt: "e.g. 128M")
                    .help("Maximum HTTP request body size (serve --max-request-size), e.g. 128M. Blank leaves the engine default (128M); the shared input budget is max(512M, twice this). Restart to apply.")
                LabeledField("Max image pixels", $model.config.run.maxImagePixels, width: 120, prompt: "e.g. 4194304")
                    .help("Most resized pixels per image (serve --max-image-pixels); bounds the vision scratch one image needs. Blank leaves the engine default (4194304). Acts on vision models; a text-only model ignores it. Restart to apply.")
                LabeledField("Queue limit", $model.config.run.queueSize, width: 120, prompt: "e.g. 32")
                    .help("Requests admitted at once, running or waiting; more get 503 (serve --queue-size), from 1 to 3000 since engine 1.9.3. Blank leaves the engine default: Auto is twice Max concurrent, at least 32. Restart to apply.")
                LabeledField("Max concurrent", $model.config.run.maxConcurrentRequests, width: 120, prompt: "1–64")
                    .help("Requests the engine runs at once, 1 to 64 (serve --max-concurrent-requests; the ceiling was 8 before engine 1.9.1). More let more clients be answered together, each slower, and take memory for their states and arenas; where that leaves less context, the start logs it. At 32 or more, BF16 state format lets memory run more of them. Blank leaves the engine default (4). Restart to apply.")
            }
            SliderNumberField(
                label: "Decode share",
                value: $model.config.run.decodeShare,
                range: 0...1, step: 0.05, digits: 2
            )
            .frame(maxWidth: 420, alignment: .leading)
            .help("A scheduler knob for concurrent requests (serve --decode-share): while a new prompt prefills and other requests are decoding, each unit of prefill time owes this much decode time to the lanes already answering. 0.5 (the default); higher keeps in-flight outputs fast at the cost of the new prompt's TTFT; 0 alternates one command each. A lone request is unaffected. Restart to apply.")
            LabeledField("Decode gap", $model.config.run.decodeGap, width: 120, prompt: "e.g. 500")
                .help("The longest a new prompt's prefill runs at once while other requests decode (serve --decode-gap, engine 1.9.0), whole milliseconds from 1 to 30000; the engine default is 500. Lower keeps in-flight answers smoother beside a long prompt - their wait between tokens stays within about this plus one decode cycle - at the cost of that prompt's speed. A lone request is unaffected. Blank leaves the engine default. Restart to apply.")
            // Engine 1.8.1's power knob at the stock app's three Energy Mode points, beside the
            // other concurrency-shaping one. The field stores whole percents; the picker drives
            // a String view of it.
            pickerRow("GPU share",
                      Binding(get: { String(model.config.run.gpuShare) },
                              set: { if let v = Int($0) { model.config.run.gpuShare = v } }),
                      options: [("High Performance", "100"), ("Balanced", "75"), ("Power Saver", "50")])
            .help("How much GPU time this server claims (serve --gpu-share, engine 1.8.1): High Performance (the default) leaves no pauses; Balanced and Power Saver cap the engine at 75% and 50% of GPU time, so it draws less power and the fans may slow down while answers come about that much slower. Restart to apply.")
            Toggle("Let the Mac sleep while requests run", isOn: $model.config.run.allowIdleSleep)
                .help("Stop asking macOS to keep the machine awake during requests (serve --allow-idle-sleep). Off (the default) the Mac stays awake until requests finish; the display may still sleep. Restart to apply.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func openWebChat() {
        // The port field stays editable while running (a pending change); open the launched
        // run's actual port, like the phase footer does -- not the edited field.
        let port = model.launchedRunConfig?.port ?? model.config.run.port
        if let url = URL(string: "http://127.0.0.1:" + String(port)) {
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

    // What the configs point at right now -- under the picker row; the toggle beside the picker
    // rewrites the endpoint in every config below.
    @ViewBuilder
    private var lanStatusLine: some View {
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
    }

    private var configColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The client list as tabs directly over the JSON it regenerates; the LAN check rides
            // at the picker's right (owner, session 12).
            HStack(spacing: 10) {
                Picker("Client", selection: $model.serveClient) {
                    ForEach(ProviderClient.allCases) { c in
                        Text(c.rawValue).tag(c)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help(model.serveClient.tooltip)
                Toggle("Insert current LAN IP", isOn: $model.serveUseLAN)
                    .disabled(!lanConfigAvailable)
                    .fixedSize()
                    .help("Write the configs with this Mac's LAN address instead of 127.0.0.1, so another machine on the same network can point at this server. Needs Serve on LAN (above). The API has no key, so only use it on a trusted network.")
            }
            lanStatusLine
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
            if let saveError {
                Label(saveError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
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

    private func saveConfig() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = model.serveClient.saveName
        panel.allowedContentTypes = [.json]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try configText.write(to: url, atomically: true, encoding: .utf8)
                saveError = nil
            } catch {
                saveError = "Could not save the config: \(error.localizedDescription)"
            }
        }
    }
}
