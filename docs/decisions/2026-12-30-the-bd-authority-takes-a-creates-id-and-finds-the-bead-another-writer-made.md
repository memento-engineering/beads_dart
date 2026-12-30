---
status: accepted
date: 2026-12-30
decision-makers:
  - "Claude (builder seat)"
consulted: []
informed: []
register:
  spec: 1
  slug: "the-bd-authority-takes-a-creates-id-and-finds-the-bead-another-writer-made"
  surfaces:
    - "packages/bdp/lib/src/authority/bd/**"
  obsoletes: []
  updates: []
  obsoleted-by: null
  updated-by: []
  bead: "bdd-8qx"
  legacy-id: null
---

# A create through the bd authority may name its bead's id, and finds the bead another writer made under it

Without this entry: A later change could judge a second writer's create by bd's words, write to the other writer's bead, or stop looking by external reference first.

Drafted by the builder seat for bdd-8qx; it is owed the owner's ratification.

## Context and Problem Statement

Two writers that each look for a bead by its external reference, find none and create, make two beads. A claim cannot help, because there is no bead yet. Both of the owner's grid stations read the same repositories' issues, so this can happen on any issue.

The approved design has the store decide: the bead is created under an id made from the issue's own, and the store refuses the second create. bd refuses a create under an id it already holds. The writer that came second then has to find the bead the first one made.

## Decision Outcome

**The id.** A create may name its bead's id, and bd alone decides whether that id is free. An id that bd could not hold as one id, or that the Scope would serve under another spelling, is refused before bd runs. bd's check of the store's prefix is never forced. A gate's create names no id.

**The reference comes first.** A bead already served under the create's external reference is the bead, whatever its id, and it is merged into and confirmed as before. That look-up cannot tell a writer's own retry from another writer's create, and a retry after a failed merge must still merge, also after a restart.

**The bead found after bd's refusal.** One whole read decides, and bd's words do not. A bead of that id under the same reference is another writer's, since the look-up before the create found none. It answers the create, is never written to and is not compared, except for the blockers the create named, without which the create fails unconfirmed. The caller is not told who made the bead.

**An id that is taken.** An id held under another reference, or whose bead has left the store, is taken, because a Scope never reuses an identity. What has left is known only while the authority is open; after a restart bd alone decides.

This amends no entry. Every rule of beads_dart#the-bd-authority-writes-a-creates-blockers-through-bd-create-deps stands.

It is falsified when bd makes a second bead under an id it holds, or overwrites the first, instead of refusing.

### Consequences

* Good, because two writers that make one id from one thing get one bead.
* Good, because no caller has to read bd's words to find the other writer's bead.
* Bad, because the second writer's title and metadata are dropped without a word.
* Bad, because the same create sent again finds the bead by its reference, and is then merged into it and confirmed against it.

### Confirmation

`packages/bdp/test/authority/bd_authority_test.dart` holds the one create with its id, the refused ids, the bead found after a refusal and the taken ids. `packages/bdp/test/authority/bd_writes_test.dart` holds two creates of one id started together against a real bd, with its events journal off and on.
