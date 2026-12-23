## Unreleased

- `processRun` and `SubprocessGcClient`, `sling` included, look a bare executable name up on the PATH of the given `environment` under Dart 3.14 as under 3.12 (bdd-wv6). Since 3.14 Dart itself looks it up on the caller's PATH, so another `gc` than the one asked for could run. A name that PATH does not hold fails as a spawn that cannot start, a `ProcessException` from `processRun` and a `GcTransportException` from `SubprocessGcClient`; the caller's PATH is never used in its place. A path, and a name given with an `environment` that sets no PATH, are spawned unchanged.

## 0.7.0

- `GcClient.listByRoot` dates every bead it lists. Since 0.6.0 a bead of a loop's second or later iteration, which only `gc ready` reaches, was listed without `started_at` or `closed_at` on every city, not only a split one, because `gc ready --json` prints neither (memento-engineering/beads_dart#29). `listByRoot` now makes a sixth read, one `gc bd show <id>... --json` over every id its five membership reads hold, and each listed bead is its row from that read, whichever read reached it: it carries the `started_at`, `closed_at`, labels, notes and dependency rows `gc bd show` prints, and a bead both reads returned is no longer its dependents row. The read throws, naming the ids, when it exits non-zero, prints anything but an array of bead rows, prints no row for a listed bead or prints a closed bead without `closed_at`, so a city where `gc bd show` cannot answer for a run's beads now fails a call that used to answer. A list costs six gc processes, and the ids ride one command line. On a split city, whether `gc bd show` reads a bead from the second store is not probed, so `listByRoot` there either dates every bead or throws naming the ones gc could not show. A run with no beads makes no sixth read. `FakeGcClient.listByRoot` is unchanged.

## 0.6.0

- `GcClient.listByRoot` lists every bead of a run on a city that keeps run beads in a second store, where it listed none or failed (memento-engineering/beads_dart#24). It no longer runs `gc bd list`, which reads the work store only. It runs five reads, one after another, and lists their union by id without the root: `gc bd dep list <root> --direction=up --json`, keeping the rows that track the root and name it in `gc.root_bead_id` (every status, deferred included; a convoy that holds the root is no step), then `gc ready --status <status> --include-ephemeral --metadata-field gc.root_bead_id=<root> --json` for open, in_progress, blocked and closed, which reaches the beads of a loop's second and later iterations. A bead both read is its dependents row. A bead of a loop's second or later iteration tracks its iteration's scope, so only `gc ready` reaches it, and the list can miss it: a deferred one always, since `gc ready` cannot select deferred; a blocked one on a city that keeps run beads in one store, where gc 1.5.1's `gc ready --status blocked` lists none; and one that moves back between two of the reads, which run one after another (a release to open, a reopen). Each read must exit 0 and print JSON null, an array, or an object whose `issues` is an array; anything else, empty output and text that is not JSON included, throws, so a run is never listed empty because a read went unanswered. A listed bead carries what its read printed: no dependency rows from the dependents read on any city, and, on a split city, no labels, notes, `started_at` or `closed_at`. `FakeGcClient.listByRoot` is unchanged.

## 0.5.0

- `GcClient.createBead` creates a bead in one `gc bd create` and answers its id: title, type, priority, description, acceptance, metadata (objects held as objects, sent inline), labels, external ref and a `blocks` dependency on each bead it names, so a follow-up waits on the work it came from. `FakeGcClient` records it as `BeadCreated` and answers `fx-new-<n>`; `refuseCreates` refuses it. Breaking for a class that implements `GcClient`: it must add the member.

## 0.4.0

- `GcClient.patchBead` takes `acceptance`, the bead's whole acceptance criteria, set in the same `gc bd update` as its metadata and labels; an empty one is refused. `BeadPatched` records it. Breaking for a class that implements `GcClient`: its `patchBead` must take the parameter.

## 0.3.0

- `GcClient.patchBead` merges a metadata map (any JSON value but null, an object held as itself) into a bead and adds and removes labels, in one `gc bd update` whose metadata rides inline, since `gc bd` refuses bd's `@file` form. Its metadata text is capped at `patchMetadataLimit` (768 KiB). Breaking for a class that implements `GcClient`: it must add the member. `FakeGcClient` records it as `BeadPatched`.
- `Bead` carries the `labels` `gc bd show --json` prints.

## 0.2.0

- `Bead` carries the dependency rows `gc bd show --json` and `gc bd list --json` print, as `BeadDependency` values (id, status, type) in `Bead.dependencies`, transitionally until houston reads beads through BDP.
