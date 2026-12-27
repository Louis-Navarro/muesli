# Muesli

An open-source, local-first meeting notebook for macOS. Record from the menu bar, take notes as you go, and turn a local transcript into a summary and action items. No meeting bot or Muesli account required.

## Installation

### Single-line install

There’s no packaged macOS release or one-line installer yet. For now, build Muesli from source.

### Build from source

You’ll need Xcode, Rust and Cargo, and either CMake or [`uv`](https://docs.astral.sh/uv/). If CMake isn’t installed, the build uses `uv` to install a copy under `target/`. The build targets macOS 13 or later and has been tested on Apple Silicon.

**In Xcode:** Clone the repository, open `Muesli.xcodeproj`, select **Muesli → My Mac**, and press **Run** (⌘R). Look for Muesli in the menu bar. Local development doesn’t need a paid Apple Developer membership. For a public release, select your Developer Program team under **Signing & Capabilities**, use **Product → Archive**, then choose **Distribute App** in Organizer for Developer ID distribution.

**In Terminal:** Copy this repository’s Git URL and substitute it for `REPOSITORY_URL` below, then build and launch Muesli:

```sh
git clone REPOSITORY_URL muesli
cd muesli
make run
```

Look for the Muesli icon in the menu bar. To build without launching it, use `make build`; the app bundle is written to `target/Muesli.app`.

## Usage

1. Open **Preferences → Models** and download a transcription model. Whisper Base is the default.
2. With everyone’s consent, choose **Start Recording** from the Muesli menu. Grant microphone and screen recording permissions when macOS prompts you. Muesli captures your microphone and system audio; it doesn’t save video.
3. Use **Open Sticky Note** to jot things down during the meeting. When you’re done, click **Stop** and let Muesli transcribe the recording in the background.
4. Open **Preferences → Meetings** to browse previous recordings, transcripts, handwritten notes and summaries. To make a summary, open **Summary → Generate Summary**, choose a provider and model, and review what will be sent before approving the request.

## Features

- **Sticky notes.** Keep a small Markdown editor above other windows during a meeting. Notes save automatically and stay editable afterward.
- **Echo cancellation.** After recording, Muesli uses the system audio track to reduce speaker echo picked up by the microphone. The original tracks are preserved.
- **Your choice of summary provider.** Bring an API key for OpenAI, Anthropic, Gemini, Grok (xAI) or OpenRouter, or connect a trusted local OpenAI-compatible server. Eligible users can also use their [ChatGPT plan](https://developers.openai.com/siwc/token-sharing-open-source) for summaries, subject to OpenAI’s preview limits.
- **Offline transcription.** Once you’ve downloaded a model, Muesli can transcribe meetings without an internet connection.
- **Three transcription models.** Choose from Whisper Base, Parakeet Ultra and Cohere Transcribe 2 Nano.

## Privacy and providers

Recording starts only when you choose **Start Recording**. Audio is transcribed on your Mac, and recordings, transcripts, notes and saved summaries stay in local storage. Muesli has no telemetry and doesn’t store your meetings on a server. Provider credentials are stored in macOS Keychain.

Generating a summary is optional. Before each request, Muesli shows the destination, the transcript and any handwritten notes you’ve chosen to include. It sends that text only when you approve; it never sends the recording. If you choose an external provider, its data handling and retention policies apply to what you send.

## Project status and future features

The MVP is ready to try from source: you can record a meeting, transcribe it offline, revisit it in the meeting library and optionally generate a summary. Live checks across audio devices, macOS permissions and provider accounts are still in progress.

Planned features include optional meeting detection that prompts you to record, individual speaker labels beyond **You** and **Others**, and Markdown export.

## Development and License

Muesli uses SwiftUI for the macOS interface and a portable Rust core connected through UniFFI. Local transcription runs through `transcribe.cpp` using model weights converted by [Handy Computer](https://huggingface.co/handy-computer). See the [third-party notices](apps/macos/Notices.txt) for model sources and licenses.

Run `make test` from the repository root to build the app and run the test suite. See [AGENTS.md](AGENTS.md) for development notes.

Muesli is licensed under the [Apache License 2.0](LICENSE).
