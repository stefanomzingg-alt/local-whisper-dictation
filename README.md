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

![Oratype Overview showing local speech, app, and delivery metrics](docs/assets/screens/tour/overview.png)

## What it does

- Local audio capture and MLX Whisper transcription using
  `mlx-community/whisper-large-v3-turbo`.
- Global `Fn` and Right Option hotkeys with tap-to-dictate as the recommended
  default, plus an optional hold-to-lock mode.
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

### Recommended default: tap-to-dictate

Tap-to-dictate is the default because it is the most predictable hands-free
workflow: one tap starts listening, the next tap finishes, transcribes, and
delivers the text.

1. Tap `Fn` or Right Option once to begin listening.
2. Speak naturally.
3. Tap the same key once more to finish and paste.

**Hold to lock** remains available in Oratype Dashboard for people who prefer
press-to-talk: release to send, or keep holding for 1.5 seconds to keep
listening hands-free. It is an alternative, not the recommended default.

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

## Application icons

Oratype includes a curated catalog of 52 common Mac developer, browser,
communication, research, and productivity applications. It covers Safari,
Chrome, Brave, Arc, Comet, ChatGPT, Claude, Gmail, Mail, Google Workspace web
apps, Xcode, VS Code, Cursor, JetBrains IDEs, terminals, Git clients, API
clients, database tools, Figma, and common work applications.

It does not download, bundle, or send third-party logo files. When rendering
an activity, the dashboard uses this order:

1. The observed macOS bundle identifier.
2. A matching installed app in `/Applications`, `/System/Applications`,
   `/System/Library/CoreServices`, or `~/Applications` (including locally
   installed Chrome and Brave web apps).
3. A small macOS symbol only when the application is not installed or cannot
   be identified.

To add a missing application, extend `ApplicationIconCatalog` in
`WhisperDictationDashboard.swift` with its display-name aliases, bundle ID,
and `.app` bundle name, then run `./build.sh`. A coding agent can do this from
the application name and a local bundle inspection; it should reuse the
user's installed icon rather than download or commit a brand asset.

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
