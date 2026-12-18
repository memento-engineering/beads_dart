---
status: accepted
date: 2026-12-18
decision-makers:
  - "Nico Spencer"
consulted:
  - "Claude (governor)"
informed: []
register:
  spec: 1
  slug: "gc-client-reads-every-listed-bead-through-one-gc-bd-show"
  surfaces:
    - "packages/gc_client/lib/src/command.dart"
    - "packages/gc_client/lib/src/gc_client.dart"
    - "packages/gc_client/lib/src/subprocess_gc_client.dart"
  obsoletes: []
  updates:
    - "gc-client-lists-a-run-by-merging-its-dependents-and-gc-ready-on-every-city"
  obsoleted-by: null
  updated-by: []
  bead: "bdd-1ru"
  legacy-id: null
---

# gc_client reads every listed bead through one gc bd show, on every city

## Context and Problem Statement

beads_dart#gc-client-lists-a-run-by-merging-its-dependents-and-gc-ready-on-every-city lists a run
through five membership reads and lets a listed bead carry what its read printed. It scoped the
lost timestamps to a split city. That scope was too narrow (memento-engineering/beads_dart#29).

A bead of a loop's second or later iteration tracks its iteration's scope, not the root, so only
`gc ready` reaches it; that entry's own probe of houston's run `houston-3wlo1` found that whole
second iteration only through `gc ready`. `gc ready --json` prints no `started_at` and no
`closed_at` on any city. On a single-store gc 1.5.1 city, on a closed run whose spec and review
loops each reached a second iteration, `gc ready --status closed` printed 74 rows, none with
`closed_at`; the dependents read printed 52. So the 22 beads only `gc ready` reached were listed
undated, and a caller that dates steps from a listed bead, such as a usage receipt that attributes
model calls to each step's window, read a smaller number without failing.

bd 1.3.4 shows several ids in one `bd show` call and prints `started_at` and `closed_at` for each
(checked 2026-12-18).

## Considered Options

* (A) After the union, one `gc bd show` over the undated beads only.
* (B) One `gc bd show` over every listed bead, so each bead's fields come from one read whichever
  read reached it.
* (C) 0.5.0's `gc bd list` by root metadata as the dating read where it answers, which branches on
  what the city answers.

## Decision Outcome

**Each bead `listByRoot` lists is its row from one `gc bd show` over every bead the run holds.**
Ruled by Nico Spencer on 2026-12-18 (option B).

The five membership reads of
beads_dart#gc-client-lists-a-run-by-merging-its-dependents-and-gc-ready-on-every-city, and their
union by id without the root and never branching on the city's storage layout, decide which beads
a run holds and nothing else. A sixth read, one process naming every bead of that union, gives
each listed bead whole, whichever read reached it: its dates, labels, notes and dependency rows as
gc prints them. A run whose union is empty makes no sixth read.

The rule that No read may answer silently empty extends to the sixth read. It fails the call,
naming the beads at fault, when it exits non-zero, prints anything but an array of bead rows,
prints no row for a bead the union holds, or prints a closed bead without its closing time. A
bead gc cannot date is never listed undated.

This replaces two clauses of that entry: 'A listed bead carries what its read printed' and
'a bead both read is its dependents row'. Its cost of five gc processes becomes six gc processes.
The loss of timestamps it scoped to a split city happened on every city, not only a split city,
for a loop's second and later iterations, which only gc ready reaches and prints undated
everywhere. Its membership rules stand.

Whether gc bd show reads a bead from a split city's second store is not probed. There the list
either dates every bead or fails, naming the beads gc could not show.

It is falsified when a city's gc bd show prints a closed bead without its closing time, or when gc
gains a membership read that prints every bead's dates.

### Consequences

* Good, because a caller that dates steps reads every listed bead dated, on every city.
* Good, because listed beads carry the dependency rows
  beads_dart#gc-clients-bead-carries-the-dependency-rows-gc-bd-show-prints permits, and the
  labels and notes `showBead` gives.
* Bad, because a list costs six gc processes and its ids ride one command line, about 1.2 KB for
  a 75-bead run, far inside the bound
  beads_dart#gc-client-patches-a-bead-in-one-gc-bd-update-with-its-metadata-inline reasons from;
  its time is unmeasured.
* Bad, because a city where gc bd show cannot read a listed bead now fails a call that answered.

### Confirmation

`packages/gc_client/test/transport_test.dart` runs `listByRoot` through `test/fake-gc.sh` on the
captures in `packages/gc_client/test/fixtures/runs/` and the composed run `lp-0r1`, whose
`gc ready` rows print no dates, and pins six logged reads;
`packages/gc_client/test/subprocess_gc_client_test.dart` holds each failure of the sixth read.
