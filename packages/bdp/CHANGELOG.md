# Changelog

## Unreleased

- **Breaking:** `BdFailure` requires `mayHaveRun` (bdd-2u0): a caller that
  makes one passes `false` when bd could not be started, so the call wrote
  nothing, and `true` for every other failure. A write whose bd call was
  killed, or whose answer could not be read, is now answered by what the store
  holds, since bd may have committed: completed when the store shows it, and
  otherwise failed, read as `unconfirmed` (a create's merge as `stood`). Its
  key, and the key of a write whose bd could not be started, runs again, and a
  retried update writes only what the store does not hold.
- A bd call whose process has exited answers though a child still holds its
  output (bdd-vk1): `BdProcessCli` waits for the end of stdout and stderr for
  at most `drainBound` after the exit, then answers with what it has read and
  bd's own exit code. Before, a child bd left behind held the call, and every
  later read and write of the authority, for as long as it lived. The child is
  not signalled.
- **Breaking:** `reclaimLapsed` requires `startWithin`, the longest the
  take-back may wait for its turn in the authority's queue (bdd-ern,
  `a-take-back-runs-only-within-the-wait-its-caller-allows`, accepted). One
  whose turn comes later runs neither bd nor a read and answers
  `BdReclaimFailed`, with how long it waited. A caller passes how long its own
  reasons to take the claims back stay good.

## 0.1.0-dev.11

- The bd authority serves a dependency whose target holds a slash (bdd-3by).
  One such target, `external:beads_dart:bdp/bdd-4ax` for example, made every
  read and write of the store fail. In a Link's identity, a target that holds
  `/`, `\`, a control character or `%` is now percent-encoded twice; every
  other target keeps the identity it had. A Link whose target holds `%` was
  served before and changes identity.
- The bd authority reads the beads a write concerns, not the whole store
  (bdd-4ax,
  `the-bd-authority-reads-a-written-bead-alone-under-its-last-whole-reads-evidence`,
  accepted). An update is preceded by one narrow `bd list --id=` of its bead,
  and every write is confirmed by narrow reads of the beads it wrote, so a
  write's cost no longer grows with the store. A narrow read is projected under
  the last whole read's evidence, and a whole read is taken in its place
  whenever it cannot say everything a whole one would. The polls, `refresh()`,
  the reads before a create and before an update that adds a `provides:` label,
  and the reads after a refused renewal, a take-back and a refused create stay
  whole. A new `refreshBeads(ids)` takes a narrow read for a host in the same
  process.

## 0.1.0-dev.10

- The bd authority renews claims beside its queue (bdd-e84). The `bd heartbeat`
  of a `renewClaim` no longer waits for the reads and writes, nor they for it;
  at most four run at once, and only the whole read that judges a refused one
  is queued. A renewal asked for beside the claim it renews may now run first,
  so await the claim. `BdProcessCli` no longer runs its calls one at a time: a
  call starts at once and may overlap others, so a caller that relied on their
  order awaits each call.
- A create through the bd authority may name its bead's id (bdd-8qx,
  `the-bd-authority-takes-a-creates-id-and-finds-the-bead-another-writer-made`,
  accepted). It rides the one `bd create` as `--id`. When bd refuses it because
  another writer made the bead of that id under the same external ref since the
  read before the create, the second writer gets that bead, written to no
  further; it fails `unconfirmed` when the bead lacks a named blocker. An id
  held under another ref, or whose bead has left the store, is
  `identity-taken`. A create with no id is unchanged, and a gate's create still
  names none.

## 0.1.0-dev.9

- The bd authority renews its actor's claim, and takes back lapsed claims
  (bdd-gno,
  `the-bd-authority-renews-its-claim-and-takes-back-lapsed-claims-of-named-holders`,
  accepted): `renewClaim` (`bd heartbeat`) moves the lease of the actor's
  claim forward and answers renewed, lost or failed, and `reclaimLapsed`
  (`bd reclaim`) takes back the lapsed claims of the holders it is given and
  answers what was taken back, or failed. Both are methods of
  `BdScopeAuthority`, for a host in the same process, and no BDP operation.
  Nothing existing changes.
- The README says which beads bd claims (bdd-rp6). A patch that sets
  `assignee` to the actor and `status` to `in_progress` was an update and a
  status call from any status. As bd's claim (bdd-bgx) it is refused
  (`rejected`) from any status but `open` and `in_progress`, such as
  `blocked` or `closed`, even when the actor already holds the bead. The
  code is unchanged.
- The bd authority claims a bead for its actor, and gives its own claim back
  (bdd-bgx,
  `the-bd-authority-claims-and-releases-a-bead-for-its-own-actor-as-one-atomic-call`,
  accepted): a patch that sets `assignee` to the actor and `status` to
  `in_progress` is `bd update --claim`, and one that removes `assignee` and
  sets `status` to `open` is `bd unclaim --if-assignee=<actor>`. Each rides
  alone and is refused beside another change. An `in_progress` bead with no
  assignee is put back to `open` under a guard before it is claimed. Before
  this version the claim's patch was two calls, so two actors that claimed one
  bead both succeeded, and the release's was refused. Breaking for a class
  that implements `BdCli`: it must add the member `String get actor`, who bd
  records its writes as.
- `serve_bd` is built with `dart build cli` (bdd-wv6), run from
  `packages/bdp` as the README gives it: Dart 3.14 refuses the earlier
  command, because sqlite3 carries build hooks. The program finds the SQLite
  library beside it, so `bundle/bin` and `bundle/lib` are moved together.
  `package:bdp` itself is unchanged.

## 0.1.0-dev.8

- A bd call whose bound passes is drained before it is killed (bdd-dpp):
  `BdProcessCli` keeps reading bd's output for a further `drainBound`
  (5 s unless given), and bd exiting within it wins, its answer returned
  whole. A caller whose event loop was held past the bound no longer kills
  a bd that had already answered and waited on the full pipe. A bd still
  running after the drain is killed and fails `ran past` as before.

## 0.1.0-dev.7

- The bd authority writes a create's blockers (bdd-ch0,
  `the-bd-authority-writes-a-creates-blockers-through-bd-create-deps`,
  accepted): a create may carry `blocked_by`, the bd ids of the beads it is
  blocked by, which ride the one `bd create` as
  `--deps=blocked-by:<id>,...`, no other bd process; the read-back confirms
  the bead lists a dependency of type `blocks` on each. A blocker the read
  does not serve is refused before bd runs, and bd's own refusal of one it no
  longer holds is the write's refusal; neither leaves a bead. A create with
  no blockers runs the call it ran before.

## 0.1.0-dev.6

- The bd authority follows bd's events journal when it is on, reading the
  store whole only when the journal shows a change, cannot be trusted, or
  thirty intervals have passed; it polls with whole reads otherwise; serve_bd's
  second line names the mode (bdd-cqj).
- The bd authority writes one patch as one `bd update` (bdd-oz4,
  `the-bd-authority-writes-a-patch-as-one-bd-update-through-bds-metadata-file`,
  accepted): metadata through bd's file form `--metadata=@<file>` (any JSON value but
  null, objects and lists held as objects, no argument size bound), and labels added
  and removed on that update. A patch that also removes metadata keys removes them on
  one more update; a create's merge takes the same form; `bd label add` is no longer
  called.

## 0.1.0-dev.5

- The bd authority appends labels (bdd-h12,
  `the-bd-authority-writes-a-provides-label-through-bd-ship`, proposed): an ordinary label
  through `bd label add`, a `provides:<cap>` label through `export:<cap>` and
  `bd ship <cap>`, never forced, bd's refusal on an open bead carried unchanged; a change
  that drops or replaces a label is refused before any call.

## 0.1.0-dev.4

- The bd authority reads the text fields bd omits when empty, `title`, `description`,
  `design`, `acceptance_criteria` and `notes`, as one group (bdd-4vt,
  `the-bd-authority-reads-a-text-field-bd-omits-as-empty-when-its-read-carries-text`,
  accepted): when any row of a read holds any of them, every bead of the read carries all
  five, a row that leaves one out holding it as empty text, so a store where no bead has a
  design yet reads design as empty, not unknown. A read where no row holds a text field
  carries none of them. `external_ref`, `await_id`, `close_reason` and `metadata` are still
  carried only when some row of the same read holds a value for that field.
- The bd authority carries a bead's `labels` (bdd-7nl,
  `the-bd-authority-reads-labels-bd-omits-as-empty-when-its-read-carries-a-label`,
  proposed): when any row of a read holds a label, every bead of the read carries `labels`,
  a row that leaves them out holding an empty list. A read where no row holds a label
  carries none, so labels read unknown. A `labels` value that is not a list of non-empty
  text refuses the read.

## 0.1.0-dev.3

- `package:bdp/client.dart` is the client alone: everything `bdp.dart` exports but the
  authority, so it reaches neither `dart:io` nor SQLite and compiles for the web. `bdp.dart`
  is unchanged. bdp now lives in memento-engineering/beads_dart.
- The bd authority serves the Work Scope's writes (grid-1c4c). An update of exactly
  `/description`, `/design` and `/acceptance_criteria` at an `expectedRevision` is the guarded
  text update, one `bd update` of all three; every other change naming a whole-text field, the
  title in any change among them, is still `validation-failed`. A close carrying no
  `close_reason` is `bd update --status=closed`, a gate's close is `bd gate resolve`, and a
  `create-bead` whose `issue_type` is `gate` is `bd gate create`, found again by its
  `await_id`. A metadata key a patch names is merged even when the read before holds it.
  `BdScopeAuthority.open` takes `confirmInterval`, the wait between the reads that confirm a
  write; `package:bdp/bd.dart` exports `BdWriteFailure` and `bdWriteFailureOf`, which read a
  failed write's receipt; and bd's refusal of a call and a supplied bead id carry the
  `diagnostics` a `validation-failed` receipt problem requires.
- A bd store is served as a Scope over bd's own CLI and JSON (grid-cyw,
  `a-bdp-server-over-bds-cli-stands-in-for-bd-until-bd-speaks-bdp`, proposed).
  `AuthorityScope` is the surface `authorityHandler` serves and the
  in-process binding decodes; `ScopeAuthority` implements it unchanged, and
  `authorityHandler` takes any `AuthorityScope`, awaiting its `mutate`.
  `package:bdp/bd.dart`, apart from `bdp.dart`, holds `BdScopeAuthority`, which
  serves the last whole `bd list` as a Scope with a polled changefeed and writes
  one operation per transaction through bd's own verbs; `serveBdStore`, which
  serves it over HTTP; and the `serve_bd` program.
- `package:bdp/bd.dart` exports `bdListArguments`, the bd authority's whole read, for a writer
  that lists before it writes (grid-dip), and `BdScopeAuthority.open` takes `snapshotLifetime`,
  how long a snapshot's handle is kept and what discovery advertises as
  `maximumSnapshotLifetime`; it defaults to five minutes, as before. `BdScopeAuthority.open`
  no longer reads bd's version, so a bd whose `bd version` fails still opens and is served, and
  `BdScopeAuthority.bdVersion` is gone; `serveBdStore` reads the version once as it starts,
  before it opens the authority, and `BdStoreServer.bdVersion` holds it.
- The package's tests run from the generated `test/all_test.dart` (grid-1tq,
  `a-package-runs-its-tests-from-one-generated-entry-and-only-a-file-the-tool-lists-runs-apart`,
  proposed), which calls every test file's `main` under a group named by its path; a plain
  `dart test` runs it through `dart_test.yaml` `paths:`, and no file runs apart. Tests a run ran:
  548 before, 549 after (the new `test/test_entry_test.dart`).
  The gate's wall time on this host: 522 s before, 197 s after; the CI gate job took 23.2 and
  21.7 minutes before.
- A Type installed with other content at a pinned Type ID is pinned as a new revision beside
  the earlier ones instead of refused (grid-29q). `ScopeAuthority.installType` answers the
  `AuthorityTypeRevision` it pinned, null when the content is identical to the current
  revision; `AuthorityTypeRegistry.revisionsOf` lists a Type's revisions in installation order,
  every other member answers the current one, and `AuthorityTypeRegistry.project` reads
  properties written under an earlier revision through the current one. A revision is named by
  `authorityTypeRevisionOf`, a digest of its descriptor and schema. A revision that changes
  what the Type describes, or makes conformance cyclic, throws `ArgumentError`. An existing
  store gains an empty `type_revisions` table; nothing in it moves.

**Breaking:** `ScopeAuthority.mutate`'s `inadmissibleNumbers` maps each pointer to the exact
decimal value its literal denotes, rather than listing the pointers. Numbers enter request
identity in a new spelling, so a retry of a request carrying a number whose receipt was
retained before the upgrade is an `idempotency-conflict` rather than a replay. Waiting does
not resolve it: a completed receipt keeps the fingerprint its key is bound to for the life of
its epoch — past its retention only its detail expires — and only a failed receipt is
forgotten. Nothing migrates in the development line: a store holding receipts from before the
upgrade is reinitialized before such retries are relied on. `reinitialize()` deletes every
Bead, Link and receipt and starts a new epoch, so it discards the store's current state, not
only its receipts; the pinned Types and the old epoch's change groups survive it.

- Every authority advertises its request body bound in its discovery,
  `limits.request.bodyBytes` = `ScopeAuthority.maximumBodyBytes` (1 MiB), in process as over
  HTTP, and `authorityHandler` refuses a longer body as `request-too-large`.
- `isAdmissibleNumber` and `semanticText` are exported from `package:bdp/bdp.dart`: the rule by
  which an authority admits a number, and the text by which it identifies a JSON value.
- `ScopeAuthority`'s `close`, `reinitialize`, `installType`, `mutate`, `watch` and
  `snapshotDocument` are marked `@effect`, and so is `ChangefeedSubscription.cancel`, so
  `genesis_lint` reports a direct call to any of them from a build or from code that is
  neither an `@effect` member nor an effect leaf's lifecycle; a call through a function value,
  and a constructor, are not diagnosed. `HandlerClient.send`, which delivers a request to the
  authority's handler, is marked `@effect` too. Every member of every type, extension and function the package exports is
  held, by a test over the analyzer's element model, to `@effect` or a reviewed list of
  members that act on nothing; the value types are listed once, as types, not member by
  member. Every public constructor of an exported type that is not a value is classified as
  acting on nothing or as acting — `ScopeAuthority.file` and `.memory` act, and the lint,
  which sees member calls only, does not diagnose them.
- A file authority waits out another connection's lock with a busy handler of its own,
  installed before the open's first statement: every statement waits up to `lockTimeout`
  (10 s by default) before failing with `SQLITE_BUSY`, and `onLockWait` is called each time
  one finds a lock held. It runs inside SQLite's busy handler and must not use the authority;
  if it throws, the statement stops waiting and the throw reaches the caller of the open or
  operation in place of `SQLITE_BUSY`.
- Requests compare numbers as exact decimals: `9007199254740992` and `9007199254740993` under
  one key are an `idempotency-conflict`, not a replay, in process as over HTTP, and two
  inadmissible literals that parse to one double are two requests. Schema `enum`, `const` and
  `uniqueItems`, and no-op detection, compare numbers the same way.
- An in-process integer is admitted only when it round-trips through binary64 as a literal
  would: `2^62` and `2^63 - 1` are now refused, as they always were over HTTP. A non-finite
  double fails its operation instead of throwing.
- A `watch` backlog is read in transactions of at most `backlogBatchGroups` groups, yielding
  between them, and ends with `cursor-expired` if the Scope is reinitialized during it; `close`
  ends a watcher mid-backlog.
- Type inventory cursors carry their epoch, so every cursor expires across a reinitialization.
- Installing a Type refuses `examples` that is not an array, a repeated `required` or `type`
  entry, and a root `$id` with a fragment.

## 0.1.0-dev.2

**Breaking:** an empty Scope's snapshot checkpoint is `<epoch>_0`, not `genesis`; installing a
Type refuses schema constructs the validator does not implement.

- Live observation follows the database: a file authority with a live watcher delivers groups
  other connections commit, and ends the watcher with `cursor-expired` when another connection
  reinitializes the Scope. `close()` ends every watcher.
- Idempotency compares requests by value: `1`, `1.0` and `1e0`, or `0` and `-0.0`, are one
  request.
- Checkpoints and Bead and Link collection cursors carry their epoch, so neither continues
  across a reinitialization.
- A Type is pinned once per ID across connections, validated against the store's pinned
  contract, and kept as an unmodifiable deep copy.
- The `types/` inventory pages in canonical-uri order with `limit` and `cursor`; the HTTP
  changefeed refuses `after` together with `start=now`.
- Cancelling a `follow` does not wait on an idle SSE body from a client that ignores aborts.
- The members of `LocalScope` that act on a Scope — `snapshot`, `follow`, the six singleton
  mutations and `batch` — and `bootstrap` are marked `@effect` (from the dependency-free
  `genesis_foundation`), on the interface and on `ScopeClient`'s and the authority's
  implementations, so `genesis_lint` polices where they are called.

## 0.1.0-dev.1

- BDP v0 wire types typed from the schema bundle, with value equality and JSON codecs
  that echo opaque tokens byte for byte.
- `LocalScope`, the Scope operations an in-process authority implements.
- `ScopeClient`: discovery, reads, paginated collections with Selectors, incident Links,
  the six singleton mutations, `batch`, receipts, finite and SSE changefeed with the
  durable-checkpoint reconnect rule, and snapshot bootstrap.
- `Replica`: atomic change-group application over a verified snapshot.
- The authority: `ScopeAuthority` and `authorityHandler`, one BDP Scope (Transactional
  subset) over SQLite with its change-group log, receipts, changefeed, Event Sources and
  snapshots.
- `ScopeAuthority` is a `LocalScope`: in process it answers the client's typed operations
  with the documents its HTTP handler serves, decoded by the client's codecs, except Type
  Descriptor reads, which it answers from its pinned Types because the handler serves no
  descriptor documents.
- `package:bdp/testing.dart`: `HandlerClient`, an `http.Client` that answers from a shelf
  handler in process, so a `ScopeClient` can drive `authorityHandler` with no socket.
