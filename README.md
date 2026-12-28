# Microtype

[简体中文](README.zh-CN.md) · [Changelog](CHANGELOG.md) · [MIT License](LICENSE)

A macOS voice input method. Hold Shift, speak, release, and press Space to insert the text at the cursor.

## Why a new voice input method

Most voice input tools (Typees, OpenTypeless, TypeNo, Totype) are companion apps that run in the menu bar or background and listen for a global hotkey. They insert text into the focused field in one of three ways: simulated keystrokes, clipboard paste, or the Accessibility API. This approach works, but it depends on Accessibility authorization, synthetic keyboard events, clipboard handling, and correct refocusing of the target window.

Microtype is not a companion app. It is a macOS input method (`IMKInputController`). Once selected as the input source, macOS delivers key events to it, and the focused text field receives committed text through `NSTextInputClient.insertText(_:replacementRange:)`, the same mechanism used for typed characters.

| | Microtype | Companion-app approach (Typees, OpenTypeless, …) |
|---|---|---|
| Text insertion | Input method protocol (`insertText`) | Accessibility API, simulated keystrokes, or clipboard + ⌘V |
| Clipboard | Not used | Often used; sometimes restored afterwards |
| Focus | Remains in the target field; the panel never becomes key | Target app may need to regain focus |
| Permissions | Input Monitoring for hold detection; Accessibility optional (caret position, Esc fallback) | Accessibility permission usually required for insertion |
| Availability | While Microtype is the active input source | In any app, via a global hotkey |
| Supported targets | Text clients that support macOS input methods: AppKit controls, Chromium/Electron text fields, terminals, editors | Any app that the OS allows the helper to control |

The trade-off is an additional input source: switch to Microtype to dictate, then switch back to your primary layout. When "Use Caps Lock key to switch to and from ABC" is enabled in System Settings, a short Caps Lock press performs the switch.

Because Microtype is the input method itself, key handling stays in one place. The preview panel never takes focus, so the caret position is not disturbed, and the panel remains visible in full-screen apps. The limitation is that Microtype does not operate while another input source is selected.

## Usage

- Hold Shift for 250 ms to start recording. A small panel appears at the caret. If another key is pressed before the threshold, the hold is cancelled, preserving normal Shift+key capitalization. If a printable character is pressed after recording has started (or while transcribing/polishing), the pending dictation is cancelled and the character is typed normally, so a slow Shift+letter still produces an uppercase letter. Scrolling while holding Shift (common for horizontal scrolling in browsers and spreadsheets) likewise cancels dictation instead of opening or keeping the panel.
- Release Shift to transcribe. Press Space to insert the polished text, Enter to insert the raw ASR text, or Esc to cancel. Esc also has a global event-listener fallback, so it works in apps that define their own Esc shortcut and on error panels.
- The panel keeps one header row in every state: microphone icon (switch input device), 8-segment level meter, and settings gear. Text grows up to 8 lines. Polished text is underlined in `#7BF1A8`; raw text shows a trailing `_`.
- While the panel is still open, hold Shift again to record another sentence. Existing text is preserved and is not overwritten.
- Recording lowers system output volume to 20% and restores it afterwards. Silence is filtered locally and is not sent to the ASR service.
- Open settings from the gear button in the preview panel, or via "Microtype 设置…" in the input menu. "退出 Microtype" is in the same menu.

### LLM modes

Settings → LLM → LLM usage (`mode` in `llm.toml`):

- `off` — the LLM is not used; the ASR output is inserted as-is.
- `final` — the LLM is called once after Shift is released and the final transcript is available. This is the default.
- `live` — text is polished during recording. Requests are coalesced: at most one request is in flight, at most once every 2 seconds, and only after at least 3 new characters. Every request includes the full uncommitted raw transcript.

ASR and LLM use any OpenAI-compatible endpoints. Provide `base_url`, `model`, and `api_key`. There is no built-in provider list, account system, or proxy.

## Minimal by design

Microtype is deliberately small in both implementation and behavior.

- Single native Swift/AppKit application. No Electron, Tauri, WebView, Python runtime, or bundled speech model.
- Configuration consists of five TOML files in `~/Library/Application Support/Microtype/`: `general.toml`, `asr.toml`, `llm.toml`, `replacements.toml`, and `debug.toml`. They can be edited manually or through the settings window, and reload automatically when saved.
- No account, history, or telemetry. Audio exists only in memory for the duration of the request.
- Replacement rules support literals and regular expressions, and run before or after the LLM stage. Polish styles are `natural`, `concise`, `formal`, and `custom`; translation is optional.

## Build and install

Requires macOS 13 or later and Command Line Tools. No Xcode project is needed.

```bash
git clone https://github.com/Z2Z-GuGu/microtype.git
cd microtype
scripts/build.sh          # build build/Microtype.app
scripts/install-dev.sh    # copy to ~/Library/Input Methods/
```

1. Open System Settings → Keyboard → Input Sources → Edit → `+` and add **Microtype** (listed under Chinese, Simplified). If it is not listed, close and reopen System Settings, or log out and back in.
2. Switch to the Microtype input source, open settings from the input menu, and fill in the ASR and LLM settings. Use the Test buttons to verify them.
3. In the Debug page, request Microphone and Input Monitoring. If Input Monitoring does not list Microtype, add `~/Library/Input Methods/Microtype.app` with `+`. Return to the settings window and the permission status refreshes.
4. Hold Shift, speak, release, and press Space.

`scripts/package.sh` builds `build/Microtype.dmg`. Development builds are ad-hoc signed; notarized distribution is not configured yet.

## Troubleshooting

- **Microtype is not listed under input sources.** Verify that it is installed at `~/Library/Input Methods/Microtype.app` and that no duplicate exists in `/Library/Input Methods/`. System Settings caches the input source list; reopen it or log out and back in.
- **Holding Shift has no effect.** Grant Input Monitoring. If the prompt was denied earlier, run `tccutil reset ListenEvent com.microtype.inputmethod.microtype`, switch back to Microtype, and request the permission again. Without this permission, Microtype falls back to a toggle trigger.
- **Caps Lock does not return to ABC.** Enable "Use Caps Lock key to switch to and from ABC" in the input source settings, then log out and back in once.
- **Diagnostics.** Logs are written to `~/Library/Logs/Microtype/` (including `caret.log`). Unified log: `log show --last 2m --predicate 'subsystem == "com.microtype.ime"'`.

## How it was built

Microtype was developed entirely by coding agents. The author did not modify the source code; every code change, from the initial commit to the latest fix, was written by agents. The author defined requirements, used the tool daily, and reported issues.

The implementation plan is in [`doc/00_plan.md`](doc/00_plan.md). The manual acceptance checklist is in [`scripts/acceptance.md`](scripts/acceptance.md).

## License

Released under the [MIT License](LICENSE).

## Docs

- [简体中文说明](README.zh-CN.md)
- [Changelog](CHANGELOG.md)
- [Third-party notices](THIRD_PARTY_NOTICES.md)
