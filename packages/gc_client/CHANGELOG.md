## Unreleased

- `GcClient.createBead` creates a bead in one `gc bd create` and answers its id: title, type, priority, description, acceptance, metadata (objects held as objects, sent inline), labels, external ref and a `blocks` dependency on each bead it names, so a follow-up waits on the work it came from. `FakeGcClient` records it as `BeadCreated` and answers `fx-new-<n>`; `refuseCreates` refuses it. Breaking for a class that implements `GcClient`: it must add the member.

## 0.4.0

- `GcClient.patchBead` takes `acceptance`, the bead's whole acceptance criteria, set in the same `gc bd update` as its metadata and labels; an empty one is refused. `BeadPatched` records it. Breaking for a class that implements `GcClient`: its `patchBead` must take the parameter.

## 0.3.0

- `GcClient.patchBead` merges a metadata map (any JSON value but null, an object held as itself) into a bead and adds and removes labels, in one `gc bd update` whose metadata rides inline, since `gc bd` refuses bd's `@file` form. Its metadata text is capped at `patchMetadataLimit` (768 KiB). Breaking for a class that implements `GcClient`: it must add the member. `FakeGcClient` records it as `BeadPatched`.
- `Bead` carries the `labels` `gc bd show --json` prints.

## 0.2.0

- `Bead` carries the dependency rows `gc bd show --json` and `gc bd list --json` print, as `BeadDependency` values (id, status, type) in `Bead.dependencies`, transitionally until houston reads beads through BDP.
