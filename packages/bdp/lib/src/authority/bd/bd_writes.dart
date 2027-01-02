/// One operation turned into the bd calls that write it, decided before any
/// call runs.
///
/// A bd store is written by many actors, so no call replaces a field or map
/// another actor also writes: metadata is merged per key, notes are
/// appended, a status moves through bd's own verbs, and a free-text field
/// is written by the create that makes the bead and by the one guarded text
/// update, which sets description, design and acceptance together at an
/// expected revision, and by nothing else. A create that carries metadata is
/// two calls, the create carrying an external ref and then the update that
/// merges the metadata, so a bead whose merge failed stays findable by that
/// ref. A create's blockers ride the create itself, as `--deps`, so a bead is
/// never served without the dependencies it was made with. A create may name
/// its bead's id, which rides the create as `--id`; bd alone says whether it
/// is free. A gate's create names none.
///
/// One patch is one `bd update`: its label adds and removes, its metadata
/// merge and its other flags ride one call, and a status change and every
/// ship are their own calls after it. Metadata a write sets reaches bd only
/// through bd's file form, [bdMetadataFileArgument], never as an argument,
/// so its size has no argument bound and a value may be any JSON value but
/// null, an object or a list held as that object. bd refuses the file form
/// beside the removal of a key, so a patch that both sets and removes keys
/// removes them on one more update right after.
///
/// Two patches are not written that way, because a bead claimed in two calls
/// is claimed by both of two actors. The claim, which gives the bead to the
/// authority's own actor and puts it in progress, is `bd update --claim`;
/// the release, which takes the assignee off and opens the bead, is
/// `bd unclaim --if-assignee=<actor>`, guarded by that actor and never by
/// the assignee a read served. Each is one compare-and-set of bd's, rides
/// alone, and is refused before any call beside another change; bd refuses
/// the claim of a bead another holds, and the release of one the actor does
/// not hold.
///
/// Labels are added and removed on that update. bd reserves the `provides:`
/// prefix to its ship verb, so a `provides:<cap>` label is written by the
/// label `export:<cap>` and then `bd ship <cap>`, which bd makes only on a
/// closed bead; no call forces it.
library;

import 'dart:convert';

import '../../problem.dart' show ProblemDetails;
import '../json_text.dart';
import '../operations.dart';
import '../patch.dart';
import '../problem.dart';

// The titles of the problems a write through the bd authority answers, by
// which [bdWriteFailureOf] tells apart those that share a code.

/// A key that is not a valid Idempotency-Key.
const bdKeyTitle = 'Idempotency-Key is not a valid key';

/// A target that names no operation.
const bdTargetTitle = 'No such operation target';

/// An operation the authority does not serve.
const bdUnservedTitle = 'Operation is not served by this authority';

/// A key already bound to another request.
const bdKeyBoundTitle = 'Idempotency key is bound to a different request';

/// A batch of more operations than one transaction carries.
const bdTooManyTitle = 'Too many operations';

/// A store that could not be read before the write.
const bdUnreadTitle = 'The bd store could not be read before the write';

/// A number the Scope cannot hold.
const bdNumberTitle = 'Number literal is not admissible';

/// A change bd has no write for, refused before any call.
const bdNoWriteTitle = 'bd has no write for this change';

/// A change that does not apply to the bead's properties.
const bdPatchTitle = 'Property Change cannot apply';

/// A gate's create that supplies its bead's id.
const bdSuppliedIdTitle = "bd allocates every gate's id";

/// A bead or a gate's bead the read does not serve.
const bdNoResourceTitle = 'No such Resource';

/// A create blocked by a bead the read does not serve, refused before any
/// call.
const bdNoBlockerTitle = 'No such blocker';

/// A create of a Type that is not installed.
const bdTypeTitle = 'Type is not installed';

/// A create of a Type that describes Links.
const bdLinkTypeTitle = 'Resource state is not admissible';

/// A create whose external ref more than one bead holds.
const bdRefTakenTitle = 'More than one bead holds the external ref';

/// A gate's create whose key more than one gate holds.
const bdGateTakenTitle = 'More than one gate is held under the key';

/// A create whose id names a bead under another external ref, or none.
const bdIdTakenTitle = 'Another bead holds the id';

/// A create whose id is that of a bead that has left the store.
const bdIdLeftTitle = "The id's bead has left the store";

/// An expected revision the bead is no longer at: nothing was written.
const bdMovedTitle = 'Resource is not at the expected revision';

/// A bd that could not be started, so the call wrote nothing, or an update
/// whose metadata file could not be written.
const bdUnrunTitle = 'bd could not be run';

/// A call bd refused, its detail bd's own explanation.
const bdRejectedTitle = 'bd refused the write';

/// A create bd printed no id for.
const bdNoIdTitle = 'bd create named no bead';

/// A create that stood while the merge of its metadata did not.
const bdStoodTitle = 'The create stood and the merge of its metadata did not';

/// A write the reads after it never served.
const bdUnconfirmedTitle = 'bd did not confirm the write';

/// A write bd gave no usable answer to, its call killed or its answer
/// unreadable, that the store does not show.
const bdUnansweredTitle =
    'bd gave no usable answer and the store does not show the write';

/// What a failed write through the bd authority was, as
/// [bdWriteFailureOf] reads its receipt's problem.
enum BdWriteFailure {
  /// Refused before any bd call: the change is one bd has no write for, a
  /// create names a blocker the read does not serve or an id bd could not
  /// hold as spelled, or a gate's create names an id.
  refused,

  /// bd refused the call; the message is bd's own explanation, whole.
  rejected,

  /// The bead moved past the expected revision; nothing was written.
  moved,

  /// bd took the write and the reads after it never served it, or the
  /// bead another writer made under a create's id lacks a blocker the create
  /// named; the instance is the bead's URL. Also a write bd gave no usable
  /// answer to that the store does not show, whose instance is the bead's URL
  /// for an update and absent for a create or a gate that was not found.
  unconfirmed,

  /// A create stood and the merge of its metadata did not; the instance is
  /// the bead's URL.
  stood,

  /// Anything else: a bead the read does not serve, a key or ref two beads
  /// hold, an id already taken, a Type not installed, a bd that could not be
  /// started, a create that named no bead.
  failed,
}

/// What the failed write whose receipt carries [problem] was, a message
/// saying why, and the URL of the bead it names when it names one.
///
/// A refusal's message is its detail, else its first diagnostic's, else its
/// title; a rejection's is bd's own explanation whole; every other one is
/// its detail, else its title.
({BdWriteFailure kind, String message, String? instance}) bdWriteFailureOf(
  ProblemDetails problem,
) {
  final kind = switch ((problem.code, problem.title)) {
    ('validation-failed', bdRejectedTitle) => BdWriteFailure.rejected,
    ('validation-failed', _) => BdWriteFailure.refused,
    ('revision-mismatch', bdMovedTitle) => BdWriteFailure.moved,
    ('revision-mismatch', bdUnconfirmedTitle) => BdWriteFailure.unconfirmed,
    ('revision-mismatch', bdUnansweredTitle) => BdWriteFailure.unconfirmed,
    ('revision-mismatch', bdStoodTitle) => BdWriteFailure.stood,
    _ => BdWriteFailure.failed,
  };
  final message =
      problem.detail ??
      (kind == BdWriteFailure.refused
          ? problem.diagnostics?.firstOrNull?.message
          : null) ??
      problem.title ??
      problem.code;
  return (kind: kind, message: message, instance: problem.instance);
}

/// The operation fails with [problem] before any bd call runs.
final class BdWriteRefused implements Exception {
  /// A refusal with [problem].
  const BdWriteRefused(this.problem);

  /// The problem the failed receipt carries.
  final AuthorityProblem problem;
}

/// The fields of a served bead that do not yet hold what a write authored,
/// by name; empty once the write is confirmed.
typedef BdDiffering = List<String> Function(JsonMap served);

/// The free-text fields bd writes only whole: the create that makes the bead
/// sets them, and the one guarded text update sets [bdGuardedTextFields]
/// together; no other update replaces them.
const bdWholeTextFields = [
  'title',
  'description',
  'design',
  'acceptance_criteria',
];

/// The texts the guarded text update sets together, by the property that
/// carries each, with the flag of `bd update` that writes it, in the order
/// the call names them.
const bdGuardedTextFields = {
  'description': 'description',
  'design': 'design',
  'acceptance_criteria': 'acceptance',
};

/// The fields an update writes through one flag of `bd update`, by the
/// property that carries each.
const bdScalarFlags = {
  'priority': 'priority',
  'issue_type': 'type',
  'assignee': 'assignee',
  'external_ref': 'external-ref',
};

/// The properties a create may carry. `blocked_by`, the bd ids of the beads
/// the create is blocked by, is an argument of bd's create, and no read
/// serves it: the read-back finds each as a dependency of type `blocks`.
const bdCreateProperties = {
  ...bdWholeTextFields,
  'notes',
  'priority',
  'issue_type',
  'assignee',
  'external_ref',
  'metadata',
  bdBlockedBy,
};

/// The property of a create naming the bd ids of the beads it is blocked
/// by, a list of non-empty texts.
const bdBlockedBy = 'blocked_by';

/// The type of the dependency a create's blocker is held as.
const bdBlocksType = 'blocks';

/// The properties a gate's create carries, every one of them a non-empty
/// text: its `issue_type`, `gate`; the key it is found again by; the bd id
/// of the bead it blocks; and the reason it is opened for. `blocks` and
/// `reason` are the arguments of bd's gate verb, and no read serves them.
const bdGateCreateProperties = ['issue_type', 'await_id', 'blocks', 'reason'];

/// What bd puts before a gate's reason, the last paragraph of the gate's
/// description.
const bdGateReasonLead = 'Reason: ';

/// The fields of the served beads, by bd id, that do not yet hold what a
/// write of the bead [id] authored, by name; empty once it is confirmed.
typedef BdServedDiffering =
    List<String> Function(String id, Map<String, JsonMap> served);

/// The one call of a gate's create, the key it is found again by, the bead
/// it blocks, and how its read-back is confirmed.
typedef BdGateCreatePlan = ({
  String key,
  String blocks,
  List<String> create,
  BdServedDiffering differing,
});

/// The argument of `bd update` that merges the JSON object a file holds into
/// the bead's metadata, one top-level key at a time, before the file's path.
///
/// A planned call holds it alone, and the authority completes it with the
/// absolute path of a file it writes for that call and deletes after it.
const bdMetadataFileArgument = '--metadata=@';

/// The calls of one update, in order; the JSON text of the object of every
/// metadata key it sets, which the call holding [bdMetadataFileArgument]
/// reads from a file, or null when it sets none; and how its read-back is
/// confirmed.
typedef BdUpdatePlan = ({
  List<List<String>> calls,
  String? metadata,
  BdDiffering differing,
});

/// The calls of one create: the create itself, carrying the beads it is
/// blocked by; the metadata it merges after it through bd's file form, each
/// value one [bdMetadataValue] admits; and how its read-back is confirmed.
///
/// [id] is the bd id the create asks for, or null when bd is to allocate it.
/// [unblocked] names each blocker of the create that a served bead lists no
/// `blocks` dependency on; [differing] names them among its other fields.
typedef BdCreatePlan = ({
  String ref,
  String? id,
  List<String> create,
  JsonMap metadata,
  BdDiffering differing,
  BdDiffering unblocked,
});

/// The bd calls that apply [operation] to the bead [id], whose served
/// properties are [current].
///
/// A change that is exactly one `add` or `replace` at each of
/// [bdGuardedTextFields] is the guarded text update: one `bd update` setting
/// all three, made only at an expected revision, which the authority checks
/// against its read of the bead before the call.
///
/// Every other change is one `bd update` carrying all its flags, followed
/// by the status call and then every ship, so one change can close a bead
/// and ship it. The metadata keys the change sets are one JSON object, the
/// plan's `metadata`, which that update reads through
/// [bdMetadataFileArgument]; on a first run a key the change names is set
/// even when the current properties already hold it, so a merge asked for is
/// always one bd makes. A key the change removes is `--unset-metadata=<key>` on that
/// update, or, when the change also sets a key, on one more update right
/// after it, since bd refuses its file form beside an unset. A change to
/// `status` `closed` is `bd gate resolve` for a gate, `bd close` when it
/// carries a `close_reason`, and `bd update --status=closed` otherwise.
///
/// Two changes are the exceptions, each known by its changes alone, in
/// either order. A change that sets `assignee` to [actor], who bd records
/// this authority's writes as, and `status` to `in_progress` is the claim,
/// `bd update --claim`, made whatever [current] shows, since a read may be
/// stale and bd lets a holder repeat its claim. bd refuses to claim a bead
/// in progress that nobody holds, so over one an update back to `open`,
/// guarded by both, comes first. A change that removes `assignee` and sets
/// `status` to `open` is the release, `bd unclaim --if-assignee=<actor>`,
/// whoever [current] shows as the holder, so it gives back [actor]'s claim
/// and no other. An empty [actor] claims nothing, and its release is
/// refused: bd would write as some other name.
///
/// A labels change adds, on that update, each label the patched list holds
/// and the bead does not, and removes each label the bead holds and the
/// patched list does not. A `provides:<cap>` label is the label
/// `export:<cap>`, unless the bead holds it, and then `bd ship <cap>`,
/// which labels the closed bead holding `export:<cap>` with
/// `provides:<cap>`. [served] holds the served properties of the store's
/// beads by bd id, by which a ship another bead would answer is refused. A
/// read that carries no labels says nothing of them: a change at
/// `/labels/-` appends onto an empty list, and the write is confirmed only
/// by a read holding every label it appended and none it removed.
///
/// [first] is the bead's properties the first run of this write under its key
/// was planned over, and null on a first run. A retry applies the change to
/// [first], and what the change authors is what differs between [first] and
/// that result; [current] decides only what is already held. A scalar, a
/// metadata key set or unset, a label added or removed, the status call and a
/// ship are each left out when [current] already holds them, as the read-back
/// judges it, so nothing is removed twice. The plan's `differing` still checks
/// every field the whole change authored. A claim is planned from [current]
/// and always made; a release makes no call when [current] shows the bead
/// open with no assignee. The guarded text update is planned as on a first
/// run.
///
/// An appended note is confirmed, and on a retry left out, only when it is
/// found after the notes the plan started from, or anywhere in notes that no
/// longer begin with them.
///
/// Throws [BdWriteRefused] for a change bd has no write verb for, before any
/// call: any other change naming a whole free-text field, a whole metadata
/// map or the whole properties, a notes change that does not extend the
/// current notes, a whole-labels change a read that carries no labels
/// cannot apply, a label that is empty, holds a comma or is a `provides:`
/// naming no capability or one another served bead exports, a change that
/// adds `provides:<cap>` while it removes `export:<cap>`, a metadata value
/// [bdMetadataValue] refuses, a text holding NUL, a claim or a release
/// beside any other change, a release of a bead with no assignee, any other
/// removal of the assignee, and any property no flag writes.
BdUpdatePlan planBdUpdate(
  UpdateProperties operation,
  String id,
  JsonMap current, {
  required String actor,
  Map<String, JsonMap> served = const {},
  JsonMap? first,
}) {
  if (_claimOrRelease(operation, id, current, actor, first) case final plan?) {
    return plan;
  }
  for (final change in operation.change) {
    final path = change['path']! as String;
    if (path.isEmpty || path == '/metadata') {
      throw _invalid(
        operation,
        '/change',
        path.isEmpty
            ? 'a change of the whole properties replaces what other actors '
                  'wrote; change one property at a time'
            : 'a change of the whole metadata map replaces keys other '
                  'actors set; change one key at a time',
      );
    }
  }
  if (_guardedText(operation, id) case final plan?) return plan;
  final retried = first != null;
  final started = first ?? current;
  for (final change in operation.change) {
    final key = _topToken(change['path']! as String);
    if (bdWholeTextFields.contains(key)) {
      throw _invalid(
        operation,
        '/change',
        '$key is free text other actors also write: bd writes it whole only '
            'by the create that makes the bead, and by the one guarded text '
            'update of description, design and acceptance together at an '
            'expected revision',
      );
    }
  }
  for (final change in operation.change) {
    if (change['path'] == '/labels' &&
        change['op'] != 'test' &&
        !started.containsKey('labels')) {
      throw _invalid(
        operation,
        '/change',
        'labels are unknown to this read, so a labels change appends at '
            '/labels/- one label at a time',
      );
    }
  }
  final named = {
    for (final change in operation.change)
      if (change['op'] != 'remove') ?_metadataEntry(change['path']! as String),
  };
  final base = {...started};
  if (!base.containsKey('metadata') &&
      operation.change.any(
        (change) => (change['path']! as String).startsWith('/metadata/'),
      )) {
    // A read that carries no metadata says nothing of its keys; a per-key
    // change merges into whatever bd holds.
    base['metadata'] = <String, Object?>{};
  }
  if (!base.containsKey('labels') &&
      operation.change.any(
        (change) => (change['path']! as String).startsWith('/labels/'),
      )) {
    // A read that carries no labels says nothing of them; bd's label adds
    // only add, so an appended label lands beside whatever bd holds, and an
    // index into the empty list cannot apply.
    base['labels'] = <Object?>[];
  }
  final next = _patched(operation, base);
  final gate = base['issue_type'] == 'gate';
  final flags = <String>[];
  final checks = <BdDiffering>[];
  final set = <String, Object?>{};
  final unsets = <String>[];
  final shipCalls = <List<String>>[];
  List<String>? status;
  final keys = {...base.keys, ...next.keys}.toList()..sort();
  for (final key in keys) {
    final had = base.containsKey(key);
    final has = next.containsKey(key);
    if (had == has &&
        jsonEquals(base[key], next[key]) &&
        (key != 'metadata' || named.isEmpty)) {
      continue;
    }
    final after = next[key];
    if (bdScalarFlags[key] case final flag?) {
      if (!has) throw _invalid(operation, '/change', 'bd cannot remove $key');
      final argument = '--$flag=${_scalar(operation, key, after)}';
      List<String> check(JsonMap served) => [
        if (!jsonEquals(served[key], after)) key,
      ];
      if (!retried || check(current).isNotEmpty) flags.add(argument);
      checks.add(check);
      continue;
    }
    switch (key) {
      case 'notes':
        final before = switch (base['notes']) {
          final String text => text,
          _ => '',
        };
        if (after is! String || !after.startsWith(before)) {
          throw _invalid(
            operation,
            '/change',
            'a notes change appends to the current notes and never '
                'replaces them',
          );
        }
        var rest = after.substring(before.length);
        if (before.isNotEmpty && rest.startsWith('\n')) {
          rest = rest.substring(1);
        }
        if (rest.isEmpty) {
          throw _invalid(
            operation,
            '/change',
            'the notes change appends nothing',
          );
        }
        List<String> check(JsonMap served) => [
          if (!_appended(served, before, rest)) 'notes',
        ];
        if (!retried || check(current).isNotEmpty) {
          flags.add('--append-notes=$rest');
        }
        checks.add(check);
      case 'metadata':
        if (after is! Map<String, Object?>) {
          throw _invalid(
            operation,
            '/change',
            'metadata stays a map, merged one key at a time',
          );
        }
        final before = switch (base['metadata']) {
          final Map<String, Object?> map => map,
          _ => const <String, Object?>{},
        };
        final entries = {...before.keys, ...after.keys}.toList()..sort();
        for (final entry in entries) {
          final merged = named.contains(entry) && after.containsKey(entry);
          if (!merged &&
              before.containsKey(entry) == after.containsKey(entry) &&
              jsonEquals(before[entry], after[entry])) {
            continue;
          }
          _metadataKey(operation, entry);
          if (!after.containsKey(entry)) {
            List<String> check(JsonMap served) => [
              if (served['metadata'] case final Map<String, Object?> map
                  when map.containsKey(entry))
                'metadata.$entry',
            ];
            if (!retried || check(current).isNotEmpty) {
              unsets.add('--unset-metadata=$entry');
            }
            checks.add(check);
          } else {
            final value = bdMetadataValue(operation, entry, after[entry]);
            List<String> check(JsonMap served) => [
              if (!_holds(served['metadata'], entry, value)) 'metadata.$entry',
            ];
            if (!retried || check(current).isNotEmpty) set[entry] = value;
            checks.add(check);
          }
        }
        // bd refuses its file form beside an unset, so a change that sets
        // a key removes the keys it drops on the update after.
        if (set.isNotEmpty) {
          flags.add(bdMetadataFileArgument);
        } else {
          flags.addAll(unsets);
          unsets.clear();
        }
      case 'status':
        if (after is! String || after.isEmpty) {
          throw _invalid(operation, '/change', 'status is a non-empty text');
        }
        final reason = switch (next['close_reason']) {
          final String reason
              when reason.isNotEmpty &&
                  !jsonEquals(base['close_reason'], reason) =>
            reason,
          _ => null,
        };
        final call = switch (after) {
          'closed' when gate => [
            'gate',
            'resolve',
            if (reason != null) '--reason=$reason',
            '--',
            id,
          ],
          'closed' when reason != null => [
            'close',
            '--reason=$reason',
            '--json',
            '--',
            id,
          ],
          _ => ['update', '--status=$after', '--json', '--', id],
        };
        // A retry leaves a status already reached alone, so a close another
        // actor made keeps its reason.
        if (!retried || current['status'] != after) status = call;
        checks.add((served) => [if (served['status'] != after) 'status']);
      case 'close_reason':
        if (next['status'] != 'closed' || base['status'] == 'closed') {
          throw _invalid(
            operation,
            '/change',
            'close_reason is written only by the change that closes the bead',
          );
        }
        if (after is! String || after.isEmpty) {
          throw _invalid(operation, '/change', 'close_reason is a text');
        }
        // bd keeps a gate's reason where its gate verb keeps it, so a gate's
        // close is confirmed by its status alone.
        if (!gate) {
          checks.add(
            (served) => [if (served['close_reason'] != after) 'close_reason'],
          );
        }
      case 'labels':
        // A remove of the whole list, over a read that carries it, drops
        // every label the bead holds.
        final patched = has ? after : const <Object?>[];
        if (patched is! List<Object?> ||
            patched.any(
              (label) =>
                  label is! String || label.isEmpty || label.contains(','),
            )) {
          throw _invalid(
            operation,
            '/change',
            'labels: each label is a non-empty text holding no comma',
          );
        }
        final held = {
          if (base['labels'] case final List<Object?> labels)
            ...labels.whereType<String>(),
        };
        final labels = patched.cast<String>().toSet();
        final removed = held.difference(labels);
        final added = <String>{};
        final expected = <String>{};
        // What a retry's read holds, by which it leaves a label as it is.
        final now = switch (current['labels']) {
          final List<Object?> labels when retried => labels,
          _ => const <Object?>[],
        };
        void add(String label) {
          if (added.add(label) && !now.contains(label)) {
            flags.add('--add-label=$label');
          }
          expected.add(label);
        }

        for (final label in labels.difference(held)) {
          if (!label.startsWith(_provides)) {
            add(label);
            continue;
          }
          final capability = label.substring(_provides.length);
          if (capability.isEmpty) {
            throw _invalid(
              operation,
              '/change',
              'labels: a provides label names its capability after provides:',
            );
          }
          final export = 'export:$capability';
          if (removed.contains(export)) {
            throw _invalid(
              operation,
              '/change',
              'labels: a provides label is shipped from its export label, so '
                  'one change cannot remove $export and add $label',
            );
          }
          final shipped = now.contains(label);
          for (final MapEntry(key: other, value: properties)
              in served.entries) {
            if (!shipped &&
                other != id &&
                properties['labels'] is List<Object?> &&
                (properties['labels']! as List<Object?>).contains(export)) {
              throw _invalid(
                operation,
                '/change',
                'labels: bd ship $capability ships the bead holding $export, '
                    'and $other holds it too',
              );
            }
          }
          if (held.contains(export)) {
            expected.add(export);
          } else {
            add(export);
          }
          if (!shipped) shipCalls.add(['ship', '--json', '--', capability]);
          expected.add(label);
        }
        for (final label in removed) {
          if (!retried || now.contains(label)) {
            flags.add('--remove-label=$label');
          }
        }
        if (expected.isNotEmpty || removed.isNotEmpty) {
          // A read that carries no labels holds no removed label, and
          // confirms no appended one.
          checks.add(
            (served) => [
              if (!switch (served['labels']) {
                final List<Object?> labels =>
                  expected.every(labels.contains) &&
                      !removed.any(labels.contains),
                _ => expected.isEmpty,
              })
                'labels',
            ],
          );
        }
      default:
        throw _invalid(operation, '/change', 'bd has no write verb for $key');
    }
  }
  final calls = [
    if (flags.isNotEmpty) ['update', ...flags, '--json', '--', id],
    if (unsets.isNotEmpty) ['update', ...unsets, '--json', '--', id],
    ?status,
    ...shipCalls,
  ];
  _refuseNul(operation, calls);
  _refuseNulIn(operation, set);
  return (
    calls: calls,
    metadata: set.isEmpty ? null : jsonEncode(set),
    differing: (served) => [for (final check in checks) ...check(served)],
  );
}

/// [properties] with [operation]'s change applied.
///
/// Throws [BdWriteRefused] when the change does not apply to them.
JsonMap _patched(UpdateProperties operation, JsonMap properties) {
  try {
    return applyPatch(properties, operation.change);
  } on PatchFailure catch (failure) {
    throw BdWriteRefused(
      AuthorityProblem(
        'validation-failed',
        title: bdPatchTitle,
        pointer: '${operation.pointer}/change',
        diagnostics: [
          {
            'instanceLocation': failure.instanceLocation,
            'message': failure.message,
          },
        ],
      ),
    );
  }
}

/// The claim of the bead [id] for [actor], or the release of [actor]'s
/// claim, when [operation]'s change holds the pair of either; null when it
/// holds neither.
///
/// [first] is as [planBdUpdate] takes it: a retry's change applies to it,
/// and a retried release makes no call when [current] shows the bead open
/// with no assignee.
///
/// Throws [BdWriteRefused] when the change holds a pair and names any other
/// path, when it is a release and [actor] is empty or [current] shows no
/// assignee and the release has not landed, and when it does not apply to
/// [first], or on a first run to [current].
BdUpdatePlan? _claimOrRelease(
  UpdateProperties operation,
  String id,
  JsonMap current,
  String actor,
  JsonMap? first,
) {
  final last = {
    for (final change in operation.change) change['path']! as String: change,
  };
  bool sets(String path, String value) => switch (last[path]) {
    {'op': 'add' || 'replace', 'value': final Object? to} => to == value,
    _ => false,
  };
  final claims =
      actor.isNotEmpty &&
      sets('/assignee', actor) &&
      sets('/status', 'in_progress');
  final releases =
      last['/assignee']?['op'] == 'remove' && sets('/status', 'open');
  if (!claims && !releases) return null;
  if (last.length > 2) {
    throw _invalid(
      operation,
      '/change',
      'a claim or a release rides alone; write the other changes as a patch '
          'of their own',
    );
  }
  final held = _isHeld(current);
  if (releases && actor.isEmpty) {
    throw _invalid(
      operation,
      '/change',
      'the authority runs bd as no named actor, so it has no claim to give '
          'back',
    );
  }
  final released = first != null && !held && current['status'] == 'open';
  if (releases && !held && !released) {
    throw _invalid(operation, '/change', 'the bead has no assignee to release');
  }
  _patched(operation, first ?? current);
  final calls = [
    if (releases && released)
      ...const <List<String>>[]
    else if (releases)
      ['unclaim', '--if-assignee=$actor', '--json', '--', id]
    else ...[
      if (!held && current['status'] == 'in_progress')
        [
          'update',
          '--status=open',
          '--if-assignee=',
          '--if-status=in_progress',
          '--json',
          '--',
          id,
        ],
      ['update', '--claim', '--json', '--', id],
    ],
  ];
  _refuseNul(operation, calls);
  final status = releases ? 'open' : 'in_progress';
  return (
    calls: calls,
    metadata: null,
    differing: (served) => [
      if (releases ? _isHeld(served) : served['assignee'] != actor) 'assignee',
      if (served['status'] != status) 'status',
    ],
  );
}

/// Whether [properties] show somebody holding the bead: its assignee is a
/// non-empty text.
bool _isHeld(JsonMap properties) => switch (properties['assignee']) {
  final String holder => holder.isNotEmpty,
  _ => false,
};

/// The prefix bd reserves to its ship verb.
const _provides = 'provides:';

/// Whether [change] adds a `provides:` label: an operation other than
/// `remove`, at `/labels` or below it, carries such a label or a list holding
/// one. Planning such a change looks at every bead for another that holds the
/// export label.
bool bdAddsProvides(List<JsonMap> change) => change.any(
  (operation) =>
      operation['op'] != 'remove' &&
      _topToken(operation['path']! as String) == 'labels' &&
      switch (operation['value']) {
        final String label => label.startsWith(_provides),
        final List<Object?> labels => labels.any(
          (label) => label is String && label.startsWith(_provides),
        ),
        _ => false,
      },
);

/// The guarded text update of the bead [id] when [operation]'s change is
/// exactly one `add` or `replace` at each of [bdGuardedTextFields]; null
/// when it names some other set of paths.
///
/// Throws [BdWriteRefused] when it is that change and carries no expected
/// revision, or a value that is not a text.
BdUpdatePlan? _guardedText(UpdateProperties operation, String id) {
  final change = operation.change;
  if (change.length != bdGuardedTextFields.length) return null;
  final written = <String, Object?>{};
  for (final op in change) {
    final key = _topToken(op['path']! as String);
    if (op['path'] != '/$key' ||
        !bdGuardedTextFields.containsKey(key) ||
        written.containsKey(key) ||
        (op['op'] != 'add' && op['op'] != 'replace')) {
      return null;
    }
    written[key] = op['value'];
  }
  if (operation.expectedRevision == null) {
    throw _invalid(
      operation,
      '/change',
      'the whole-text update of description, design and acceptance is made '
          'only at an expected revision',
    );
  }
  final texts = <String, String>{};
  for (final key in bdGuardedTextFields.keys) {
    final value = written[key];
    if (value is! String) {
      throw _invalid(operation, '/change', '$key is a text');
    }
    texts[key] = value;
  }
  final call = [
    'update',
    for (final MapEntry(:key, value: flag) in bdGuardedTextFields.entries)
      '--$flag=${texts[key]}',
    '--json',
    '--',
    id,
  ];
  _refuseNul(operation, [call]);
  return (
    calls: [call],
    metadata: null,
    // A read that does not carry a text field served it empty.
    differing: (served) => [
      for (final MapEntry(:key, value: text) in texts.entries)
        if (switch (served[key]) {
              final String held => held,
              _ => '',
            } !=
            text)
          key,
    ],
  );
}

/// The first token of the JSON Pointer [path], unescaped: the property a
/// change at [path] writes.
String _topToken(String path) {
  final token = path.split('/').elementAtOrNull(1) ?? '';
  return token.replaceAll('~1', '/').replaceAll('~0', '~');
}

/// The metadata key a change at [path] writes alone, unescaped; null when
/// [path] is not one key of the metadata map.
String? _metadataEntry(String path) {
  final tokens = path.split('/');
  if (tokens.length != 3 || tokens[1] != 'metadata') return null;
  return tokens[2].replaceAll('~1', '/').replaceAll('~0', '~');
}

/// The bd calls that create the bead [operation] asks for under the
/// idempotency key [key], when its Type is the bead Type.
///
/// Its external ref is the `external_ref` property when it carries one, and
/// otherwise `bdp:<key>:<operation name>`, the operation's index standing
/// for a name it does not declare. The beads it is blocked by, [bdBlockedBy],
/// ride the one `bd create` as `--deps=blocked-by:<id>,...`, and its
/// read-back holds once the bead lists a dependency of type [bdBlocksType] on
/// each; a create blocked by none is the call it was before blockers were
/// written. [served] holds the served properties of the store's beads by bd
/// id, by which a blocker is resolved.
///
/// An id the operation names, the URL of a bead under the Scope's `beads/`
/// root [beads], rides the create as `--id=<bd id>`; a create that names none
/// is the call it was before ids were given. `--force` is never passed, so
/// bd judges the id's prefix.
///
/// Throws [BdWriteRefused] before any call for an id of more than one
/// segment, one whose bd id begins with `-` or holds white space or a comma,
/// one not spelled as the bead is served, a property a create cannot
/// carry, a [bdBlockedBy] that is not a list of non-empty texts holding no
/// comma, naming no id twice, and a blocker [served] does not hold.
BdCreatePlan planBdCreate(
  CreateBead operation,
  String key, {
  required String beads,
  Map<String, JsonMap> served = const {},
}) {
  final id = _askedId(operation, beads);
  final properties = operation.properties;
  for (final property in properties.keys) {
    if (!bdCreateProperties.contains(property)) {
      throw _invalid(
        operation,
        '/properties/${pointerToken(property)}',
        'a create cannot carry $property',
      );
    }
  }
  String? text(String property, {bool required = false}) {
    final value = properties[property];
    if (value == null && !required && !properties.containsKey(property)) {
      return null;
    }
    if (value is! String || (required && value.isEmpty)) {
      throw _invalid(
        operation,
        '/properties/$property',
        required ? '$property is a non-empty text' : '$property is a text',
      );
    }
    return value;
  }

  final title = text('title', required: true)!;
  final issueType = text('issue_type') ?? 'task';
  final priority = switch (properties['priority']) {
    null when !properties.containsKey('priority') => 2,
    final int priority => priority,
    _ => throw _invalid(
      operation,
      '/properties/priority',
      'priority is an integer',
    ),
  };
  final optional = {
    for (final (property, flag) in const [
      ('description', 'description'),
      ('design', 'design'),
      ('acceptance_criteria', 'acceptance'),
      ('assignee', 'assignee'),
      ('notes', 'notes'),
    ])
      if (text(property) case final value? when value.isNotEmpty)
        property: (flag, value),
  };
  final ref =
      text('external_ref') ?? 'bdp:$key:${operation.name ?? operation.index}';
  if (ref.isEmpty) {
    throw _invalid(
      operation,
      '/properties/external_ref',
      'external_ref is a non-empty text',
    );
  }
  final metadata = switch (properties['metadata']) {
    null when !properties.containsKey('metadata') => const <String, Object?>{},
    final Map<String, Object?> map => map,
    _ => throw _invalid(operation, '/properties/metadata', 'metadata is a map'),
  };
  final merged = <String, Object?>{
    for (final MapEntry(key: entry, :value) in metadata.entries)
      _metadataKey(operation, entry): bdMetadataValue(operation, entry, value),
  };
  final blockedBy = _blockers(operation, served);
  final create = [
    'create',
    if (id != null) '--id=$id',
    '--title=$title',
    '--type=$issueType',
    '--priority=$priority',
    for (final (flag, value) in optional.values) '--$flag=$value',
    if (blockedBy.isNotEmpty)
      '--deps=${[for (final id in blockedBy) 'blocked-by:$id'].join(',')}',
    '--external-ref=$ref',
    '--json',
  ];
  _refuseNul(operation, [create]);
  _refuseNulIn(operation, merged);
  List<String> unblocked(JsonMap served) => [
    for (final blocker in blockedBy)
      if (!_blockedBy(served, blocker)) 'the dependency on $blocker',
  ];
  return (
    ref: ref,
    id: id,
    create: create,
    metadata: merged,
    differing: (served) => [
      if (served['title'] != title) 'title',
      if (served['issue_type'] != issueType) 'issue_type',
      if (!jsonEquals(served['priority'], priority)) 'priority',
      if (served['external_ref'] != ref) 'external_ref',
      for (final MapEntry(key: property, value: (_, value)) in optional.entries)
        if (property == 'notes'
            ? !_holdsNote(served, value)
            : served[property] != value)
          property,
      for (final MapEntry(key: entry, :value) in metadata.entries)
        if (!_holds(served['metadata'], entry, value)) 'metadata.$entry',
      ...unblocked(served),
    ],
    unblocked: unblocked,
  );
}

/// The bd id [operation]'s create asks for, or null when it names none: the
/// one segment of its id under [beads], decoded.
///
/// Throws [BdWriteRefused] for an id of more than one segment, one whose bd
/// id begins with `-` or holds white space or a comma, and one that is not
/// the spelling the bead of that bd id is served under.
String? _askedId(CreateBead operation, String beads) {
  final url = operation.id;
  if (url == null) return null;
  final segment = url.substring(beads.length);
  Never refuse(String why) =>
      throw _invalid(operation, '/id', 'the id $segment $why');
  if (segment.contains('/')) refuse('is more than one segment');
  final String id;
  try {
    id = Uri.decodeComponent(segment);
  } on ArgumentError {
    refuse('is not percent-encoded text');
  } on FormatException {
    refuse('is not percent-encoded text');
  }
  if (id.startsWith('-')) refuse('names a bd id that begins with "-"');
  if (id.contains(',') || id.contains(_whiteSpace)) {
    refuse('names a bd id that holds white space or a comma');
  }
  if (Uri.encodeComponent(id) != segment) {
    refuse(
      'is not how its bead is served, which is ${Uri.encodeComponent(id)}',
    );
  }
  return id;
}

final _whiteSpace = RegExp(r'\s');

/// The bd ids [operation]'s create is blocked by, in its order; none when it
/// carries no [bdBlockedBy].
///
/// Throws [BdWriteRefused] for a value that is not a list of non-empty
/// texts, a text holding a comma, which bd's `--deps` splits on, an id named
/// twice, and an id [served] does not hold.
List<String> _blockers(CreateBead operation, Map<String, JsonMap> served) {
  final value = operation.properties[bdBlockedBy];
  if (value == null && !operation.properties.containsKey(bdBlockedBy)) {
    return const [];
  }
  if (value is! List<Object?> ||
      value.any((id) => id is! String || id.isEmpty || id.contains(','))) {
    throw _invalid(
      operation,
      '/properties/$bdBlockedBy',
      '$bdBlockedBy is a list of bd ids, each a non-empty text holding no '
          'comma',
    );
  }
  final ids = value.cast<String>();
  for (final (index, id) in ids.indexed) {
    if (ids.indexOf(id) != index) {
      throw _invalid(
        operation,
        '/properties/$bdBlockedBy/$index',
        '$bdBlockedBy names $id twice',
      );
    }
    if (!served.containsKey(id)) {
      final message = 'bd serves no bead $id for the create to be blocked by';
      throw BdWriteRefused(
        AuthorityProblem(
          'validation-failed',
          title: bdNoBlockerTitle,
          detail: message,
          pointer: '${operation.pointer}/properties/$bdBlockedBy/$index',
          diagnostics: [
            {'message': message},
          ],
        ),
      );
    }
  }
  return List.unmodifiable(ids);
}

/// Whether [served], a bead's served properties, lists a dependency of type
/// [bdBlocksType] on [blocker].
bool _blockedBy(JsonMap served, String blocker) =>
    switch (served['dependencies']) {
      final List<Object?> dependencies => dependencies.any(
        (dependency) =>
            dependency is Map<String, Object?> &&
            dependency['depends_on_id'] == blocker &&
            dependency['type'] == bdBlocksType,
      ),
      _ => false,
    };

/// The bd call that creates the gate [operation] asks for, when its Type is
/// the bead Type and its `issue_type` is `gate`: `bd gate create` blocking
/// the bead `blocks`, for `reason`, under the key `await_id`.
///
/// Its read-back holds once the gate is served as a gate under that key,
/// with a description ending in its reason, and the bead it blocks lists a
/// dependency on it. Throws [BdWriteRefused] before any call for a supplied
/// id, a property a gate's create cannot carry, and a missing or empty one.
BdGateCreatePlan planBdGateCreate(CreateBead operation) {
  if (operation.id != null) throw _suppliedId(operation);
  final properties = operation.properties;
  for (final property in properties.keys) {
    if (!bdGateCreateProperties.contains(property)) {
      throw _invalid(
        operation,
        '/properties/${pointerToken(property)}',
        "a gate's create cannot carry $property",
      );
    }
  }
  String text(String property) => switch (properties[property]) {
    final String value when value.isNotEmpty => value,
    _ => throw _invalid(
      operation,
      '/properties/$property',
      "a gate's create carries $property, a non-empty text",
    ),
  };
  final key = text('await_id');
  final blocks = text('blocks');
  final reason = text('reason');
  final create = [
    'gate',
    'create',
    '--blocks=$blocks',
    '--type=human',
    '--reason=$reason',
    '--await-id=$key',
    '--json',
  ];
  _refuseNul(operation, [create]);
  return (
    key: key,
    blocks: blocks,
    create: create,
    differing: (id, served) => [
      ...switch (served[id]) {
        null => const ['the gate itself'],
        final gate => [
          if (gate['issue_type'] != 'gate') 'issue_type',
          if (gate['await_id'] != key) 'await_id',
          if (!switch (gate['description']) {
            final String description => description.endsWith(
              '$bdGateReasonLead$reason',
            ),
            _ => false,
          })
            'reason',
        ],
      },
      if (!switch (served[blocks]?['dependencies']) {
        final List<Object?> dependencies => dependencies.any(
          (dependency) =>
              dependency is Map<String, Object?> &&
              dependency['depends_on_id'] == id,
        ),
        _ => false,
      })
        'dependencies of $blocks',
    ],
  );
}

/// The value the metadata file holds at [key] for [value]: any JSON value
/// but null, as it is, a map or a list held as that object.
///
/// bd's argument form, which other actors still write through, reads a text
/// that spells a number, boolean or null as that value, so such a text is
/// refused. A null is refused too: bd would hold it and keep the key, which
/// no reader tells apart from a key a remove dropped.
Object bdMetadataValue(Operation operation, String key, Object? value) {
  switch (value) {
    case null:
      throw _invalid(
        operation,
        '/change',
        'metadata $key is null; a remove drops the key',
      );
    case final String text:
      final Object? read;
      try {
        read = jsonDecode(text);
      } on FormatException {
        return text;
      }
      if (read == null || read is num || read is bool) {
        throw _invalid(
          operation,
          '/change',
          'metadata $key is a text bd would read as $read',
        );
      }
      return text;
    case num() || bool() || Map<String, Object?>() || List<Object?>():
      return value;
    default:
      throw _invalid(operation, '/change', 'metadata $key is not a JSON value');
  }
}

String _metadataKey(Operation operation, String key) {
  if (key.isEmpty || key.contains('=')) {
    throw _invalid(
      operation,
      '/change',
      'metadata key "$key" is empty or holds "="',
    );
  }
  return key;
}

String _scalar(Operation operation, String key, Object? value) =>
    switch ((key, value)) {
      ('priority', final int priority) => '$priority',
      ('priority', _) => throw _invalid(
        operation,
        '/change',
        'priority is an integer',
      ),
      (_, final String text) when text.isNotEmpty => text,
      _ => throw _invalid(operation, '/change', '$key is a non-empty text'),
    };

bool _holdsNote(JsonMap served, String note) => switch (served['notes']) {
  final String notes => notes.contains(note),
  _ => false,
};

/// Whether [served] holds [note] appended to [before]: in what follows
/// [before] when its notes begin with it, and anywhere in them otherwise.
bool _appended(JsonMap served, String before, String note) =>
    switch (served['notes']) {
      final String notes =>
        (notes.startsWith(before) ? notes.substring(before.length) : notes)
            .contains(note),
      _ => false,
    };

bool _holds(Object? metadata, String key, Object? written) =>
    metadata is Map<String, Object?> &&
    metadata.containsKey(key) &&
    jsonEquals(metadata[key], written);

void _refuseNul(Operation operation, List<List<String>> calls) {
  for (final call in calls) {
    for (final argument in call) {
      if (argument.contains('\u0000')) {
        throw _invalid(operation, '', 'bd takes no argument holding NUL');
      }
    }
  }
}

/// Refuses [value], the metadata a write sets, when a key or a text anywhere
/// in it holds NUL, which bd cannot store.
void _refuseNulIn(Operation operation, Object? value) {
  switch (value) {
    case final String text when text.contains('\u0000'):
      throw _invalid(operation, '', 'bd takes no text holding NUL');
    case final Map<String, Object?> map:
      for (final MapEntry(:key, value: inner) in map.entries) {
        _refuseNulIn(operation, key);
        _refuseNulIn(operation, inner);
      }
    case final List<Object?> list:
      for (final inner in list) {
        _refuseNulIn(operation, inner);
      }
  }
}

BdWriteRefused _suppliedId(Operation operation) => BdWriteRefused(
  AuthorityProblem(
    'validation-failed',
    title: bdSuppliedIdTitle,
    pointer: '${operation.pointer}/id',
    diagnostics: [
      {
        'message':
            "bd allocates every gate's id, so a gate's create supplies none",
      },
    ],
  ),
);

BdWriteRefused _invalid(Operation operation, String member, String message) =>
    BdWriteRefused(
      AuthorityProblem(
        'validation-failed',
        title: bdNoWriteTitle,
        detail: message,
        pointer: '${operation.pointer}$member',
        diagnostics: [
          {'message': message},
        ],
      ),
    );
