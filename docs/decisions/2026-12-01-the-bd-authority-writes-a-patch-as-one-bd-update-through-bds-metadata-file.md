---
status: accepted
date: 2026-12-01
decision-makers:
  - "Nico Spencer"
consulted:
  - "Claude (builder seat)"
informed: []
register:
  spec: 1
  slug: "the-bd-authority-writes-a-patch-as-one-bd-update-through-bds-metadata-file"
  surfaces:
    - "packages/bdp/lib/src/authority/bd/**"
  obsoletes: []
  updates:
    - "the-bd-authority-writes-a-provides-label-through-bd-ship"
  obsoleted-by: null
  updated-by:
    - the-bd-authority-claims-and-releases-a-bead-for-its-own-actor-as-one-atomic-call
  bead: "bdd-oz4"
  legacy-id: null
---

# The bd authority writes one patch as one bd update, its metadata through bd's file form and its labels added and removed

The owner ruled this on 2026-11-30, as bdd-oz4 records; the builder seat wrote it down for bdd-oz4.

## Context and Problem Statement

The grid's findings ledger keeps a metadata value that is a JSON object of up to 512 KB on a bead, beside the labels that index it, and it must land as one write. The owner ruled on 2026-11-30 that the ledger and its labels are written in one bd update through bd's file form, and that the bd authority may remove labels in general; the orchestration register records that ruling as orchestration#the-findings-ledger-has-four-ends-one-history-and-a-size-ceiling and orchestration#ledger-index-facts-are-labels-not-metadata-scalars.

The bd authority could not carry it. It lowered one patch to several bd processes, one label add each and then the update. It passed metadata as an argument, which bd refuses at about one megabyte. It refused an object or a list as a metadata value, and it refused every label removal.

bd 1.3.4 does it all in one call: its update reads a JSON object from a file and merges it into the bead's metadata one top-level key at a time, keeping the keys it does not name and holding an object as an object, and the same call adds and removes labels. It refuses that file beside the removal of a metadata key in one call.

## Decision Outcome

One patch is one bd update. Its metadata merge, its label adds and removes and its other field changes ride one call. A status change and a ship stay their own calls after it, as beads_dart#the-bd-authority-writes-a-provides-label-through-bd-ship rules.

The one exception is a patch that both sets and removes metadata keys. bd refuses its file form beside a key's removal, so the removal is one more update right after the first.

Metadata a write sets reaches bd only through bd's file form, never as an argument, so no argument bound limits its size. The file sits in a directory only the authority's user can read, and is deleted once the call that reads it returns or fails. A create stays two calls, the create under its external ref and then the merge, and the merge takes the same file form.

A metadata value may be any JSON value but null, and an object or a list is held and confirmed as that object, by JSON equality on the read-back. A text that spells a number, a boolean or null stays refused, because bd's argument form, which other actors still use, reads such a text as that value. A null stays refused because bd would keep the key, and no reader tells that apart from a removed key.

The authority may remove labels: a label the patched list no longer holds is removed on the one update. A whole-list change over a read that carries no labels stays refused, removal included, since the authority cannot know what it drops. A change that removes the export label of a provides label it adds is refused too, since the ship needs that label.

A removal is confirmed by a read on which the bead no longer holds the label. A read where no row holds a label confirms a removal, because then no bead holds one, but it never confirms an append. How a read projects labels is unchanged.

This amends the clause of beads_dart#the-bd-authority-writes-a-provides-label-through-bd-ship that the authority writes labels only by appending and refuses a change that would drop or replace one, and leaves the rest of that entry standing. It is falsified when bd accepts its file form beside a key's removal, since the second update then folds into the first; when bd's file form stops merging per top-level key; or when a bd's list omits labels on every row while a bead holds one.

### Consequences

* Good, because the findings ledger and the labels that index it land in one bd process, with no argument bound on the ledger's size.
* Good, because a patch costs one bd process however many labels and keys it names.
* Good, because a label the grid no longer wants can be taken off through the authority instead of by hand.
* Bad, because a patch that both sets and removes metadata keys is two updates, and a failure between them leaves the first standing.
* Bad, because each metadata write touches the local file system for a moment, and a directory a failed delete leaves behind holds the metadata it carried until the system clears it.

### Confirmation

The 'the bd authority writes' group of `packages/bdp/test/authority/bd_authority_test.dart` holds the one update with no label call, the file's content, place and removal when bd succeeds, refuses or cannot run, objects and lists confirmed by JSON equality, the refusals before any call, label removal and its confirmation, the unset exception and the create's merge. The real-bd tests of `packages/bdp/test/authority/bd_writes_test.dart` hold a metadata object over 1 MiB, objects, lists, a label add and a remove in one update, and the unset exception against a stamped bd 1.3.4, with the store's events journal off and on.
