# Oratype for macOS

Oratype is a private work memory for Apple Silicon Macs, captured by voice.
Press a global hotkey, speak, and it transcribes locally with Whisper through
MLX before pasting into the app that had focus. Oratype Dashboard connects
those dictations with local work history, project context, delivery outcomes,
latency, and personal analysis.

This is a source-first project. It builds unsigned local `.app` bundles for
personal use; it is not notarized or distributed through the Mac App Store.

## Project page

See the [sanitized product preview](https://stefanomzingg-alt.github.io/local-whisper-dictation/).
It uses representative sample data only; it does not include a user's live
dictation history or activity records.

![Sanitized Oratype Dashboard demo](docs/assets/dictation-control-demo.png)

## What it does

- Local audio capture and MLX Whisper transcription using
  `mlx-community/whisper-large-v3-turbo`.
- Global `Fn` and Right Option hotkeys with hold-to-lock and tap-to-dictate
  modes.
- Automatic paste with a clipboard fallback when accessibility permission or
  focus is unavailable.
- An on-screen state indicator for listening, locked, transcribing, and errors.
- A local timeline that connects voice capture, dictated prompts, app activity,
  project context, delivery outcomes, and diagnostics.
- Oratype Dashboard with local history, latency, delivery outcomes, a
  microphone-to-Whisper test, and personal analysis.
- Optional local activity summaries using a separate MLX language model.

## Requirements

- Apple Silicon Mac running a current macOS version.
- Xcode Command Line Tools, including `swiftc`.
- Python 3.10 or later.
- 4 GB or more of free local disk space for model cache, temp files, and macOS.
  The app refuses to start recording below 512 MB free.

The first run downloads the Whisper model. Keep the active model cache on the
internal disk for reliable low-latency dictation.

## Install

```bash
git clone https://github.com/stefanomzingg-alt/local-whisper-dictation.git
cd local-whisper-dictation
./install.sh
```

The installer creates a local virtual environment, installs the dependencies,
builds both app bundles in `~/Applications`, and registers two per-user
launchd agents: the local Whisper service and the menu-bar application.

To install the optional local activity-analysis service as well:

```bash
INSTALL_ACTIVITY_ANALYSIS=1 ./install.sh
```

This optional service downloads a separate local language model on first use.
It is not required for dictation.

## Permissions

Open **System Settings → Privacy & Security** and allow the app permissions
that match the features you want:

- **Microphone:** required for all dictation.
- **Accessibility:** required to paste text into another app.
- **Input Monitoring:** required for the global `Fn` and Right Option hotkeys.

Without Accessibility, the transcript remains in the clipboard rather than
being pasted. The app does not need Speech Recognition permission because it
uses its own local Whisper service.

## Use

The default is hold-to-lock:

1. Hold `Fn` or Right Option and speak.
2. Release to transcribe, or keep holding for 1.5 seconds to lock listening.
3. When locked, tap the same key once to finish and paste.

Oratype Dashboard lets you switch to tap-to-dictate, where the first tap starts
and locks listening and the second tap sends it.

## Data and privacy

Everything is local. Read [PRIVACY.md](PRIVACY.md) before enabling detailed
activity tracking. The optional activity feature is off by default and records
metadata only after you opt in.

Local data lives in:

```text
~/Library/Application Support/WhisperDictation
```

Use Oratype Dashboard to reveal the folder or clear its local records. The
source repository deliberately excludes all local recordings, history, model
cache, API keys, and operational logs.

## Development

Build the app bundles without installing launch agents:

```bash
./build.sh
```

Set `APPLICATIONS_DIR` to choose an output folder:

```bash
APPLICATIONS_DIR="$HOME/Applications" ./build.sh
```

Run static checks before opening a pull request:

```bash
python3 -m py_compile whisper_dictation_server.py activity_analysis_server.py
swiftc -parse-as-library \
  -framework AppKit \
  -framework AVFoundation \
  -framework ApplicationServices \
  WhisperDictation.swift \
  -o /tmp/WhisperDictation-check
```

## Uninstall

```bash
./uninstall.sh
```

The uninstall script removes only the launch agents. It leaves app bundles and
local data in place so no speech history is removed implicitly.

## License

MIT. See [LICENSE](LICENSE).
