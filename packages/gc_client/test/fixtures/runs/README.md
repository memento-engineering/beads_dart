# Captured runs

What gc 1.5.1 printed for the five reads `GcClient.listByRoot` makes, on four runs. The bash
fake (`test/fake-gc.sh`) serves `deps-<root>.json` for
`gc bd dep list <root> --direction=up --json` and `ready-<root>-<status>.json` for
`gc ready --status <status> --include-ephemeral --metadata-field gc.root_bead_id=<root> --json`.
Each file is gc's stdout, kept byte for byte except where noted.

| Root | Run | Captured |
| --- | --- | --- |
| `si-rvf` | A single-store city, the v2 formula `probe-graph` (A; B needs A; C needs B; D needs A; a finalize bead) cooked with `gc formula cook`, then A closed, B in_progress, D deferred and the finalize bead blocked. | 2026-12-08, a throwaway city, with these exact command lines. The bd owner's email and name in `deps-si-rvf.json` are `gc`. |
| `ci-740` | The same formula slung on a single-store city, its steps set as `si-rvf`'s, then moved into a second store by `gc storage migrate --from-work --fleet-stopped`. The migrated copies read D and the finalize bead as open. | 2026-12-07, after the migration. The `gc ready` reads ran without `--include-ephemeral`, which gc 1.5.1 accepts only for parity: every leg already spans the ephemeral tier. |
| `gcg-1025` | The same formula slung on that city after the migration, so minted in the second store; then A closed, B in_progress, D deferred and the finalize bead blocked. | As `ci-740`. |
| `houston-3wlo1` | A houston code run on a single-store city whose spec-check loop ran twice: the second iteration's beads track the iteration's scope bead, not the root. | 2026-12-07, read only. Trimmed to one bead both reads return and two that only `gc ready` returns, without description, assignee, owner or created_by, and with only the `gc.` metadata keys that name the run's shape. |
