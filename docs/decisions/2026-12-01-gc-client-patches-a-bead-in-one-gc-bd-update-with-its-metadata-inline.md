---
status: accepted
date: 2026-12-01
decision-makers:
  - "coder"
consulted: []
informed: []
register:
  spec: 1
  slug: "gc-client-patches-a-bead-in-one-gc-bd-update-with-its-metadata-inline"
  surfaces:
    - "packages/gc_client/lib/src/command.dart"
    - "packages/gc_client/lib/src/gc_client.dart"
    - "packages/gc_client/lib/src/model.dart"
  obsoletes: []
  updates: []
  obsoleted-by: null
  updated-by: []
  bead: null
  legacy-id: null
---

# gc_client patches a bead in one gc bd update, its metadata inline because gc refuses bd's file form

## Context and Problem Statement

houston keeps a findings ledger on its work bead, in the shape grid_foundation 0.1.0-dev.3
defines: a JSON object of up to 512 KiB under one metadata key, beside the labels
`findings:open` and `findings:waiting` that index it. The ledger and its labels must land in one
write. houston reaches its stores only through `gc bd`, behind gc_client's `GcClient`, whose one
metadata write, `updateMetadata`, sets text values with `--set-metadata` and touches no label.

beads_dart#the-bd-authority-writes-a-patch-as-one-bd-update-through-bds-metadata-file rules that
bdp's bd authority writes one patch as one bd update, its metadata through bd's file form
(`--metadata @file`). That authority runs `bd` itself over one store. gc_client runs `gc bd`, and
gc 1.5.1 refuses the file form: `gc bd: refusing --metadata "@…": @file input cannot be validated
before write`. Probed on 2026-12-01 through `gc bd` on a city store, the same JSON passed inline
as `--metadata '<json>'` merged one top-level key at a time, kept the keys it did not name, held
an object as an object, and added and removed labels in the same call; inline values of 520 KiB
and 900 KiB were stored whole.

## Decision Outcome

gc_client gains one write, `GcClient.patchBead(id, metadata:, addLabels:, removeLabels:)`: one
`gc bd update <id>` carrying the metadata as one inline JSON object after `--metadata`, then one
`--add-label` and one `--remove-label` per label. Its metadata rides as an argument, never as a
file, because `gc bd` refuses the file form; this is the one place gc_client's write differs from
the bd authority's. A value may be any JSON value but null, which bd would keep as a key. A label
holding a comma, a double quote or a line break is refused, because gc reads a label flag as a
comma-separated list. The metadata's JSON text is capped at `patchMetadataLimit` (768 KiB), well
inside the system's argument bound (`ARG_MAX`, 1 MiB on macOS with the environment) and above the
ledger's 512 KiB ceiling. Every refusal is an `ArgumentError` raised before gc runs.

`Bead` also carries `labels` as `gc bd show --json` prints them, so a caller can confirm a patch
by reading the bead back. Both are carried transitionally, like the dependency rows
(beads_dart#gc-clients-bead-carries-the-dependency-rows-gc-bd-show-prints), until houston reads
and writes beads through BDP (beads_dart#gc-client-lives-in-beads-dart-and-beads-go-through-bdp).

### Consequences

* Good, because houston writes its findings ledger and its labels in one `gc bd` call, as the
  shared ledger requires, without leaving the store routing `gc bd` gives it.
* Good, because a patch gc would misread fails in the caller before anything is written.
* Bad, because a patch's size is bounded by the command line, not by bd: metadata over 768 KiB as
  JSON cannot be written through gc_client, where the bd authority has no such bound.
* Bad, because adding a member to `GcClient` breaks every class that implements it outside this
  repository until it adds the member.

### Confirmation

`packages/gc_client/test/subprocess_gc_client_test.dart` holds the command line, every refusal
before any run, a nested null passed through and a metadata text at its limit;
`packages/gc_client/test/transport_test.dart` holds the logged line through the bash fake, and
`packages/gc_client/test/fake_gc_client_test.dart` the recorded `BeadPatched` and the labels a
bead carries. It is falsified when `gc bd update` accepts `--metadata @file`, since the argument
bound then has no reason to stand.
