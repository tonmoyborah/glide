# Devlog

Newest first. One entry per working session: what changed, what I learned, what's next.

---

## 2026-12-19: Packaged for GitHub

- Added `install.sh`, `uninstall.sh`, a README and an MIT license, so anyone can clone and install.
- Builds from source for the Mac's own architecture. The new speech engine compiles only with a Swift 6.2+ toolchain, so older setups still build.
- Published at github.com/tonmoyborah/glide. Corrected the README privacy note: before macOS 26 the engine can fall back to Apple's servers.
- Full transcripts in the log are now opt-in. By default only commands and their trigger words are logged.

## 2026-12-17: Made it reliable for a real presentation

Rehearsed with it, and it kept needing "next slide" said three times. Fixed in this order:

1. **Nothing worked at all:** Apple's speech recognizer silently fails when macOS **Dictation** is off (`kLSRErrorDomain 201`). The pill now says so instead of showing "Listening".
2. **Permissions reset on every rebuild:** ad-hoc signed apps get a new identity per build. Fixed with a self-signed signing certificate (`scripts/create-signing-cert.sh`).
3. **Words dropped after pauses:** `SFSpeechRecognizer` restarts its transcript after a pause and loses the first words, which is exactly when you say "next slide". Moved to `SpeechAnalyzer` (macOS 26), which handles continuous speech properly. It also has an Indian English model.
4. **First "next slide" after a pause distorted:** my automatic gain cranked up to 12× during silence and clipped the next word. Now it only adapts while you speak and holds through pauses, with a soft limiter.
5. **One command firing twice:** the engine sends a draft and then a final version of the same words. Matches are now tied to their stretch of audio, so a command fires once.
6. **Accent:** added "next line" and "next night" as accepted versions of "next slide".

Lesson: log the raw transcripts before tuning anything. Every real fix came from reading what the recognizer actually produced.

## 2026-12-16: First version

- Native Swift app: floating non-activating pill, mic → speech recognition → phrase matcher → key press.
- No Xcode project; `swiftc` and a shell script build the `.app`.

---

## Ideas

- Custom phrases from the menu instead of editing `Matcher.swift`
- "First slide" / "last slide" / "go to slide 5"
- A global hotkey to pause
- A signed, notarized release for people without developer tools
