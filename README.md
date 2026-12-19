# Glide

[![Build](https://github.com/tonmoyborah/glide/actions/workflows/build.yml/badge.svg)](https://github.com/tonmoyborah/glide/actions/workflows/build.yml) ![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue) ![Swift](https://img.shields.io/badge/Swift-5%20%7C%206-orange) [![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

**Hands-free slides for macOS.** Say "next slide" and your presentation moves on.

Glide is a small floating pill that sits on top of everything, including full-screen presentations. It listens for a few spoken commands and presses the right key in whatever app is in front: Google Slides in Chrome, Keynote, PowerPoint, Canva, a PDF, anything that moves slides with the arrow keys.

- **Fast.** It acts on Apple's live, word-by-word transcript, so the slide moves while you're still finishing the phrase.
- **Private.** On macOS 26+, speech recognition runs entirely on your Mac. On older macOS it uses the on-device model when your Mac has one, and otherwise falls back to Apple's speech service. Glide itself sends nothing anywhere.
- **Ignores normal talk.** "Next, let's look at revenue" does nothing; "next slide" moves the slide.
- **Never steals focus.** You can click and drag the pill, and your presentation keeps the keyboard.

## Install

You need macOS 14 or later and Apple's command-line developer tools (`xcode-select --install` if you don't have them). Glide works best on macOS 26 or later with Xcode 26 / Swift 6.2+ tools, where it uses Apple's newer speech engine. Older tools still build it with the classic engine.

```bash
git clone https://github.com/tonmoyborah/glide.git
cd glide
./install.sh
```

The script builds Glide from source and puts it in `~/Applications`. Building it yourself means there's no unsigned download for macOS to block.

The first time it opens, macOS asks for three permissions:

| Permission | Why |
|---|---|
| Microphone | To hear you |
| Speech Recognition | To turn your voice into text, on this Mac |
| Accessibility | To press the slide key in another app. Click the pill, then switch Glide on |

Glide also needs **Dictation** on: System Settings → Keyboard → Dictation. Apple's speech recognition doesn't run without it, and the pill tells you if it's off.

## Use it

| Say | Glide presses |
|---|---|
| "next slide", "go forward" | Right Arrow |
| "go back", "previous slide" | Left Arrow |

- **Click the pill** to pause and resume (useful during Q&A). While paused, the mic is off.
- **Drag** it anywhere. It remembers where you left it.
- **Right-click** it, or click the waveform icon in the menu bar, for options: change the key (Right Arrow, Enter, Space, Page Down), hide the pill, open at login, quit.
- To start it again after quitting, press ⌘Space, type **Glide**, and press Enter.

A practice deck is in [`demo/practice-deck.html`](demo/practice-deck.html). Open it in Chrome, click the page once, and talk.

## Tune it to your voice

Recognizers mishear some accents in consistent ways. Glide already accepts common mishearings such as "next side", "next light" and "next line". To add your own:

1. Turn on transcript logging and restart Glide:
   ```bash
   defaults write local.glide.voiceslides logTranscripts -bool true
   ```
2. Present for a minute, then read `~/Library/Logs/Glide.log` (menu → Show Log) to see how your "next slide" was transcribed.
3. Add that spelling to the `next` or `previous` list in [`Sources/Matcher.swift`](Sources/Matcher.swift), then run `./install.sh`.

Turn logging off again with `defaults delete local.glide.voiceslides logTranscripts`.

**If you change the code often:** each rebuild makes macOS ask for the three permissions again, because it sees a new build as a different app. To stop that, run `scripts/create-signing-cert.sh` once. It creates a self-signed certificate in your login keychain, and builds signed with it keep their permissions.

## How it works

- **Audio:** `AVAudioEngine` streams the mic. A speech-gated automatic gain lifts quiet voices without blasting the first word after a pause.
- **Recognition:** on macOS 26+, Apple's `SpeechAnalyzer` / `SpeechTranscriber` with live draft results and per-word timestamps. On older macOS it falls back to `SFSpeechRecognizer`. It prefers your regional English model; Indian English is picked automatically for an India region.
- **Matching:** commands are matched as whole phrases with word boundaries, across the top transcript, alternative transcripts and per-word alternatives. One spoken command fires once even though the recognizer revises its draft several times, because matches are tied to the stretch of audio they came from.
- **Keys:** `CGEvent` posts the key to the frontmost app. The pill is a non-activating `NSPanel`, so it never takes focus.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Pill says "Turn on Dictation" | System Settings → Keyboard → Dictation → on |
| Pill says "Allow Accessibility" | Click it and switch Glide on in the list |
| Permission is on, but Glide still asks | A rebuild changed the app's identity. Remove Glide from the list with **–** and add it again, or run `tccutil reset All local.glide.voiceslides` and reopen Glide |
| Slides don't move | Click the presentation once so it's the front window |

## Uninstall

```bash
./uninstall.sh
```

## License

MIT. See [LICENSE](LICENSE).
