# PineNotch (松果灵动岛)

[中文](README.md) | [English](README_EN.md)

A lightweight, native 120Hz Dynamic Island command center for macOS that brings **Claude Code**, **OpenAI Codex**, **Google Antigravity**, and **Orca** into your Mac's notch — with live status monitoring, inline quick reply, context-window alerts, multi-vendor quota tracking, and a drag-and-drop file shelf.

> 100% local · Zero telemetry · Never uploads chats or credentials · MIT License

### New in v1.1: PinePet, the notch squirrel

A tiny pixel squirrel hangs upside down from the bottom edge of the notch, hugging its own pinecone while you work:

- **When an Agent needs your decision**: it runs under the orange bell and taps it, and the bell really shakes. Open the panel and it stops nagging.
- **When a task finishes**: the green bubble bounces, the squirrel dashes over, grabs a reward pinecone, takes three bites, and ends with puffed-up hamster cheeks.
- **It plays with you**: drag its pinecone for a tug-of-war, poke it and it slips, swipe the mouse past quickly and it hides inside the notch before peeking out, or wiggle the cursor slowly below it and it chases with its paws.
- **It stays out of the way**: compact 1:1 size by default. Clicks are only caught when the cursor is right on the squirrel or its pinecone; everywhere else passes straight through. Switch to "look only" or turn it off completely. With the squirrel off, the squirrel itself costs no power (the notch's baseline session monitoring still runs and is unrelated to the squirrel).
- Open **Settings → PinePet** to change the size, pick the mouse mode, and preview Tug-of-war / Slip / Hide / Tap the bell / Reward pinecone with one click.

---

## Option 1: Let Your AI Agent Install It (Recommended)

Copy and paste this prompt directly into **Claude Code / Codex / Cursor / Antigravity**:

```text
Please install and launch the open-source macOS app PineNotch for me:
1. Run the official installer: curl -fsSL https://raw.githubusercontent.com/songguo-ai/PineNotch/main/scripts/install.sh | bash
2. If GitHub Releases cannot be fetched directly, clone https://github.com/songguo-ai/PineNotch.git and run ./scripts/install.sh --from-source to build and install locally.
3. Ensure it is installed to /Applications/PineNotch.app with quarantine attributes cleared, launch it, and report the result.
```

---

## Option 2: One-Line Terminal Install

```bash
curl -fsSL https://raw.githubusercontent.com/songguo-ai/PineNotch/main/scripts/install.sh | bash
```

To build directly from source instead of downloading a Release:

```bash
git clone https://github.com/songguo-ai/PineNotch.git
cd PineNotch
./scripts/install.sh --from-source
```

---

## Option 3: No-Code Install (GitHub Releases)

1. Download **`PineNotch-v1.1.4-macOS.dmg`** (or `.zip`) from the [latest Release](https://github.com/songguo-ai/PineNotch/releases/latest).
2. Open the `.dmg` and drag **`PineNotch.app`** into **`Applications`**.
3. Launch **PineNotch** from Applications or Spotlight.

### macOS Gatekeeper ("Unidentified Developer" / "Damaged")

PineNotch is an open-source, ad-hoc signed build (not notarized with a paid Apple Developer account). On first launch, choose either quick step:

- **GUI**: Click Cancel/OK, then open **System Settings → Privacy & Security** and click **Open Anyway** near the bottom.
- **Terminal**: Run one command to clear the macOS quarantine attribute:

```bash
xattr -cr /Applications/PineNotch.app
```

---

## Key Features

- **Native 120Hz Liquid-Glass Notch**: Seamless fit around the physical MacBook notch, optional "Follow Main Display" mode for external monitors, auto-hide in fullscreen, `< 1%` idle CPU.
- **Whisper Alerts & Inline Reply**: Non-intrusive 2-second horizontal notch notifications when an Agent finishes, needs a decision, or hits an error; expand inline to read the core conclusion, attach screenshots, reply directly, or jump straight to the session window.
- **3-Layer Smart Summary Engine**: Extracts the conclusion and actionable choices right on the first screen, with one-click full reply expansion.
- **Real-Time Hooks & Global Hotkey**: Local Unix domain socket (`~/.pinenotch/hook.sock`) bridges tool approval and question prompts from Claude Code, Codex, and Antigravity; global blind-reply hotkey (`⌘⇧Space` by default).
- **Context Meter & Multi-Vendor Quotas**: Track context usage with one-click `/compact`, handoff summary, or fresh-session launch; monitor Claude, Codex, and Antigravity quota windows and burn-rate pace on one screen.
- **File Shelf, Clipboard History & Demo Privacy Mask**: Drop files/screenshots onto the notch to stage or forward directly to an Agent; one-click Demo Privacy Mode masks real project names, paths, and emails during screen recordings while keeping every interaction live.
- **Away Mobile Push**: Optional Feishu Webhook, Bark, or Telegram alerts when your Mac is locked or idle (event type only by default; details are opt-in).
- **PinePet (v1.1)**: A pixel squirrel hanging under the notch that taps the bell when you need to decide and celebrates finished tasks with a reward pinecone; play tug-of-war with it, clicks pass through everywhere else, it slows its frame rate when idle and uses nothing when turned off.

---

## Requirements, Supported Agents & Privacy

| Item | Details |
| --- | --- |
| **macOS** | macOS 14.0 (Sonoma) or newer |
| **Architecture** | Apple Silicon (`arm64`) prebuilt Release; Intel Macs can build locally with `--from-source` |
| **Supported Agents** | **Claude Code**, **OpenAI Codex** (CLI / Desktop), **Google Antigravity**, **Orca** |
| **Permissions** | **Optional Accessibility** only if you want direct inline sending to standalone desktop apps (Claude / Codex / Antigravity), automatic switching across Orca multi-tab / Bot threads, or reading Antigravity's settings quota text. Orca sessions send with zero window switching via CLI. |
| **Privacy** | Local by default, no analytics or telemetry. Caches, preferences, and the local socket live under `~/.pinenotch/` (`ai.songguo.pinenotch`). All outbound network requests fall into three categories:<br>1. **Lightweight update check (on by default, toggleable in Settings)**: checks `api.github.com` for the latest GitHub Release at most once per 24 hours after launch or wake, sending only the app version and ETag—never user, session, path, or device data—and never downloads or overwrites automatically.<br>2. **Official quota queries (direct, only when local credentials exist)**: when local Claude Code or Codex login credentials are present, queries Anthropic / OpenAI official endpoints directly with your own read-only credentials to display remaining quota, with no third-party relay.<br>3. **Optional Away Push (off by default)**: when enabled, it sends only the event type (task finished / waiting for approval / waiting for an answer), never task titles, commands, or questions; those details are sent to your Feishu / Bark / Telegram endpoint only if you enable "Include task details in push". Where push endpoints and tokens are stored: builds signed with an Apple Developer Team ID use the macOS Keychain; open-source self-built / ad-hoc signed builds use `~/.pinenotch/credentials.json`, readable only by your user (file `0600`, folder `0700`, follows `PINENOTCH_HOME`), so upgrades never trigger repeated system password prompts. Neither ever writes them to plain-text preferences (UserDefaults). |

---

## Building & Packaging from Source

```bash
# Run unit tests
swift test

# Build Release .app, .dmg, .zip, and SHA256SUMS.txt into dist/
./scripts/package-release.sh

# Run privacy & branding audit (sources + compiled binary)
./scripts/audit-privacy.sh
```

See [ROADMAP.md](ROADMAP.md) for upcoming plans and [LICENSE](LICENSE) (MIT).
