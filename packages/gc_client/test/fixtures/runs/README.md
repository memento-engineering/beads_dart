# Captured runs

What gc 1.5.1 printed for the six reads `GcClient.listByRoot` makes, on four runs, and one run
composed beside them. The bash fake (`test/fake-gc.sh`) serves `deps-<root>.json` for
`gc bd dep list <root> --direction=up --json`, `ready-<root>-<status>.json` for
`gc ready --status <status> --include-ephemeral --metadata-field gc.root_bead_id=<root> --json`,
and `<id>.json` for `gc bd show`. Each `deps-` and `ready-` file is gc's stdout, kept byte for
byte except where noted.

`<id>.json` is `gc bd show <id> --json`'s answer for one id: a one-element JSON array, `[` alone
on its first line and `]` alone on its last. With one id the fake serves the file as is; with
several (`gc bd show <id>... --json`, the sixth read) it prints one array of the rows between
those two lines of each file it holds, in the order asked, and leaves out an id it holds no file
for.

Every `<id>.json` here is composed, not captured: no city was readable when the sixth read was
added. Each is the bead's first row in its capture (its dependents row, else its first `gc ready`
row) without `dependency_type`. Its `dependencies` are its `gc ready` row's when that prints
some, else one `tracks` row on the root (`issue_id` the bead, `depends_on_id` the root). Its
`started_at` and `closed_at` are the dependents row's when it prints them; else, for a closed
bead, `started_at` is its `created_at` and `closed_at` its `updated_at`, and for an in_progress
bead `started_at` is its `updated_at`, each exactly as the capture printed it. The `ci-740` and
`gcg-1025` show files assume `gc bd show` reads a bead from a split city's second store, which is
not probed.

| Root | Run | Captured |
| --- | --- | --- |
| `si-rvf` | A single-store city, the v2 formula `probe-graph` (A; B needs A; C needs B; D needs A; a finalize bead) cooked with `gc formula cook`, then A closed, B in_progress, D deferred and the finalize bead blocked. | 2026-12-08, a throwaway city, with these exact command lines. The bd owner's email and name in `deps-si-rvf.json` are `gc`. |
| `ci-740` | The same formula slung on a single-store city, its steps set as `si-rvf`'s, then moved into a second store by `gc storage migrate --from-work --fleet-stopped`. The migrated copies read D and the finalize bead as open. | 2026-12-07, after the migration. The `gc ready` reads ran without `--include-ephemeral`, which gc 1.5.1 accepts only for parity: every leg already spans the ephemeral tier. |
| `gcg-1025` | The same formula slung on that city after the migration, so minted in the second store; then A closed, B in_progress, D deferred and the finalize bead blocked. | As `ci-740`. |
| `houston-3wlo1` | A houston code run on a single-store city whose spec-check loop ran twice: the second iteration's beads track the iteration's scope bead, not the root. | 2026-12-07, read only. Trimmed to one bead both reads return and two that only `gc ready` returns, without description, assignee, owner or created_by, and with only the `gc.` metadata keys that name the run's shape. |
| `lp-0r1` | A loop that ran twice on a single-store city, in `houston-3wlo1`'s shape: `lp-1st`, the first iteration's step, tracks the root; `lp-2sc`, the second iteration's scope, and `lp-2st` and `lp-2wk`, which track it, come only from `gc ready`, whose rows print no `started_at` or `closed_at`, while `gc bd show` prints them (and `lp-2st`'s notes and label). Its open and blocked `gc ready` files are absent, so the fake answers `[]`. | Composed on 2026-12-18, every file. |
