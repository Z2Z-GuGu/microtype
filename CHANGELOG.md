# Changelog

All notable changes to Microtype are documented in this file. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [0.1.0] - 2026-12-24

First release.

### Added

- macOS input method built on `IMKInputController`, with no Accessibility-based typing and no clipboard use. Committed text goes through `NSTextInputClient.insertText(_:replacementRange:)`.
- Hold-to-talk on Shift (250 ms threshold; another key pressed before the threshold cancels the hold, so Shift+letter still types capitals). Configurable trigger keys and a toggle fallback when Input Monitoring is not granted.
- Non-activating preview panel anchored to the caret: microphone input picker, 8-segment level meter, settings gear, auto-grow up to 8 lines, `#7BF1A8` underline for polished text, always-visible header, and support for full-screen apps.
- Key flow while dictating: Space commits polished text, Enter commits raw ASR text, Esc cancels (with a global CGEventTap fallback for apps that consume Esc), partial Space commit during live polish, and re-record with Shift while the panel is open without losing earlier text.
- Three LLM usage modes via `llm.toml` `mode`: `off` (ASR only), `final` (one call after release, default), and `live` (polish during recording). Legacy `enabled = false` maps to `off`.
- Live polish with coalesced requests: one request in flight, throttled to about one every 2 seconds with at least 3 new characters, and full uncommitted raw transcript sent each time.
- OpenAI-compatible ASR client (multipart WAV upload) and LLM client (SSE streaming), with configurable base URL, model, API key, timeouts, and key-from-environment option.
- Silence gate: no speech means no ASR request. Silent audio is filtered before partial and final transcription to avoid hallucinated text.
- System output volume ducking to 20% while recording, with a smooth 0.5 s ramp and restore on completion or cancel.
- TOML configuration (`general`, `asr`, `llm`, `replacements`, `debug`) generated on first run with `0600` permissions, hot-reloaded on save.
- Literal and regex replacement rules in `replacements.toml`, run in `asr` and `llm` stages; literal targets are injected into the polish prompt as a dictionary.
- Polish styles `natural`, `concise`, `formal`, `custom`, plus optional translation to a target language.
- Settings window (open from the preview panel gear or the input menu) with General, ASR, LLM, Replacements, and Debug pages; test buttons for ASR and LLM; audio input device dropdown; permission status with request buttons; paste support.
- Diagnostics: unified logging under `com.microtype.ime`, caret positioning trace in `~/Library/Logs/Microtype/caret.log`, optional redacted HTTP dumps, and per-stage timings in the panel.
- Build and test scripts without an Xcode project: `build.sh`, `install-dev.sh`, `test.sh`, `selftest.sh`, `logcheck.sh`, `verify.sh`, `package.sh` (DMG).
- Caps Lock switching back to ABC via `TICapsLockLanguageSwitchCapable` and the Simplified Chinese input mode definition.

### Fixed

Issues found during development and fixed before the first release:

- Empty or missing recordings on Bluetooth microphones, and capture sessions that stalled after a device error. Audio capture now uses a bare HAL input unit in the hardware's native format on a background queue, with a startup watchdog and stale-queue recovery.
- Main-thread stalls and input-switching lag during recording. All CoreAudio, volume ducking, WAV assembly, and silence detection work moved off the main thread.
- Preview panel invisible in full-screen apps, or anchored to the app's top-left corner instead of the caret. The panel now uses a non-activating `screenSaver`-level window and validates caret rectangles (rejecting degenerate rects and cross-checking with Accessibility when the caret is at offset 0).
- Esc failing to cancel the panel in apps with their own Esc shortcut, and error panels becoming unclosable. Added a global Esc fallback.
- A slow Shift+letter (past the 250 ms hold threshold) started recording and swallowed the letter. A printable character pressed during recording, transcription, or polishing now cancels the pending dictation and is delivered to the app, so Shift+letter types an uppercase letter. Shift+mouse-wheel/trackpad scrolling (commonly used for horizontal scrolling) also cancels the hold and never opens the panel.
- Re-recording while a panel was open deleting the previous text; earlier text is now kept as a prefix and new text is appended.
- The panel header row hiding after Shift was released; it now stays visible in every state.
- Hallucinated fillers on silent audio (such as repeated "没有"); silent recordings are no longer sent to ASR.
- Shift hold detection running when Microtype was not the active input source, which could trigger recordings and permission prompts unexpectedly.
- Caps Lock not switching back to ABC, caused by the input mode declaring a Latin repertoire entry.
- The settings window did not accept pasted text.
- The ASR test action crashed.
- Live polish sent a request for every partial transcript; requests are now coalesced and carry the full uncommitted text.
- Preview panel not appearing while recording, ASR and LLM still ran. After switching desktop or full-screen Spaces, the panel window could remain bound to an earlier Space even though it was ordered front. It is now re-bound to the active Space whenever it is shown.
- Window and caret trace issues where a stale client was reused after switching input source or focused window.
- Caret queries passing the document selection offset to `IMKTextInput.attributes(forCharacterIndex:lineHeightRectangle:)`. That index is relative to the inline session; with no marked text, index 0 is the current selection (the same approach used by Squirrel and fcitx5). The offset query returned unrelated or out-of-screen rectangles, so the panel could land near the mouse pointer instead of the caret. Caret lookup now asks index 0 first; `firstRect` is only a fallback.
