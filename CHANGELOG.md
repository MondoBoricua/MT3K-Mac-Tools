# Changelog

## Unreleased

- Optional agent usage limits in the menu bar, with reset times, multiple accounts and alerts at 80% and 90%.
- Catalog: Cursor is now Grok Build and balenaEtcher is now Etcher, following their Homebrew names. Impactor and Hydra are gone because Homebrew deprecated them. 170 items.

## 1.3 — 2026-12-12

### New
- **Diagnóstico: "¿Por qué va lenta?"** A new pane (also in the menu bar popover) records about 30 seconds of the whole Mac, one app or an internet destination and explains what it saw in plain words: up to three findings with the evidence, what speaks against each one and a reversible thing to try. It keeps working when the Mac is saturated, groups processes by program ("node ×122"), separates swap in use from swap activity, and tells you when most of the work comes from short-lived processes. "Una app" can also sample the app's main thread for 10 seconds while you reproduce the lag (experimental) and say what kept it busy. "Internet" times five HTTPS requests to a public site you choose and notes when traffic leaves through a VPN tunnel. Mark the moment you notice the slowdown, repeat and compare two runs, and export a Markdown summary without process names, paths or addresses. Nothing runs in the background and the app never quits processes or changes settings.
- **One-click updates.** When a newer release is out the app shows a notification, the sidebar notice and a line in the menu bar popover. If the GitHub release carries the signed zip, "Instalar y reiniciar" downloads it, checks that it is a newer build signed by the same Developer ID team and notarized, swaps the app atomically (the old copy goes to the Trash) and relaunches. Releases without the zip keep pointing to Patreon, and builds from source are told to update with git. Nothing installs without a click.
- **Flow: transcribe a file.** Drop an audio or video file on the Flow pane (or pick one) and the transcript lands in history and on the clipboard. Works with the Local, Groq and OpenAI providers; cloud uploads are limited to 25 MB of extracted audio.
- **Flow: usage stats.** Words today, words in history, speaking speed and time saved compared with typing.
- **Flow: searchable history.** Search past dictations, copy any of them, show more than the last eight and export everything as Markdown. The menu bar gets "Copiar último dictado".
- **Network meter.** A new menu bar meter shows upload and download speed, with a popover for peaks, session totals, a download history and the local IP. Enable it in Settings; it only samples while it is visible.
- **Import a Brewfile.** "Importar Brewfile…" in the Apps pane reads a Brewfile, shows what is already installed and lets you pick which formulae and casks to install through the normal queue. Taps, Mac App Store apps and VS Code extensions are listed but left to `brew bundle`.
- **Uninstaller.** A new "Desinstalar" pane lists third-party apps, finds what each one leaves in `~/Library` (caches, preferences, containers, logs) with sizes, and moves the app and the checked leftovers to the Trash after a confirmation. Homebrew-managed apps are removed with `brew uninstall --cask`. Apple apps and running apps are never touched.
- The window reopens on the pane you last used.
- **Flow: editable dictionary.** Add replacements by hand (names, brands, acronyms) and remove the ones you no longer want. Case-only fixes such as "github" → "GitHub" now apply.

### Fixes
- Flow no longer overwrites something you copied right after a dictation: the clipboard is restored only if it still holds the dictated text, with rich text, images and multiple items intact, also across back-to-back dictations.
- Flow shows the WhisperKit model that actually loaded after a fallback, and tells a downloaded model from a loaded one.
- Flow: file transcription uses the current audio export API (the old one is deprecated in the macOS 27 SDK).
- Apps and the menu bar count Homebrew updates once (the menu bar counted casks twice), include packages installed from taps, and say "sin verificar" or show the last known result when `brew outdated` fails instead of "all up to date".
- Battery: a truncated or malformed helper answer is treated as no reading instead of "no charge control", so it can no longer switch the pane to the macOS limit or clear the Battery Guard preference.
- Stats and menu bar meters now flag unavailable readings instead of reporting normal pressure, an idle CPU, or empty swap on a failed read.
- Battery: when macOS already owns the charge limit (native Charge Limit on Apple silicon, macOS 26.4+) and the SMC charge keys no longer exist, the Battery Guard pane stops offering the helper and shows the macOS limit with a shortcut to System Settings, and the helper can be removed from the same pane. Where the SMC keys still work, Battery Guard behaves exactly as before.
- Flow: a recording with no voice is discarded instead of being sent to the transcription provider, and the phrases Whisper invents over silence ("Subtítulos realizados por la comunidad de Amara.org", "Gracias por ver el video" on a near-silent clip) are no longer pasted.
- Flow: OpenAI retires its file translation endpoint on 2027-02-26. The provider panel says so, and once it is gone "Translate" with OpenAI shows a clear message pointing to Groq or Local instead of a raw API error.

### Maintenance
- Battery helper: SMCKit updated to its latest upstream commit (cache locking and encoding fixes). swift-argument-parser 1.8.2.

## 1.2 — 2026-11-15

### New
- **Search all of Homebrew.** The catalog search also finds casks and formulae outside the curated list and installs them one by one with the same live log and Terminal hand-off.
- **New version notice.** The sidebar tells you when a newer release is out (one anonymous check per day; switch it off in Settings). The app never downloads or installs anything by itself.
- **Confirm before deleting.** Cache, log, DerivedData and Trash cleanups show what will be freed and ask first.
- Presets list their apps on hover.

### Performance
- The Apps pane no longer rebuilds its 172 rows and checks the disk for each one on every refresh: idle CPU with the pane open dropped from about 6 % to about 1.5 %.

### Fixes
- The install queue skips command-line tools Homebrew already has instead of running `brew install` again.
- Flow: "Translate" with the OpenAI provider uses the model its translation endpoint accepts.
- Install output kept in memory during long installs is capped.
- The Terminal hand-off script quotes app names and package tokens instead of pasting them into shell text.

### Maintenance
- `tools/audit_catalog.py` and a weekly workflow check that every catalog entry still exists and is not deprecated.

## 1.1.1 — 2026-11-15

### Fixes
- Stats and the menu bar popover show the real battery cycle count (it read 0 on recent macOS) and no longer say "charging" while the charge is paused at the limit.

## 1.1 — 2026-11-15

### Catalog
- Removed entries Homebrew disabled or discontinued: Arc, ChatGPT Atlas, OWASP ZAP, Messenger, Codex Desktop and the Gemini CLI formula.
- Windsurf is now Devin Desktop; the three Affinity 2 apps are replaced by the single Affinity app; Kimi CLI is now Kimi Code; the Pencil CLI moved to `@pen.dev/cli`; Python is 3.14.
- Fixed installed-app detection for Burp Suite and Krita.
- Little Snitch and LuLu install in-app instead of handing off to Terminal.
- Suggested Ollama models point at tags that exist in the registry.

### Performance
- The menu bar no longer keeps a full refresh running after its popover closes, and refreshes never stack.
- One shared sampler feeds the menu bar and the Stats pane; CPU, memory, swap, load, uptime, thermal state and memory pressure are read natively instead of launching processes.
- The Homebrew update badge checks at most every 15 minutes, or right after an install or upgrade.
- The System pane no longer launches every check at once; folder sizes load afterwards in the background.

### Battery Guard
- The privileged helper is the single owner of the charge limit; the app keeps its settings in sync with it, including after a helper reinstall.
- Limit and resume sliders apply without pressing "Apply".

### Flow
- The OpenAI provider defaults to `gpt-transcribe` (the previous default is being retired by OpenAI).
- Local transcription uses WhisperKit 1.1.
- The local model is no longer downloaded at launch while Flow is switched off.

### Fixes
- The Stats pane now reports the real thermal state on Apple Silicon.
- Homebrew detection can no longer hang on large output.
- The sidebar shows the actual app version.

## 1.0 — 2026-07-04

Initial open-source release.
