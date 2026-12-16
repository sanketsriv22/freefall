# Freefall

**Hand your Mac a task, watch it do it.** Freefall is a small, native, MIT-licensed macOS app
that drives your Mac with any vision-capable model on [OpenRouter](https://openrouter.ai). You
bring the API key.

Press **⌃⌥⌘Space**, type or say what you want ("rename the screenshots on my Desktop by date",
"find the cheapest direct flight to Lisbon in March in Safari"), and Freefall loops through
*look → decide → act*: it takes a screenshot, asks the model what to do, then clicks, types,
scrolls and presses shortcuts until the job is done. A ring marks every click so you can follow
along. Press **Esc twice** to stop at any time.

## Why this exists

ChatGPT's Skydive gave the Mac app real-time computer control in 2026, but only on paid ChatGPT
plans, and only with OpenAI's models. The open projects closest to it each miss part of the idea:

| Project | Native Mac app | OpenRouter key | Sees the screen and clicks | Open-source license |
|---|---|---|---|---|
| AgentiLoop **Agent!** | ✅ Swift | ✅ | Mostly Accessibility/AppleScript, not screenshots | ❌ PolyForm *Noncommercial* |
| **open-cowork** (Coasty) | Electron plus a local backend, with a sign-in | ✅ (BYOK) | ✅ | ✅ MIT |
| **TuriX-CUA** | Python agent; the packaged app is a separate download | via config | ✅ | partly |
| **Open Dot** (Composio) | Node app on localhost | ✅ | Browser-centric personal agents | none listed |
| **Freefall** | ✅ Swift/SwiftUI, one binary | ✅ only thing it needs | ✅ | ✅ MIT |

## Features

- **Hotkey panel.** ⌃⌥⌘Space opens a floating command bar over any app, without taking focus from it.
- **Type or dictate.** On-device speech recognition when your Mac supports it.
- **Any OpenRouter model** that takes images and calls tools. *Browse* in Settings lists them live with prices.
- **Watch it work.** The step log shows the model's reasoning and every action; a ring pulses where it clicks.
- **Stays out of the way.** While a task runs the panel is see-through and click-through, and it is
  left out of the screenshots, so the model never clicks on it.
- **Stop instantly.** Esc Esc, ⌃⌥⌘Space, or *Stop Task* in the menu bar.
- **Asks before risky steps.** The model must call `ask_user` before sending, buying, deleting or entering credentials.
  An optional *Ask me before every action* mode approves each click.
- **Cost meter.** Steps and the dollar cost OpenRouter reports, live.
- **Multi-monitor aware.** It works on the display your pointer is on when you start.

## Install

Requirements: macOS 14 Sonoma or later, and the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone <this repo> freefall && cd freefall
```

```bash
scripts/bundle.sh
```

```bash
open build/Freefall.app
```

Move `build/Freefall.app` to `/Applications` if you like.

On first launch Settings opens:

1. **OpenRouter API key.** Paste a key from [openrouter.ai/keys](https://openrouter.ai/keys) and click *Save*.
   It is stored in your login Keychain, and is only ever sent to openrouter.ai.
2. **Screen Recording.** Click *Grant…*, enable Freefall, then **quit and reopen** Freefall.
3. **Accessibility.** Click *Grant…* and enable Freefall. This lets it click and type, and see Esc Esc.

Then press ⌃⌥⌘Space and give it a task. (⌃⌥Space and ⌃Space are left alone because macOS uses them to switch input sources.)

> **About rebuilds and permissions.** `bundle.sh` signs ad hoc by default. macOS ties privacy
> grants and Keychain access to the signature, so after each rebuild you may need to re-enable
> Freefall under Screen Recording and Accessibility, and click *Always Allow* on the Keychain prompt.
> To avoid this, sign with a stable identity:
> `SIGN_IDENTITY="Apple Development: you@example.com (TEAMID)" scripts/bundle.sh`.

For development you can also run `OPENROUTER_API_KEY=sk-or-… swift run Freefall`. macOS then
attributes the permissions to your terminal app instead of Freefall, and dictation is unavailable
(there is no Info.plist to declare microphone use, so macOS would terminate the process).

## Choosing a model

Default: `anthropic/claude-sonnet-4.5`. Open Settings → **Browse** to pick from the models
OpenRouter currently lists with both image input and tool calling. In practice:

- Frontier models with explicit computer-use training (Claude Sonnet/Opus, GPT-5-class, Gemini Pro)
  click accurately and recover from mistakes.
- Cheaper vision models work for simple, keyboard-heavy tasks. Lower *Screenshot size* to save tokens.
- If clicks land consistently off-target with a Gemini or Qwen-VL model, set
  **Coordinates → Normalized 0–1000**.

Each step sends one JPEG screenshot (1280 px on the long side by default) plus the recent
conversation. Only the last 3 screenshots stay in context.

## How it works

```
⌃⌥⌘Space ─▶ panel ─▶ task
                     │
      ┌──────────────▼───────────────┐
      │ ScreenCaptureKit screenshot   │  (Freefall's own windows excluded)
      │ + "frontmost app, pointer at" │
      └──────────────┬───────────────┘
                     ▼
      OpenRouter /chat/completions with 11 tools:
      click · move_mouse · drag · scroll · type_text · press_keys
      open_app · open_url · wait · ask_user · done
                     │
                     ▼
      CGEvent mouse/keyboard events, NSWorkspace for apps and URLs
                     │
                     └──── repeat until `done`, the step limit, or Esc Esc
```

The code is split so the agent can be tested anywhere:

- `Sources/FreefallCore`: platform-independent and unit-tested on Linux and macOS. It holds the
  OpenRouter client (retries, error messages, model listing), the tool schemas, tolerant
  tool-argument parsing (string numbers, `[x, y]` arrays, name aliases), coordinate mapping (pixels or
  0–1000 to global screen points across displays), screenshot pruning and the agent loop.
- `Sources/Freefall`: the macOS app. It holds screen capture, input synthesis, the Carbon hotkey,
  the Esc-Esc watcher, the panel, settings, dictation and Keychain storage.

```bash
swift test
```

## Safety

Freefall acts with your permissions, in your logged-in apps. Treat it like handing someone your
unlocked laptop:

- Start with small tasks and watch the first few runs.
- The system prompt makes the model call `ask_user` before irreversible or sensitive actions, and
  treats on-screen text as information, not instructions. This defends against prompt injection
  from web pages and emails, but it cannot rule it out. Turn on *Ask me before every action* for
  anything that matters.
- `open_url` only opens http(s) addresses. `open_app` only launches apps by name.
- Screenshots of your screen go to OpenRouter and the model provider you chose. Check their data
  policies, and OpenRouter's per-provider data settings, before using it near sensitive material.

## Limitations

- It is a screenshot loop, not a live video stream, so each step takes about 2–6 seconds depending
  on the model. It is slower than Skydive's streaming approach, and it handles animation and
  fast-changing screens poorly.
- It works on one display per task: the one under the pointer when you start.
- Key shortcuts assume a US-style layout for letter positions. `type_text` works with any layout and language.
- Early software (0.1). Expect rough edges and please file issues.

## License

MIT. See [LICENSE](LICENSE).
