---
status: accepted
date: 2026-12-23
decision-makers:
  - "Claude (builder seat)"
consulted: []
informed: []
register:
  spec: 1
  slug: "the-bd-authority-renews-its-claim-and-takes-back-lapsed-claims-of-named-holders"
  surfaces:
    - "packages/bdp/lib/src/authority/bd/**"
  obsoletes: []
  updates:
    - "the-bd-authority-claims-and-releases-a-bead-for-its-own-actor-as-one-atomic-call"
    - "grid#the-work-scope-writes-through-the-bd-authoritys-mutations-and-its-one-text-write-is-checked-at-the-observed-revision"
  obsoleted-by: null
  updated-by:
    - a-take-back-runs-only-within-the-wait-its-caller-allows
  bead: "bdd-gno"
  legacy-id: null
---

# The bd authority renews its own actor's claim, and takes back the lapsed claims of the holders its caller names

Drafted by the builder seat for bdd-gno; it is owed the owner's ratification.

## Context and Problem Statement

A claim in bd carries a lease, and its holder must move the lease forward before it lapses. The grid's station must renew the claims it holds, and take back the claims of a station that died. Every bd call of its writer is this authority's, and the authority could do neither.

BDP has no word for a lease: it describes beads, their properties and the links between them.

## Decision Outcome

**Verbs beside the protocol.** The bd authority carries verbs of bd's that BDP does not, as methods of its own for a host in the same process. They are no operation of the protocol, and no other authority has to answer them. A lease is no property of a bead: it is the store's own bookkeeping and no read serves it, so a patch could neither name it nor be confirmed.

**What each writes.** A renewal writes no bead. A take-back changes a bead's status and its assignee, which reads serve, through bd's one call and outside the Scope's mutations. It is no patch, because only bd can judge the lapse in the same step that gives the claim back, and a patch made from an earlier read could clear a claim renewed since. What it changed is served only from a whole read taken after it.

**The renewal.** It is made for the authority's own actor and for nobody else. When bd refuses it, one whole read of the store says whether the claim is gone, and bd's words do not, since they differ between its versions. A store that cannot be read does not show that a claim is lost, so such a renewal is failed and not lost.

**The take-back.** The caller names the holders whose lapsed claims are taken back, and how long past its lapse a lease must be. A call that names nobody, or a name bd would read as another or as several, is refused before bd runs, since bd could then take back claims nobody named. bd's guard on a lease another replica granted is never lifted. What bd took back is told to the caller even when the store cannot be read after it, since the claims are gone whatever the read did.

This amends two sentences, both for the take-back only.

The first is 'An authority gives back only its own actor's claim.' of beads_dart#the-bd-authority-claims-and-releases-a-bead-for-its-own-actor-as-one-atomic-call. The take-back gives back claims of the actors the caller names. The owner's ruling asks for it, in grid#a-station-claims-a-bead-in-its-stores-one-live-database-before-it-builds-it D5: a claim whose holder is gone is taken back through bd once its lease has lapsed by a further lease's length. It is safe because bd itself takes back only a claim whose lease has lapsed by the grace, and only of a named holder, in its own call. The sentence guards against a late release that clears a later holder's live claim, and a live claim is never taken back here. The release patch stays guarded by the authority's own actor, and the rest of that entry stands.

The second is in D1 of grid#the-work-scope-writes-through-the-bd-authoritys-mutations-and-its-one-text-write-is-checked-at-the-observed-revision: 'The station's writer writes the Work Scope only through the Scope's mutations.' The take-back is the one write of the station's that is no mutation of the Scope. The same D5 requires it, since it has a claim whose holder is gone taken back through bd. The renewal needs no exception, because it writes nothing in the Work Scope. Every bd call stays the authority's, every other write stays a mutation, and the rest of that entry stands.

It is falsified when bd takes back a claim whose lease has not lapsed by the grace or whose holder was not named, when a renewal changes something a read serves, or when BDP gains a lease of its own.

### Consequences

* Good, because a dead station's claims come back without a person.
* Good, because a live claim of anybody is never taken.
* Bad, because a host over HTTP cannot renew.
* Bad, because a take-back leaves no receipt, and a failed one leaves the caller not knowing what bd did until the next whole read.
* Bad, because the narrowed grid entry stands in another register, which this change does not mark.

### Confirmation

`packages/bdp/test/authority/bd_writes_test.dart` holds, over a real bd store with its events journal off and on, a renewal that moves a lapsed lease forward, the renewals bd refuses, and a take-back that leaves a live claim and the lapsed claim of a holder nobody named. `packages/bdp/test/authority/bd_authority_test.dart` holds what each answer means over a bd that answers from memory: which refusals are lost and which failed, what is refused before any call, and what is served after a take-back. `packages/bdp/test/structure_test.dart` holds that the authority's comments name both.
