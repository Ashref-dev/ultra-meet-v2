<p align="center"><img src="docs/cover.png" alt="Ultra Transcribe" width="820"></p>

# Ultra Transcribe

**Meeting notes for the AI-native era.** Ultra Transcribe is a macOS menu-bar app for teams that meet often and need clear notes fast. Start a meeting in one click, get an accurate transcript that shows what you said and what your colleagues said, then turn it into a summary, decisions and action items when you need them.

- **One click from the menu bar.** Meetings start instantly and name themselves. No window to manage, no Dock icon.
- **Clear speaker labels.** Your microphone is recorded as **You** and your Mac's call audio as **Colleagues**, on separate tracks. Recording never changes what you hear: a Bluetooth headset's microphone is left closed so it keeps playing in full quality.
- **Transcribed on your Mac, while you talk.** Qwen3-ASR runs locally on Apple Silicon by default, with Whisper, Cohere, Parakeet, Granite and Voxtral one download away, and the transcript is ready seconds after you stop. Quiet voices and whispers are picked up. Audio is never uploaded.
- **Multilingual by design.** People can switch languages sentence by sentence; you choose which languages your meetings use.
- **Two modes.** On this Mac: local speech models and OpenRouter notes, nothing uploaded. Superwhisper cloud: ElevenLabs Scribe v2 and the language models of your Superwhisper plan (Sonnet, Haiku, GPT, Gemini), through your own account.
- **Knows who is who.** Add the people you meet once; colleagues are told apart by voice on your Mac and named in every meeting after. Pick who is on the call in advance, or let Slack huddles fill it in.
- **Ask your meetings.** Questions across every meeting, answered with links to the exact lines, by your own OpenAI, Anthropic or OpenRouter key, or the Codex or Claude Code CLI you're signed in to.
- **AI notes on demand.** Click **Analyze with AI** to send the transcript text to the OpenRouter model you choose, with templates for different kinds of meetings.

Ultra Transcribe is built for consensual meetings. Let participants know when you record.

By [achraf.tn](https://achraf.tn) · [ultra.achraf.tn](https://ultra.achraf.tn)

## Install

Download the latest release from [Releases](https://github.com/Ashref-dev/ultra-meet-v2/releases), unzip it and move **Ultra Transcribe** to Applications. Requires an Apple Silicon Mac with macOS 15 or later.

This pre-release is signed for development and not yet notarized. On first launch, right-click the app and choose **Open**. The download contains no speech models; a short setup walks through microphone and Mac audio permission, downloads the speech model you pick, sets your languages and an optional OpenRouter key.

Updates: Settings → Credits checks for new releases and installs them in place, after verifying that the download is Ultra Transcribe signed by the same developer. The app also checks once a day and tells you when a new version is out; you can turn that off.

## Use

- **Left-click** the menu-bar icon for the recorder: choose You and Colleagues, then **Start recording**. While recording you see the meeting name (click to rename), talk time per side, the latest transcript lines, a live waveform and a note field. A warning appears if your microphone is silent or no call audio plays on this Mac.
- **Right-click** the icon for Start, Pause, Resume, Stop, Meeting Library, Settings, updates and Quit. **⌃⌥⌘R** starts or stops recording from any app.
- **Stop** saves the audio, finishes the transcript and opens the meeting. A conversation map shows when each side spoke; click it or any timestamp to play both sides together, at up to 2×, with the current line highlighted. Lines are grouped into speaker turns, labeled by language in mixed-language meetings, and right-to-left languages align correctly. Click a line to play it, double-click to fix a typo. Unsure lines are underlined; right-click a line to transcribe it again as another language. Corrections offer to add new names to Names and terms.
- **Trim a meeting:** drag the orange handles on the conversation map, or right-click a line and choose Start Meeting Here or End Meeting Here. The cut part is left out of the transcript, playback, AI notes, export and copy. Nothing is deleted; Restore brings it back.
- **Trash a meeting:** swipe left on its library row to reveal the round Trash button, then click and confirm. The meeting and its audio move to the Finder Trash for recovery. Recording and processing meetings cannot be trashed.
- **Versus mode (experimental):** a meeting's **Versus** tab (EXP) compares speech models on that meeting. Choose downloaded models; each transcribes the meeting on this Mac, one after another, then the transcripts sit side by side, one row per stretch of speech, with the words only one model heard marked. Each model shows its lines, words, unsure and missed lines and how long it took. Show only the lines where they differ, click a line to hear it, copy the comparison, or use a model for new meetings. The meeting's own transcript never changes; recordings and transcriptions always go first.
- **Modes:** Settings → Mode switches between On this Mac and Superwhisper cloud. Superwhisper mode lists exactly what it uses: your license key, signature and request ID in the Keychain, the meeting audio after Stop, and the transcript text for notes. If Scribe can't transcribe a meeting, a downloaded local model can take over (Settings → Transcription).
- **People and voices:** Settings → People holds you (with the names colleagues call you) and the people you meet, with roles and nicknames. After every transcription the Mac audio is split into voices on this Mac and matched to people whose voice it knows; click a colleague's name in a transcript to say who it is, and their voice is learned. Before or during a recording, the panel's **With** row says who is on the call; with one colleague, every line is theirs.
- **Spelling:** Settings → Transcription → Always write fixes names in every transcript (Ashraf → Achraf), close misspellings of Names and terms are corrected, and correcting a word offers to remember it. AI notes point out misspelled names, with no extra request.
- **Calls:** Ultra Transcribe offers to record when Slack, Zoom, Teams, FaceTime or a browser call starts using the microphone, and stops a few seconds after the call ends (Settings → Recording). Settings → Integrations can read names from Slack huddles and the calendar.
- **Folders and export:** drag meetings onto folder pills in the library. Export as Markdown (also with Obsidian properties), Word or subtitles; Settings → Integrations can keep a Markdown copy of every meeting in a folder such as an Obsidian vault. Copying AI notes pastes with formatting in Notion, Docs and Notes.
- **Ask:** ⌘K in the library asks across all meetings, a folder or one meeting. Every claim links to the line it came from.
- **Command line:** Settings → Integrations installs `ultra`: `ultra list`, `ultra search pricing`, `ultra show latest`, `ultra start`, `ultra stop`.
- **AI notes → Analyze with AI** produces a summary, discussion, decisions, action items for you and for your colleagues, and open questions. The model also gets talk time per side, the languages heard, your typed notes and which lines were unclear. Automatically named meetings get a descriptive title.

| Shortcut | Action |
|---|---|
| ⌃⌥⌘R | Start or stop recording, from any app |
| ⌘N | Start recording |
| ⌘K | Ask your meetings |
| ⌘⇧P | Pause or resume |
| ⌘⇧S | Stop and transcribe |
| ⌘L | Meeting library |
| ⌘F | Search meetings |
| ↑ ↓ | Previous or next meeting in the library |
| ⌫ | Move the selected meeting to the Trash, after confirming |
| Space | Play or pause the open meeting's audio (never starts or stops a recording) |
| ⌘1, ⌘2, ⌘3, ⌘4 | Transcript, AI notes, My notes, Versus |
| ⌘⇧C | Copy the open tab |
| ⌘⇧E | Export as Markdown |
| ⌃⌘S | Toggle sidebar |
| ⌘, | Settings |

### macOS appearance

Native macOS materials and, on macOS 26 and later, Liquid Glass controls over a warm paper palette with an orange accent; Reduce Transparency, Increase Contrast and Reduce Motion are honored. Light, Dark or System is in Settings → General.

## Speech models

Download, switch and delete models in Settings → Transcription. Measured on Apple Silicon (24 GB) with the one-minute English, French and Arabic meeting from `scripts/eval`, model loading included. Error is the mean character error rate on its 13 lines.

| Model | Download | Peak memory | 1 min of audio | Error | Languages |
|---|---|---|---|---|---|
| Best · Qwen3-ASR 1.7B | 4.1 GB | 5.5 GB | 12 s | 0.047 | 30, several per meeting |
| Balanced · Qwen3-ASR 1.7B 8-bit | 2.3 GB | 3.9 GB | 9 s | 0.047 | 30, several per meeting |
| Fast · Qwen3-ASR 0.6B | 1 GB | 2.2 GB | 6 s | 0.115 | 30, several per meeting |
| Whisper Large v3 Turbo (OpenAI) | 1.6 GB | 2.9 GB | 24 s | 0.115 | 100, several per meeting |
| Cohere Transcribe Arabic | 2.4 GB | 3.1 GB | 8 s | 0.126 | Arabic and English, one at a time |
| Cohere Transcribe | 2.4 GB | 3.1 GB | 8 s | not measured | 14, one at a time |
| Parakeet TDT v3 (NVIDIA) | 2.5 GB | 4.3 GB | 6 s | 0.462 | 25 European, detected |
| Granite Speech 4.0 (IBM) | 2.9 GB | 5.7 GB | 9 s | 0.429 | 6, detected |
| Voxtral Mini Realtime (Mistral) | 3.2 GB | 7.0 GB | 39 s | 0.043 | 13, detected |

Qwen3-ASR and Whisper recognize each sentence as one of the languages you choose. Cohere transcribes the one language you choose and leaves other languages as they are. Parakeet, Granite and Voxtral detect the language themselves; Parakeet and Granite don't support Arabic, which is why their error is high on this test (English and French lines were exact). Memory is used only while a meeting is being transcribed.

## How transcription works

`Sources/Resources/worker.py` runs in a private Python runtime:

1. Each track is read as it is recorded, converted to mono 16 kHz and high-passed at 70 Hz.
2. Speech is found relative to each track's own noise floor, with no minimum loudness, so whispers and quiet microphones count. It is split at natural pauses, so each utterance is usually in one language. Quieter stretches become short clips of their own.
3. Each utterance is lightly denoised and normalized, which lifts quiet voices by up to 40 dB.
4. Qwen3-ASR detects the language of each utterance, limited to the languages you chose. When it is unsure whether quiet audio is speech, it tries again in the likeliest language and keeps a clear reading.
5. Both sides are transcribed in time order. Filler words, named sound events and microphone lines that repeat the call audio are removed, and every line keeps a confidence score.

On a 12-minute English and Saudi Arabic meeting, limiting detection to English and Arabic removed every misdetected language. `scripts/eval/eval.py` builds a mixed English, French and Arabic test meeting with known text; results are in [QA.md](QA.md).

## Privacy

- Audio and transcripts stay in `~/Library/Application Support/UltraTranscribe`. Transcribed meetings keep their audio as lossless FLAC, about 110 MB per hour for both tracks.
- Nothing is sent anywhere unless you click Analyze with AI, validate a key, open the model catalog, download a model or install an update. The daily update check only reads the public release list on GitHub, and can be turned off in Settings → Credits.
- Optional cloud models: if you choose ElevenLabs Scribe in Settings → Transcription, each meeting's audio is uploaded through your Superwhisper account after you stop. Choosing Superwhisper for AI notes sends the transcript text, as OpenRouter does. Neither is used unless you pick it.
- Your OpenRouter, OpenAI and Anthropic keys and Superwhisper credentials are stored in the macOS Keychain. Ask never uses your Superwhisper plan.
- Voiceprints are computed and kept on this Mac (`people.json` in the library) and never sent anywhere.
- The app's windows are hidden from screen sharing, recordings and screenshots by default (Settings → General).
- Audio of transcribed meetings is deleted after the retention period you choose; transcripts and notes are kept.

## Build from source

Building needs full Xcode (not only the Command Line Tools) and `uv` (`brew install uv`).

```sh
swift test
bash scripts/build.sh            # signed app in build/
bash scripts/icon/generate.sh    # app icon from Sources/Views/LogoGlyph.swift
bash scripts/cover/generate.sh   # docs/cover.png
```

Python checks: `basedpyright --project pyrightconfig.json` and `ruff check Sources/Resources/worker.py scripts/eval/eval.py`. Contributor guidance is in [AGENTS.md](AGENTS.md), design decisions in [DESIGN.md](DESIGN.md), and release notes in [CHANGELOG.md](CHANGELOG.md).
