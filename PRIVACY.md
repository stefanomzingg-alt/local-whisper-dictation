# Privacy

## Local by default

Oratype records dictation audio on the Mac, sends it only to the local Whisper
service at `127.0.0.1`, and transcribes it with MLX. The application stores its history,
settings, diagnostics, and analytics under
`~/Library/Application Support/WhisperDictation`.

Transcript history contains the dictated text so it can be reviewed in the
dashboard. Delete the local support folder to remove it.

## Optional activity tracking

Detailed activity tracking is off by default. When enabled by the user, the
app stores active app names, bundle IDs, window titles, and coarse interaction
roles locally. It never collects clipboard contents, keystrokes, screenshots,
page contents, passwords, or URLs with query strings.

## Permissions

Microphone permission is required to record. Accessibility and Input Monitoring
are required only for the global hotkey and automatic paste behavior. macOS
shows and manages these permissions in System Settings.
