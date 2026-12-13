---
status: accepted
date: 2026-12-13
decision-makers:
  - "Nico Spencer"
consulted:
  - "Claude (builder seat)"
informed: []
register:
  spec: 1
  slug: "the-bd-authority-writes-a-creates-blockers-through-bd-create-deps"
  surfaces:
    - "packages/bdp/lib/src/authority/bd/**"
  obsoletes: []
  updates: []
  obsoleted-by: null
  updated-by: []
  bead: "bdd-ch0"
  legacy-id: null
---

# The bd authority writes a create's blockers as bd create --deps in the one create

The owner ruled this on 2026-12-03, on grid-oclr.3's F2, as bdd-ch0 records; the builder seat wrote it down for bdd-ch0.

## Context and Problem Statement

The grid's findings route files one follow-up bead for each minor finding still open at a cycle, blocked by the work bead. The bd authority could not make that bead: a create carried no dependency, and only a gate's create wrote one. So the grid's bd writer refused every create with a blocker, and on a bd store no minor finding was filed at a cycle. The owner ruled on 2026-12-03 that grid-oclr.3 lands holding such a finding for a person, that bdp gets the write, and that a grid bead, grid-qlnf, adopts it.

bd 1.3.4 does the write in one process: `bd create --deps=blocked-by:<id>,...` makes the new bead depend on each id with type `blocks`, and refuses the whole create, leaving no bead, when a target does not exist.

## Decision Outcome

A create may carry `blocked_by`, the bd ids of the beads it is blocked by: a list of non-empty texts, none holding a comma, which bd's `--deps` splits on, and none named twice. No read serves it, as no read serves a gate's `blocks`. Its ids ride the one `bd create` as `--deps=blocked-by:<id>,...`, and no second bd process writes them. A create with no blockers, or an empty list of them, is the call it was before.

The create keeps the revision check, idempotency and read-back of every other create. A blocker the whole read before the write does not serve is refused as `validation-failed` before bd runs, which a client reads as `refused`. A blocker gone between that read and the call is bd's own refusal, `rejected` in bd's words, and bd leaves no bead. The create is confirmed only once the bead lists a dependency of type `blocks` on each blocker. A retry finds the bead by its external ref and makes no second one. A bead found that way but missing a dependency fails `unconfirmed` and is never given the dependency by a later call.

A gate's create still carries exactly its own four properties, so `blocked_by` on a gate's create is refused. The entry is falsified when bd's create stops writing `--deps` in the same transaction as the bead, or stops refusing a target it does not hold.

### Consequences

* Good, because a follow-up bead and the dependency that holds it are one bd process, so no reader sees the bead unblocked.
* Good, because a create without blockers runs exactly the call it ran before.
* Bad, because a blocker must be a bead of the same store the read serves; a blocker in another store is refused.
* Bad, because a bead made under the same external ref without the dependency is never repaired by the create; it fails `unconfirmed` for a person to see.

### Confirmation

The 'the bd authority writes' group of `packages/bdp/test/authority/bd_authority_test.dart` holds the one create with its `--deps` and no other write, the retry, a create with no blockers, the refusal of an unserved blocker and of each malformed `blocked_by`, bd's own refusal and an unconfirmed dependency. The real-bd tests of `packages/bdp/test/authority/bd_writes_test.dart` hold a create blocked by a human's bead, shown by `bd show` as depending on it with type `blocks`, and an unserved blocker that leaves no bead, against a stamped bd 1.3.4 with the store's events journal off and on.
