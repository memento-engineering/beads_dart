---
status: accepted
date: 2027-01-02
decision-makers:
  - "Claude (builder seat)"
consulted: []
informed: []
register:
  spec: 1
  slug: "a-take-back-runs-only-within-the-wait-its-caller-allows"
  surfaces:
    - "packages/bdp/lib/src/authority/bd/**"
  obsoletes: []
  updates:
    - "the-bd-authority-renews-its-claim-and-takes-back-lapsed-claims-of-named-holders"
  obsoleted-by: null
  updated-by: []
  bead: "bdd-ern"
  legacy-id: null
---

# A take-back runs only within the wait its caller allows, and one that waited longer takes nothing back

Without this entry: A later change would give the wait a default, or run a take-back however long it waited, and live holders would lose their claims after an outage.

Drafted by the builder seat for bdd-ern; it is owed the owner's ratification.

## Context and Problem Statement

A take-back waits its turn behind every read and write asked for before it, and each of those may run for a minute and more before it is killed. Its caller works out beforehand that the named holders had their chance to renew, and that judgment ages while the call waits. When a store stops answering, a take-back can wait out the outage and run as the store comes back. Live holders could not renew meanwhile either, so bd finds their leases lapsed and takes their claims.

beads_dart#the-bd-authority-renews-its-claim-and-takes-back-lapsed-claims-of-named-holders says whose claims are taken back and that bd alone judges the lapse. It says nothing of how long a take-back may wait.

## Decision Outcome

**The bound.** The caller of a take-back says how long the call may wait for its turn, and no default stands in for it, since only the caller knows how long its judgment stays good.

**The refusal.** A take-back whose turn comes later than that takes nothing back: bd is not asked, the store is not read, and the caller is told that the call failed. The authority judges this when the turn comes, since nobody else knows when that is.

**The clock.** The wait is measured on the clock the authority is given, so the time a host slept counts.

**The wait alone.** The bound covers the wait and not the run. A call that starts in time is not cut short by it.

This adds to the take-back of the entry named above. Whose claims are taken back, and that bd alone judges the lapse, stand unchanged.

It is falsified when a take-back runs though it waited longer than its caller allowed, or when bd itself can refuse a take-back asked for too long ago.

### Consequences

* Good, because an outage that a take-back waits out does not cost live holders their claims.
* Good, because every caller has to say how long its judgment stays good.
* Bad, because a store that stays busy can keep refusing a take-back, and its caller must judge afresh and ask again.
* Bad, because a host clock set back while a take-back waits hides some of the wait.

### Confirmation

`packages/bdp/test/authority/bd_authority_test.dart` holds a take-back behind a write, over a bd that answers from memory, past its bound and exactly at it.
