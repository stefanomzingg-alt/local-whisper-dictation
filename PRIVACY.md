# Privacy

## Local by default

Dictation audio is recorded on the Mac, sent only to the local Whisper service
at `127.0.0.1`, and transcribed with MLX. The application stores its history,
settings, diagnostics, and analytics under
`~/Library/Application Support/WhisperDictation`.

Transcript history contains the dictated text so it can be reviewed in the
dashboard. Delete the local support folder to remove it.

## Optional activity tracking

Detailed activity tracking is off by default. When enabled by the user, the
app stores active app names, bundle IDs, window titles, and coarse interaction
roles locally. It never collects clipboard contents, keystrokes, screenshots,
page contents, passwords, or URLs with query strings.

## Optional cloud analysis

The NVIDIA analysis option is separate from transcription. If configured, it
sends a capped and redacted activity summary to NVIDIA's API. It does not send
audio. Keep it disabled when all metadata must remain local.

## Permissions

Microphone permission is required to record. Accessibility and Input Monitoring
are required only for the global hotkey and automatic paste behavior. macOS
shows and manages these permissions in System Settings.
