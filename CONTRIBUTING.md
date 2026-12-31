# Contributing to SP-Relay

Start with [the setup guide](README.md). Keep changes focused and explain the user-visible behavior and how you tested it. Update both README languages when the workflow changes.

## Before opening a pull request

1. Use Godot 4.8 stable and set `GODOT` to the console executable. Preserve API 8 signatures, Godot callbacks and compatibility with user mods.
2. Run `.\scripts\test.ps1` in PowerShell. Add a regression test for the behavior you changed. Keep tests that require extra mods in temporary fixtures. Only Local Freedom belongs in the bundled inventory.
3. Run `.\scripts\test.ps1 -Package` to build and smoke-test the installer. For gameplay or installer changes, start Steam and add `-GameDir $game -Gdre $gdre` to check a temporary game copy. Keep test scripts and fixtures under `tests/`.
4. Review `git status` and `git diff --cached`. Leave out game data, private paths, account identifiers, session files, logs, binaries and third-party packs. Include only material you have permission to contribute under the [MIT license](LICENSE).

Use the issue forms for reproducible bugs or feature requests. Follow [SECURITY.md](SECURITY.md) for sensitive reports.

## Loader benchmarks

Start Steam and use the same clean game folder, GDRE and Godot 4.8 executables as the gameplay suite. To save the raw samples in an ignored directory, run

```powershell
$output = .\scripts\test.ps1 -GameDir $game -Gdre $gdre -Benchmark
$output | Where-Object { $_ -notlike 'BENCHMARK_JSON *' }
New-Item -ItemType Directory -Force -Path .local | Out-Null
($output -match '^BENCHMARK_JSON ') -replace '^BENCHMARK_JSON ', '' | Set-Content .local/benchmark.json -Encoding utf8
```

The runner starts three fresh headless processes per mod count. Each uses an empty profile with Local Freedom and 0, 10, 50 or 100 synthetic user mods. Every probe implements both tick callbacks and increments a counter. A missing mod or incorrect callback count fails the run.

- **Ready** measures the loader's synchronous `_ready()` in milliseconds, including discovery, setup and enabling. Process launch, fixture generation and deferred gameplay work are excluded.
- **Static delta** measures the change in Godot's static memory usage across the same call, in KiB. Process and GPU memory are outside its scope.
- **Idle and physics** measure microseconds per dispatch of the whole mod list. Each process warms up once, then takes the median of nine batches of 1,000 calls for each tick type. The table reports the median of the three processes for each metric.

Compare each row against the zero-user-mod baseline on the same machine and power plan. Keep the raw samples to check run-to-run variation. These measurements exclude rendering and network activity and cannot predict in-game FPS.
