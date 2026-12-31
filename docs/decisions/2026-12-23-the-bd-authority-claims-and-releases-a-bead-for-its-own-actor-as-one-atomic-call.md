---
status: accepted
date: 2026-12-23
decision-makers:
  - "Claude (builder seat)"
consulted: []
informed: []
register:
  spec: 1
  slug: "the-bd-authority-claims-and-releases-a-bead-for-its-own-actor-as-one-atomic-call"
  surfaces:
    - "packages/bdp/lib/src/authority/bd/**"
  obsoletes: []
  updates:
    - "the-bd-authority-writes-a-patch-as-one-bd-update-through-bds-metadata-file"
  obsoleted-by: null
  updated-by:
    - the-bd-authority-reads-a-written-bead-alone-under-its-last-whole-reads-evidence
    - the-bd-authority-renews-its-claim-and-takes-back-lapsed-claims-of-named-holders
  bead: "bdd-bgx"
  legacy-id: null
---

# The bd authority claims a bead for its own actor, and releases that claim, each as bd's one atomic call

Drafted by the builder seat for bdd-bgx; it is owed the owner's ratification.

## Context and Problem Statement

The bd authority wrote an assignee as a plain field and a status as a call of its own after it. So two actors that claimed one bead both succeeded, and the later one held it. The authority could not give a bead back at all, because it refuses to take an assignee off.

The grid claims a bead before it builds it, and every bd call of its writer is this authority's. A claim made as two calls is no claim.

bd has one verb for each, and each is one compare-and-set: a claim that is refused while another holds the bead and that its holder may repeat, and a release that holds only while a named holder has it.

## Decision Outcome

**The claim.** A patch that gives the bead to the authority's own actor and puts it in progress, and changes nothing else, is bd's one atomic claim. It is made even when the read already shows the actor holding the bead, since the read may be stale and bd lets a holder repeat its claim. A bead in progress that nobody holds is first put back to open, by an update that holds only while nobody holds it, because bd refuses to claim it as it stands.

**The release.** A patch that takes the assignee off and opens the bead, and changes nothing else, is bd's one atomic release, guarded by the authority's own actor and never by the assignee the read served. The store is read whole right before each write, so the assignee served is whoever holds the bead by then, and a guard on it would clear a later holder's claim. An authority gives back only its own actor's claim.

**Alone.** Either patch beside another change is refused before any call. bd takes no guard beside a claim, and a claim that also wrote text could land by half.

**The actor.** It is the one bd is run as, and no caller names it. A name given beside it could disagree with the one bd records, and the claim bd makes is that one's. An authority that runs bd as nobody in particular claims nothing and releases nothing.

This amends three sentences of beads_dart#the-bd-authority-writes-a-patch-as-one-bd-update-through-bds-metadata-file, for these two patches only:

* "One patch is one bd update.": a release is bd's release verb and no update, and a claim of a bead in progress that nobody holds is two updates.
* "The one exception is a patch that both sets and removes metadata keys.": the claim and the release are two exceptions more.
* "A status change and a ship stay their own calls after it", in its words on the status only: a claim and a release each move the status in the same call as the assignee.

Every other patch stays under all three sentences, a ship stays its own call, and the rest of that entry stands.

It is falsified when bd's claim or its guarded release stops being one atomic step, when bd claims a bead in progress that nobody holds, since the reopening before it then has no reason to stand, or when bd takes a guard beside a claim.

### Consequences

* Good, because of two actors that claim one bead, one holds it and the other is told so in bd's words.
* Good, because a late release never takes a later holder's claim.
* Bad, because a bead put back to open whose claim then fails stays open.
* Bad, because a release that landed fails unconfirmed when another actor claims the bead before the read-back.
* Bad, because bd reads two spellings of an actor that differ only in their separators as one, so a claim repeated under the other spelling changes nothing in bd and fails unconfirmed here.

### Confirmation

`packages/bdp/test/authority/bd_writes_test.dart` holds what each patch plans and what is refused before any call, and, over a real bd store with its events journal off and on, two actors claiming one bead, a claim of an abandoned bead, a repeated claim, a release, and a late release that leaves the later holder's claim. `packages/bdp/test/authority/bd_authority_test.dart` holds the receipts: bd's refusal carried whole, no call after a refused one, and the read-back. `packages/bdp/test/structure_test.dart` holds that the authority takes its actor from the bd it runs, and that opening one takes no actor.
