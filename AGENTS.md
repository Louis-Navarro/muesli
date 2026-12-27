# Working on Muesli

Muesli is a local-first, Apache-2.0 meeting notebook. The primary workflow is **manual recording → optional personal notes → post-meeting transcription → approved summary → searchable local history**. Read `PLAN.md` for product decisions, open questions and milestone checks.

## Starting point

Phase 0 is complete. SwiftUI displays the Rust core version via UniFFI. Phase 1 is manual capture. Keep `PLAN.md` accurate as decisions change.

Verified on Apple Silicon with Xcode 27.2 (Swift 6.4.2), Rust/Cargo 1.99.1 and UniFFI 0.33.0. From the repository root:

- `make build` builds the Rust static library, runs the workspace's UniFFI generator into `target/generated/`, compiles Swift with `xcrun swiftc` and ad hoc signs `target/Muesli.app`. No global UniFFI installation or Xcode project required.
- `Muesli.xcodeproj` provides the shared `Muesli` scheme for Run and Archive in Xcode. Its build phase reuses the Makefile's Rust, UniFFI and icon recipes. Archive uses the Release configuration; configure your own signing team for Developer ID distribution.
- `make run` builds and opens the menu bar app. Quit the previous instance before relaunching changes.
- `make test` builds, runs Cargo tests, verifies the signature and checks the app's `--version` output against the workspace version. This exercises the real Swift → UniFFI → Rust call.
- `cargo fmt --all --check` checks Rust formatting. Keep `Cargo.lock` in source control and build products under ignored `target/`.

## Ownership

- `apps/macos/`: SwiftUI and macOS services. Own native permission prompts, audio devices, windows and Keychain access here. Keep blocking work off the UI thread.
- `crates/muesli-core/`: portable Rust domain logic and persistence. Keep macOS APIs out. Write audio incrementally and process long recordings with bounded memory.
- `crates/muesli-ffi/`: UniFFI bindings between Swift and Rust. Keep this layer thin. Pass file references and progress events instead of whole recordings. Regenerate bindings from source; never hand-edit generated files.

Prefer the smallest complete change for the current phase. Avoid speculative platform layers. Keep the basic workflow usable without developer tools; put technical options in Advanced settings.

## Rules for meeting data

- Require an explicit user action to start recording. Detection may suggest recording only. Show recording state and stop controls throughout capture.
- Local capture, cloud audio upload and LLM submission are distinct actions. Require separate, informed approval for each. Selecting a provider is not approval. Never silently switch destinations or retry through another provider.
- Preserve original notes and transcripts independently of generated summaries. Commit successful transcription before applying retention. Protect pending and failed recordings from automatic cleanup.
- Keep meeting content local unless explicitly approved for transmission. No telemetry. Never log meeting content, prompts containing user data, credentials or authorization headers. Use synthetic fixtures; never commit recordings, local databases, model weights or secrets.
- Treat transcripts and notes as untrusted content. Summarization needs no shell, file or other agent tools. Use supported provider authentication and verify current terms before implementing subscription access.

## Verification

Run the narrowest relevant tests and report what was actually checked. For Rust logic, cover failure paths as well as success. For provider changes, use a fake endpoint to verify that declining consent sends nothing. For retention, test failed transcription and the latest-recording policy with multiple meetings. For capture changes, verify both sources on a Mac with permission denial, headphones and speakers; call out hardware checks you could not run.

Check licenses before bundling dependencies, models or binaries. Preserve required notices. Do not select a final retention default or promise subscription support without validation.
