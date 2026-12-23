---
status: accepted
date: 2026-12-23
decision-makers:
  - "Nico Spencer"
consulted: []
informed: []
register:
  spec: 1
  slug: "beads-dart-runs-on-flutter-3-50-3-and-its-dart-3-14-3"
  surfaces:
    - ".fvmrc"
    - ".github/workflows/ci.yaml"
  obsoletes: []
  updates:
    - "beads-dart-pins-its-sdk-with-fvm-and-ci-runs-the-same-dart"
  obsoleted-by: null
  updated-by: []
  bead: "bdd-xrw"
  legacy-id: null
---

# beads_dart runs on Flutter 3.50.3 and its Dart 3.14.3

## Context and Problem Statement

beads_dart was pinned at Flutter 3.44.8, whose Dart is 3.12.2 (beads_dart#beads-dart-pins-its-sdk-with-fvm-and-ci-runs-the-same-dart). grid and lunar run on Flutter 3.50.3, and on 2026-12-23 Nico Spencer ruled that the repositories move to it one at a time.

Under Dart 3.12 a Dart program killed on macOS while it starts a child leaves that child stuck for good. From Dart 3.14.0 it does not (grid#grid-pins-its-sdk-with-fvm-and-ci-runs-the-same-dart).

## Decision Outcome

**The pin.** beads_dart is built and validated on Flutter 3.50.3, whose Dart is 3.14.3, and CI runs that Dart.

**What the move leaves alone.** No package's sdk constraint is raised, and no language feature newer than the constraints allow is adopted. The packages still say they run on Dart 3.12.

**What the move breaks.** Code or a test that fails only on the new SDK is repaired in the change that moves the pin, behind an unchanged public API. A failure that needs a public API change goes to the owner instead of being worked around.

This amends two sentences of beads_dart#beads-dart-pins-its-sdk-with-fvm-and-ci-runs-the-same-dart. The first is 'beads_dart pins the SDK it is built and validated on with fvm, at its repository root, at Flutter 3.44.8, whose Dart is 3.12.2.', in its version only: the pin is still fvm's and still at the root. The second is 'That is the version it already ran on, so the pin arrives without an upgrade.', which this upgrade ends. Its rulings on what moves with the pin and on the floor stand, and this move follows them.

It is falsified when beads_dart is built, validated or checked by CI on another Dart, or when a program killed on macOS under Dart 3.14.3 while it starts a child still leaves that child stuck.

### Consequences

* Good, because a killed build or test run on macOS no longer leaves a stuck child behind.
* Good, because beads_dart, grid and lunar are built on one SDK.
* Bad, because a station on a host without Flutter 3.50.3 installed under fvm cannot build beads_dart until its operator installs it.
* Bad, because nothing here runs on Dart 3.12 any more while the constraints still allow it, so a break there shows first in a consumer.
