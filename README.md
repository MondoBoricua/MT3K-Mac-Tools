<p align="center">
  <img src="img/MT3K-square.png" alt="MT3K Mac Tools" width="128" />
</p>

<h1 align="center">MT3K Mac Tools</h1>

<p align="center">
  A native macOS setup utility for installing apps, managing developer tools, and applying opinionated Mac tweaks.
</p>

<p align="center">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-6-orange?style=for-the-badge&logo=swift">
  <img alt="macOS" src="https://img.shields.io/badge/macOS-14%2B-blue?style=for-the-badge&logo=apple">
  <img alt="SwiftUI" src="https://img.shields.io/badge/UI-SwiftUI-0A84FF?style=for-the-badge">
  <img alt="CI" src="https://github.com/MondoBoricua/MT3K-Mac-Tools/actions/workflows/ci.yml/badge.svg">
  <a href="https://www.patreon.com/MT3K"><img alt="Patreon" src="https://img.shields.io/badge/Patreon-Get_the_app-FF424D?style=for-the-badge&logo=patreon"></a>
</p>

---

**MT3K Mac Tools** is a native SwiftUI app for setting up a Mac fast: install curated apps and CLIs, adopt existing apps into Homebrew, track Brew updates, and run admin-level browser hardening scripts from one clean interface.

Think **Chris Titus winutil**, but built for macOS, SwiftUI, Homebrew, and the way Mac power users actually work.

<p align="center">
  <img src="img/mt3k-mac-tools-screenshot.png" alt="MT3K Mac Tools app screenshot" />
</p>

<table align="center">
  <tr>
    <td align="center"><img src="img/menubar-popover.png" alt="Menu bar popover: live CPU/GPU/RAM/disk/battery stats and quick toggles" width="260"></td>
    <td align="center"><img src="img/ram-stats-popover.png" alt="Per-metric RAM meter with pressure, usage history and top processes" width="290"></td>
    <td align="center">
      <img src="img/flow-popover.png" alt="MT3K Flow dictation popover" width="280"><br><br>
      <img src="img/displays-popover.png" alt="Displays popover: brightness, resolution and notch control" width="280">
    </td>
  </tr>
  <tr>
    <td align="center"><sub>Menu bar suite</sub></td>
    <td align="center"><sub>Per-metric meters</sub></td>
    <td align="center"><sub>Flow dictation · Displays</sub></td>
  </tr>
</table>

## Download

- **🚀 Ready-to-run app (signed):** patrons ($5+) on [**Patreon**](https://www.patreon.com/MT3K) support development and get a voice in the roadmap. Since 1.3 the signed, notarized zip is also attached to each [GitHub release](https://github.com/MondoBoricua/MT3K-Mac-Tools/releases), which is what lets the app update itself.
- **🛠️ Build from source:** free forever. See [Build From Source](#build-from-source).

Requires macOS 14 or later on Apple Silicon. See the [changelog](CHANGELOG.md) for what is new.

## What It Does

- **Usage limits** adds an optional menu bar robot for Claude Code, Codex, Google Antigravity, Grok Build and Cursor, with extra accounts in Settings.
- **Diagnóstico** compares two 30-second captures of CPU, memory pressure and swap activity. You can also sample an app’s main thread or time five HEAD requests to a public HTTPS destination, then export a redacted Markdown report.
- Installs from a curated **170-item catalog** across Browsers, AI/Coding, Dev, Cybersecurity, Productivity, Design, Communication, Cloud, Utilities, and Media.
- Detects what is already installed through **Homebrew** and `/Applications`.
- Shows app states directly in the catalog:
  - `Instalar`
  - `Open / VIA BREW`
  - `Open / EN /APPLICATIONS`
  - `Instalar / VIA BREW` when adopting an existing app into Brew
  - `Actualizar` when Brew reports an update
- Searches the **whole Homebrew index** from the same search box, beyond the curated catalog.
- Supports sequential install queues with multi-select checkboxes.
- Includes setup presets like Developer base, AI coding, Security toolkit, and Creator.
- Streams install logs live from Brew/npm/curl.
- Handles `.pkg`-based casks by handing off to Terminal so sudo has a real TTY.
- Runs Brave Debloat/Restore through macOS Authorization Services with a session-long admin grant.
- **MT3K Flow**: native dictation with a global hotkey — local transcription via WhisperKit (offline) or cloud (Groq/OpenAI), optional cleanup with a local Ollama model, learned corrections, and paste-into-frontmost-app.
- **Battery Guard**: charge-limit control on Apple Silicon via a signed privileged helper that enforces the limit autonomously (SMC charge inhibit), even with the app closed. On Macs running macOS 26.4+ where Apple's own Charge Limit owns charging and the SMC charge keys are gone, the pane steps aside: it shows the macOS limit and lets you remove the now-unneeded helper, while Macs with working SMC keys keep every Battery Guard control.
- **Displays / Power / Stats / Ollama** panes: multi-display brightness & gamma, power management, a live system stats dashboard, and a local Ollama model manager.
- Menu bar suite: main popover with live CPU/GPU/RAM/disk/battery/Ollama status and quick toggles (Caffeine, Battery Guard), plus optional compact per-metric meters.
- Asks before deleting anything in the storage cleaner, and tells you when a newer version is out. When the release carries the signed zip it can install it for you after checking that it is a newer, notarized build from the same Developer ID team; otherwise it points to Patreon.
- Ships as a tiny native `.app` bundle, not a Chromium/webview monster.

## Highlights

### Native Mac App

Built with Swift 6, SwiftUI, AppKit, Security, IOKit, and Foundation. Two third-party Swift packages, each scoped to one feature: [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) (local CoreML transcription for Flow) and [SMCKit](https://github.com/srimanachanta/SMCKit) (SMC access for the Battery Guard helper, pinned revision).

### Homebrew-Aware Catalog

MT3K understands the difference between:

- app exists in `/Applications`
- app is installed through Brew
- app has a Brew update available
- app needs Terminal because its cask contains a `.pkg`

That means it can open installed apps, install missing ones, upgrade outdated Brew packages, or adopt an existing `.app` into Brew with `--force`.

### Brave Debloat

The Browsers tab includes a Brave policy tool that disables noisy or unwanted Brave features:

- Rewards
- Wallet
- VPN
- AI Chat
- News
- Talk
- Playlist
- Speedreader
- Wayback Machine
- P3A
- Stats Ping
- Web Discovery

It writes managed preferences at the system level and includes a restore path.

### Installer Methods

The catalog supports:

| Method | Example | Notes |
|---|---|---|
| Homebrew cask | `brew install --cask firefox` | GUI apps |
| Homebrew formula | `brew install git` | CLI tools |
| Brew tap | `brew install pear-devs/pear/pear-desktop` | External taps |
| npm global | `npm install -g @pen.dev/cli` | JS CLIs |
| Direct DMG | Architecture-aware download | Uses `hdiutil` |
| GitHub latest | Release asset resolver | Regex-based asset matching |

## Included Examples

The catalog includes tools like:

- Browsers: Brave, Firefox, Chrome, LibreWolf, Zen, Opera
- AI/Coding: Claude, Codex CLI, Claude Code, Ollama, LM Studio, Grok Build (Cursor), Devin Desktop, Zed, Pear Desktop
- Dev: Git (Homebrew), Node.js, GitHub CLI, OrbStack, iTerm2, Ghostty, tmux, Fish
- Cybersecurity: Wireshark, Burp Suite CE, Proxyman, nmap, ffuf, sqlmap, hashcat
- Productivity: Notion, Obsidian, Linear, Logseq, Craft, LibreOffice
- Utilities: Raycast, Rectangle, Stats, Latest, Caffeine, Keka, AppCleaner, Windows App
- Media: VLC, IINA, Moonlight, Spotify, OBS, GeForce Now

## Build From Source

Requirements:

- macOS 14 or newer
- Xcode Command Line Tools
- Swift 6 toolchain

Clone and build:

```bash
git clone https://github.com/MondoBoricua/MT3K-Mac-Tools.git
cd MT3K-Mac-Tools
swift build
```

Run from SwiftPM:

```bash
swift run
```

Build a proper `.app` bundle:

```bash
./bundle.sh release
open "dist/MT3K Mac Tools.app"
```

Debug bundle:

```bash
./bundle.sh debug
```

## Distribution Note

`bundle.sh` signs with a **Developer ID Application** certificate when one exists in the Keychain (hardened runtime + timestamp, helper signed with its own identifier), and falls back to ad-hoc signing otherwise. If a `notarytool` keychain profile named `mt3k-notary` exists, it also notarizes and staples the bundle automatically; without it, the app remains signed but unnotarized.

## Architecture

```text
MT3KMacToolsApp
├─ ContentView              Sidebar navigation
├─ BrowsersView             Brave Debloat/Restore + browser installs
├─ AppsView                 Catalog dashboard, filters, presets, queue
├─ DevView / SystemView     Dev health checks + reversible system tweaks
├─ Flow*                    Dictation: state, hotkey, local/cloud engines, HUD
├─ BatteryGuardView         Charge-limit UI over the privileged helper
├─ DisplayManagementView    Multi-display brightness/gamma
├─ StatsDashboard           Live system stats (shared StatsParsers)
├─ MenuBar*                 Bridge, main popover, compact metric meters
├─ OllamaPanel              Local Ollama model manager
├─ InstallCoordinator       Shared install/update/queue state
├─ BrewState                Brew/node/install/update detection
├─ AdminAuth                Authorization Services wrapper
├─ ScriptRunner             Process execution + script discovery
├─ Catalog                  Static app catalog
├─ Sources/BatteryGuardCore Pure guard decision logic (shared with tests)
├─ Sources/MT3KBatteryHelper  Root daemon: SMC writes + autonomous limit
└─ scripts/
   ├─ install_package.sh    Generic package dispatcher
   ├─ install_brew.sh       Homebrew installer handoff
   ├─ brave_debloat.sh      Managed Preferences writer
   └─ brave_restore.sh      Brave policy cleanup
```

## Testing

Unit tests (Swift Testing) cover the pure logic: catalog integrity, stats/battery parsers, Flow text cleanup, Ollama Cloud detection, and — most importantly — the Battery Guard daemon's decision logic:

```bash
swift test
```

CI runs `swift build` + `swift test` on every push via GitHub Actions.

## Why Native?

This project started as Electron, moved to Tauri, and landed on SwiftUI.

| Version | Stack | Result |
|---|---|---|
| Electron | Chromium + Node | Worked, but huge |
| Tauri 2 | Rust + WebView | Smaller, still web UI |
| SwiftUI | Native macOS | Tiny, fast, Mac-native |

The current app is a native Mac utility with native dialogs, menus, sheets, authorization, and window behavior.

## Safety Model

MT3K does not pass arbitrary user input into install scripts.

- Installable packages are defined in `Catalog.swift`.
- Admin scripts are bundled and resolved by name.
- Homebrew installs run as the current user, never as root.
- Admin scripts use macOS Authorization Services.
- `.pkg`-backed casks use Terminal handoff for a real sudo prompt.

## Common Commands

```bash
swift build
swift run
./bundle.sh release
open "dist/MT3K Mac Tools.app"
pkill -f "MT3K Mac Tools"
```

## Roadmap Ideas

- Dedicated screenshot gallery
- More system tweak modules
- Dotfiles/bootstrap workflows
- Better CLI-only installed state UI
- Version comparison for direct DMG and GitHub-release apps
- Export/import install presets

## Support on Patreon

MT3K Mac Tools is free and open source. If it saves you time setting up a
Mac, consider supporting development on [Patreon](https://www.patreon.com/MT3K).

Patrons ($5+) keep the project going and get a voice in the roadmap. Building
from source stays free.

## License

MIT — see [LICENSE](LICENSE).
Agent logos by Lobe Icons and robot by Lucide. See [third-party notices](THIRD_PARTY_NOTICES.md).

---

Built by **MT3K** for people who would rather configure a Mac once and get back to building.
