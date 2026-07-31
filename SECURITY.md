# Security Policy

## Reporting a vulnerability

Please do not open a public issue for a security vulnerability. Use GitHub's
private security advisory flow for this repository and include a minimal
reproduction, affected macOS version, and whether the issue affects local
audio, stored history, or local activity analysis.

## Scope

The project is designed for a single macOS user. It binds local services to
`127.0.0.1`, stores user data under `~/Library/Application Support/WhisperDictation`,
and does not require a cloud API key.
