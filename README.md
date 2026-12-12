# SplashGUI
SwiftUI frontend for the [Splash](https://github.com/incoai/splash) inference engine. Developed because I wasn't aware Splash offered their own desktop app, and I wanted to see stats and specific settings in a layout I liked.

## Features
The top bar is always present, and shows engine status (while loading) and context usage (once loaded). It has a prefill/decode block that'll flip green for whichever the model is currently doing, the server URL (and configurable port setting), the apply & restart button, and the start/stop button. There's 5 tabs with additional settings and information:

### Engine Tab
![SplashGUI Engine tab, showing splash engine settings](images/Engine.png)
Start Splash server when SplashGUI starts, Neural Engine settings, idle/stop config, SSD caching, etc. 

### Model Tab
![Model tab, showing model weight and other load settings](images/Model.png)
The model settings. Shows available settings for a given model, so some will appear/dissappear. Configs are saved on entry and tagged to the model ID, so they'll come back when you toggle back to that model. Sampling settings changed here pass the appropriate args to the Splash server, so it should run as expected with the built-in web chat as well.

### Serve Tab
![Serve tab, showing server, request, and network settings](images/Serve.png)
Serving settings. Serve to LAN, served name, set an API key, allowed hosts and origins, concurrency, etc. JSON templates for OpenCode, Pi, and Zed at the bottom (these auto-fill with the settings from the model page). 

### Logging Tab
![Logging tab, showing options to log requests, include or exclude LAN clients, and log model performance counters,](images/Logging.png)
Logging saves the entire chat transcript (messages, tool calls, responses, etc), using a loopback proxy that claims the set port (8095 by default, meaning Splash itself runs on 8096). Performance samples logs the information from the status page on 1, 5, or 10 second ticks. You can set a date/time range and export as JSON, or human-readable (markdown for transcripts, csv for performance). 

### Status Tab
![status tab, displaying token per second and other stats, plus a chart graphing the main ones](images/Status.png)
Status tab: monitoring. Shows time to first token, prefill, decode, draft acceptance, cache hit, etc. Graphs prefill tok/s, decode tok/s, cache hit percentage, and draft accept percentage. Now shows total RAM and Disk states up top, and then the Splash memory budget details below. 

Massive shout to macmon: [macmon](https://github.com/vladkens/macmon). It’s an MIT licensed, sudo-less “top" type utility. SplashGUI can use it for hardware monitoring. Disabled by default, since it’s a separate download. The app will pull it itself when enabled, or use the homebrew install, which you can get with `brew install macmon`. 

### Additional Features
The settings pane is accessible via the taskbar or command + comma:
![settings pane, showing engine version, macmon, taskbar, and model settings import options](images/SettingsPane.png)
This is where you can check for SplashGUI updates, define the Splash engine version (the pinned version, Homebrew, always latest, or a manual version pin). Toggle macmon on, the taskbar widget, and import your model settings from the stock splash-app Incoai themselves make. 
The taskbar monitor looks like this:

![macOS taskbar widget, showing context, prefill/decode, and some hardware stats](images/Taskbar.png)

The upper light is for the engine itself (red when stopped, yellow when starting, green when running), and the bottom is for memory pressure (green when normal, yellow when under pressure, red when swapping heavily). The Context (X) and memory (M), prefill and decode, CPU (C) and GPU (G), wattage and temp (highest SoC temp), can each be toggled on or off in the drop-down:
![macOS drop-down menu showing hardware and engine status, taskbar widget toggles, and some other settings](images/Dropdown.png)
It shows the engine version, serving IP/port, currently picked model, and lets you start/stop the engine from here. Also has some of the stats presented for an easy glance at what’s going on, and the toggles for the taskbar widget. 

### Issues
If you run into any bugs, don’t like how something is laid out, think I should remove or add anything, please file an Issue here on GitHub. 

## Requirements

- macOS 26.4 or later
- Apple M3 or later (this is a Splash engine requirement)
- Enough RAM for the model you pick 

## Install

Download the latest `SplashGUI-<version>.dmg` from [Releases](https://github.com/cjosie/SplashGUI/releases), open it, and drag SplashGUI to `/Applications`. It is signed and notarized. 

On first launch the app checks for a Homebrew install, if not present then it downloads the Splash engine into its application support directory. Model weights are downloaded from Hugging Face when you start a model.

## Using the server

While the server is running it exposes an OpenAI-compatible API at `http://localhost:8095/v1` (port configurable in the title bar). Any client that speaks that API can point at it. For a quick chat, you can toggle Splash's own webUI on in the Serve tab ("Built in web chat page") .

Turn on "Serve on LAN" (Serve tab) to let other machines on your network connect: the server binds every interface and the title bar shows this Mac's LAN address to copy. There is no API key by default (you can set one in the Serve tab). macOS may prompt to allow incoming connections for the Splash engine the first time.

## Building from source

Requires the Swift 6.2 toolchain (Xcode 26 or the standalone toolchain).

```sh
swift build
scripts/bundle-app.sh --open      # ad-hoc signed build/SplashGUI.app
```

`scripts/bundle-app.sh --release` produces a signed, notarized `SplashGUI-<version>.dmg`.
Set `SIGN_IDENTITY` (a `Developer ID Application` identity) and `NOTARY_PROFILE` (a `notarytool` keychain profile) in the environment first.

## Tests

```sh
scripts/profile-test/run.sh
```

Headless regression for the config store and per-model profiles (drives the real `AppModel`, no GUI). Quit SplashGUI before running it.

## Headless modes

The app binary doubles as a CLI for scripting and CI:

```sh
SplashGUI.app/Contents/MacOS/SplashGUI --install-engine   # install the pinned engine
SplashGUI.app/Contents/MacOS/SplashGUI --auto-profile     # print the derived launch args
SplashGUI.app/Contents/MacOS/SplashGUI --check-model      # verify installed weights' hash
```

## Release

Maintainers only:

```sh
scripts/bundle-app.sh --release
scripts/release.sh                # tags, pushes, and creates the GitHub release
```

## AI Disclosure
I use LLMs for code generation/research/assistance/etc. Built with a combination of Claude Code and (now mostly) open-weight models. Open models used include: DeepSeek V4.1 Flash, GLM 5.3/5.3 flash, Qwen 3.8 Flash-Next and 27B Dense, and Inkling 2 Mini. Now mainly using Qwen4-35b. 

## Contributing

Issues (bugs, feature requests, etc) and pull requests are welcome. Feel free to yell at me if I did something stupid. See [CONTRIBUTING.md](CONTRIBUTING.md) for project info.

## License

[MIT LICENSE](LICENSE). SplashGUI ships no engine code; the Splash engine it manages is licensed separately under Apache-2.0 by its authors.
