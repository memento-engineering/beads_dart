---
status: accepted
date: 2026-12-31
decision-makers:
  - "Nico Spencer"
consulted:
  - "Claude (builder seat)"
informed: []
register:
  spec: 1
  slug: "the-bd-authority-reads-a-written-bead-alone-under-its-last-whole-reads-evidence"
  surfaces:
    - "packages/bdp/lib/src/authority/bd/**"
  obsoletes: []
  updates:
    - "the-bd-authority-reads-the-store-whole-when-bds-events-journal-signals-a-change"
    - "the-bd-authority-claims-and-releases-a-bead-for-its-own-actor-as-one-atomic-call"
    - "the-bd-authority-reads-labels-bd-omits-as-empty-when-its-read-carries-a-label"
    - "the-bd-authority-reads-a-text-field-bd-omits-as-empty-when-its-read-carries-text"
    - "grid#the-work-scope-authority-projects-bd-until-bd-speaks-bdp"
  obsoleted-by: null
  updated-by: []
  bead: "bdd-4ax"
  legacy-id: null
---

# The bd authority reads a written bead alone, under its last whole read's evidence

Without this entry: A later change would confirm a write by a whole read again, or take a read of named beads as showing what bd carries.

Drafted by the builder seat for bdd-4ax. The owner decided on 2026-12-31 that a new read of just the written bead confirms a write.

## Context and Problem Statement

The bd authority read its store whole before every write of a bead and again, until the write showed, after it. Each of those reads decodes, projects and compares every bead, so the cost of one write grew with every bead the store gained. Over a store of 849 beads, a host writing one bead after another waited 10 to 14 seconds for each.

bd answers the rows of named beads alone, in the shape of its whole list. Such a read cannot say by itself whether bd carries a field that a row leaves out, and it cannot show what changed on any bead it did not name.

## Decision Outcome

**Confirmation.** A write is confirmed by a new read of the beads it wrote.

**Before a write.** An update is preceded by a new read of its bead, against which an expected revision is checked. A create, and an update that ships a capability, are preceded by a whole read, because each looks for another bead.

**Evidence.** A read of named beads is projected under the evidence of the last whole read. Every whole read still takes its own evidence afresh.

**Fallback.** Whatever such a read cannot show is read whole in its place. So a field bd omits is empty only when a whole read showed that bd carries it, and no link lags behind a bead that has appeared.

**Never a whole read.** Such a read never counts as a whole one: a poll that sees a change, and the safety interval, still bring a whole read.

The following sentences are amended, each for reads of named beads only, and the rest of each entry stands:

* From beads_dart#the-bd-authority-reads-the-store-whole-when-bds-events-journal-signals-a-change: "Every projection still comes from a whole read, and a write is still confirmed by its own whole reads."
* From beads_dart#the-bd-authority-claims-and-releases-a-bead-for-its-own-actor-as-one-atomic-call: "The store is read whole right before each write". Before an update the written bead is read, which is as fresh, and the release stays guarded by the authority's own actor and never by the assignee served.
* From beads_dart#the-bd-authority-reads-labels-bd-omits-as-empty-when-its-read-carries-a-label: "The evidence is taken on each read by itself, never carried over from an earlier one."
* From beads_dart#the-bd-authority-reads-a-text-field-bd-omits-as-empty-when-its-read-carries-text: its rule that the text fields' evidence comes from the same read, "When any row of a read holds a value for any of title, description, design, acceptance_criteria or notes, every one of those fields is carried on every bead of that read", and its sentence "The other fields bd omits when empty keep the rule that some row of the same read must hold a value: external_ref, await_id, close_reason and metadata."

The same narrowing reaches D2 of grid#the-work-scope-authority-projects-bd-until-bd-speaks-bdp, which carries a field bd omits when empty only when some row of the same read holds a value for it. That entry stands in another register, which this change does not mark.

It is falsified when bd's list of named beads answers a row that differs from the whole list's row of the same bead, or leaves out a named bead that bd holds.

### Consequences

* Good, because the cost of a write no longer grows with the store.
* Good, because whatever a read of named beads cannot show is still served as a whole read would serve it.
* Bad, because a change to another bead made just before a write is served only from the next whole read.
* Bad, because a bead with a dependency the authority does not serve is still read whole around each of its writes.
