# Security policy

## Reporting a problem

Use GitHub's private vulnerability reporting option if enabled. Otherwise ask a maintainer for a private contact channel without posting technical details publicly. Include the revision, OS, preconditions, impact and a minimal reproduction with synthetic data. Remove usernames, Steam account IDs, profile paths and session values. Do not attach game files or full logs.

## Diagnostics and update checks

Diagnostic reports stay on your computer. They omit raw logs, paths, player data and settings. Review mod IDs before sharing a report because IDs can come from local file or folder names.

GitHub release checks are off by default. When enabled, Relay requests public release metadata from `api.github.com`. GitHub receives your IP address and standard request headers. Relay sends no diagnostic report or mod list.

## Local trust boundaries

- Mod scripts run in the game process with your account's permissions. Review user mods and existing local mod folders before launching.
- Use GDRE from a trusted source. Keep the original PCK, backup and hash record private. The record detects unexpected changes and requires a trusted local directory.
- Close the game before installation or restoration. If a hash check fails, preserve the files and verify your installation in Steam.
