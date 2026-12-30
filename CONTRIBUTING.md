# Contributing to SP-ModLoader

Start with [the setup guide](README.md). Keep changes focused and explain the user-visible behavior and how you tested it. Update both README languages when the workflow changes.

## Before opening a pull request

1. Use Godot 4.8 stable and set `GODOT` to the console executable. Preserve API 8 signatures, Godot callbacks and compatibility with user mods.
2. Run `.\scripts\test.ps1` in PowerShell. Add a regression test for the behavior you changed. Keep tests that require extra mods in temporary fixtures. Only Local Freedom belongs in the bundled inventory.
3. For installer changes, run `.\scripts\build.ps1` and then `powershell.exe -NoProfile -STA -File .\tests\setup.ps1`. Use `.\tests\installer.ps1 -GameDir $game` with GDRE configured to verify installation and restore on a temporary game copy.
4. Review `git status` and `git diff --cached`. Leave out game data, private paths, account identifiers, session files, logs, binaries and third-party packs. Include only material you have permission to contribute under the [MIT license](LICENSE).

Use the issue forms for reproducible bugs or feature requests. Follow [SECURITY.md](SECURITY.md) for sensitive reports.
