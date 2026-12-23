---
status: accepted
date: 2026-12-23
decision-makers:
  - "Nico Spencer"
consulted: []
informed: []
register:
  spec: 1
  slug: "beads-dart-pins-its-sdk-with-fvm-and-ci-runs-the-same-dart"
  surfaces:
    - ".fvmrc"
    - ".github/workflows/ci.yaml"
  obsoletes: []
  updates: []
  obsoleted-by: null
  updated-by:
    - beads-dart-runs-on-flutter-3-50-3-and-its-dart-3-14-3
  bead: "bdd-xgl"
  legacy-id: null
---

# beads_dart pins its SDK with fvm at Flutter 3.44.8, and CI runs the same Dart

## Context and Problem Statement

Nothing in beads_dart pinned the SDK a host builds it with, so a grid station built and validated it on whatever Dart and Flutter came first on that host's PATH. A host whose first Dart and Flutter are of two Flutters breaks the build: on 2026-12-23 butane_flutter's gate failed in package resolution that way. CI already ran Dart 3.12.2, the Dart of Flutter 3.44.8.

On 2026-12-21 Nico Spencer ruled that the repositories pin their SDK with fvm (grid#grid-pins-its-sdk-with-fvm-and-ci-runs-the-same-dart), and on 2026-12-23 that beads_dart pins the version it runs on today before any upgrade. A station runs a repository's builds and validation plans on the SDK its pin names (grid#a-substations-build-and-validation-plans-run-on-the-dart-sdk-its-fvmrc-pins).

## Decision Outcome

**The pin.** beads_dart pins the SDK it is built and validated on with fvm, at its repository root, at Flutter 3.44.8, whose Dart is 3.12.2. That is the version it already ran on, so the pin arrives without an upgrade.

**What moves with it.** A change that moves the pin moves CI's Dart version and the tree's format with it, in the same change. CI has to run the Dart of the pin, and two Dart versions can format the same code differently, so one left behind fails the other's check. The agent manual names CI's version too and moves with it.

**The floor.** A package's sdk constraint says what the package needs, and the pin says what it is built with. Moving the pin is no reason by itself to raise a constraint.

This amends no entry. It is falsified when CI runs a Dart other than the pinned Flutter's.

### Consequences

* Good, because the station, CI and a developer who uses fvm build beads_dart on one Dart.
* Bad, because a station on a host without Flutter 3.44.8 installed under fvm cannot build beads_dart until its operator installs it.
* Bad, because CI's version is written by hand beside the pin, and nothing checks that the two agree.
