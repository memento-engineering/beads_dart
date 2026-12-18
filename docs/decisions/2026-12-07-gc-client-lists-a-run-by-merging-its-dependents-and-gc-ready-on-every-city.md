---
status: accepted
date: 2026-12-07
decision-makers:
  - "Nico Spencer"
consulted:
  - "Claude (governor)"
informed: []
register:
  spec: 1
  slug: "gc-client-lists-a-run-by-merging-its-dependents-and-gc-ready-on-every-city"
  surfaces:
    - "packages/gc_client/lib/src/command.dart"
    - "packages/gc_client/lib/src/gc_client.dart"
    - "packages/gc_client/lib/src/subprocess_gc_client.dart"
  obsoletes: []
  updates: []
  obsoleted-by: null
  updated-by:
    - gc-client-reads-every-listed-bead-through-one-gc-bd-show
  bead: "bdd-wba"
  legacy-id: null
---

# gc_client lists a run by merging its dependents with gc ready, in one path for every city

## Context and Problem Statement

`GcClient.listByRoot` answered with every bead whose `gc.root_bead_id` is a run's root from one
read, `gc bd list --all --metadata-field gc.root_bead_id=<root> --limit 0 --brief --skip-labels
--flat --json`. A Gas City city whose `[storage]` section serves the graph class from a second
store keeps a run's beads there, and `gc bd list` reads the work store only. A caller cannot tell
the empty list that follows from a run with no beads; houston's fence read it as "no step failed"
(memento-engineering/beads_dart#24). gc 1.5.1 cities are single-store unless `gc storage migrate`
splits them; gascity's unreleased main splits every new city.

gc_client reads beads through the gc CLI, not BDP, on the transitional path
beads_dart#gc-client-lives-in-beads-dart-and-beads-go-through-bdp leaves it until houston reads
beads through BDP. This entry keeps `listByRoot` on that path.

Three probes with gc 1.5.1 and one read-only check of houston's city, 2026-12-07 and 2026-12-08,
each on the v2 formula `probe-graph` (A; B needs A; C needs B; D needs A; a finalize bead) unless
named otherwise:

* A city split by `gc storage migrate`. On a run migrated into the second store, the old read
  exited 0 and printed no beads. On a run minted after the split it exited 1: bd refuses to read
  a relocated class, says "There is no federated equivalent of `bd list --all` yet", and with
  `GC_BD_ALLOW_RELOCATED_CLASS_READ=1` exits 0 with `{"issues":[]}`. `gc ready --status <s>
  --metadata-field gc.root_bead_id=<root> --json` listed the run's beads from the second store,
  closed beads included. `--status deferred` is refused ("unknown --status"), so a deferred step
  was in no answer.
* A second city, runs slung before and after `gc storage migrate --from-work --fleet-stopped`.
  `gc bd dep list <root> --direction=up --json` listed all five steps of every run, each row with
  `dependency_type` `tracks`, the deferred step included, from both stores. `gc ready` per status
  listed every step but the deferred one. Migrated copies read a deferred and a blocked step as
  open. No row of either read on the split city carries dependency rows, labels, notes,
  `started_at` or `closed_at`; timestamps print both in UTC with `Z` and at a local offset with
  fractional seconds.
* A single-store city (the fixture run `si-rvf`). The dependents read listed all five steps; the
  old read listed the same five. `gc ready` per status listed the closed, in_progress and open
  steps, and `--status blocked` listed nothing though the finalize bead's status was blocked.
* houston's own single-store city, run `houston-3wlo1`, read only. The dependents read held 49
  rows, all `tracks`; `gc ready` held 62. The 13 only `gc ready` returned are the second iteration
  of the spec-check loop: its scope bead hangs off the loop bead by a `blocks` edge and its steps
  track that scope, not the root, yet carry `gc.root_bead_id=houston-3wlo1`. The same shape shows
  on houston's runs houston-4395, -jk13, -5ooq8 and -yjao.

## Considered Options

* `gc ready` per status alone: it reads by metadata across every store and reaches a loop's later
  iterations, but cannot select a deferred bead, and on the single-store probe left out a blocked
  one.
* The dependents read alone: it reaches every status across every store, but misses a loop's
  second and later iterations, whose steps track their scope.
* Branching on the city's storage layout, keeping `gc bd list` on a single-store city.

## Decision Outcome

**`listByRoot` merges two federated reads, in one path for every city.** Ruled by Nico Spencer on
2026-12-07: it never branches on the city's storage layout.

It runs five reads, one after another: `gc bd dep list <root> --direction=up --json`, keeping the
rows whose `dependency_type` is `tracks` and whose `gc.root_bead_id` is the root (a convoy that
holds the root tracks it too, and is no step), then `gc ready --status <s> --include-ephemeral
--metadata-field gc.root_bead_id=<root> --json` for open, in_progress, blocked and closed. The
result is their union by id, with the root left out; a bead both read is its dependents row.
`gc bd list` is no longer run.

A bead inside a loop's second or later iteration tracks its iteration's scope, so only `gc ready`
reaches it, and the list can miss it three ways: a deferred one always, since `gc ready` cannot
select deferred; a blocked one on a city that keeps run beads in one store, where gc 1.5.1's
`gc ready --status blocked` listed nothing on the single-store probe; and one that moves back
between two of the reads, as a release to open or a reopen does, since each read is its own
moment. A bead that tracks the root is in the dependents read whatever its status.

No read may answer silently empty. Each must exit 0 and print JSON null, an array, or an object
whose `issues` is an array; anything else, empty output and text that is not JSON included,
throws, as a refusal and a non-zero exit do. The text is decoded as JSON directly, never through
the reader that takes text that is not JSON for null.

A listed bead carries what its read printed, timestamps as gc printed them. On a split city that
is no dependency rows, labels, notes, `started_at` or `closed_at`; on any city, a bead the
dependents read returned carries no dependency rows. So listed beads no longer carry the
dependency rows beads_dart#gc-clients-bead-carries-the-dependency-rows-gc-bd-show-prints let
`gc bd list` give them; `showBead` still does. `FakeGcClient.listByRoot` keeps its in-memory
contract.

### Consequences

* Good, because a run on a split city lists its beads, and a read gc could not answer fails the
  call instead of listing an empty run.
* Good, because one path serves every city, so a city split later needs no change in a caller.
* Bad, because a bead in a loop's second or later iteration is not listed when it is deferred,
  when it is blocked on a city that keeps run beads in one store, or when it moves back between
  two reads.
* Bad, because one list costs five gc processes where it cost one.
* Bad, because a listed bead lost `started_at`, `closed_at` and its dependency rows on a split
  city, where gc no longer prints them on these reads.

### Confirmation

`packages/gc_client/test/transport_test.dart` runs `listByRoot` through `test/fake-gc.sh` on the
captures in `packages/gc_client/test/fixtures/runs/` (a single-store run, a migrated run, a run
minted after the split and houston's second-iteration run) and pins the five logged reads;
`packages/gc_client/test/subprocess_gc_client_test.dart` holds the union and each read failing in
turn. It is falsified when gc gains a federated read that returns a run's whole membership, every
status included, in one call.
