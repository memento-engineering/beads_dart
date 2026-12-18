import 'dart:convert';

import 'exceptions.dart';
import 'model.dart';

// The gc command lines both transports share, and how gc's answers and
// failures are read. The command lines are the bash seat's at 9222c74:
// bead_json, set_meta, close_pass, close_fail and mail_human
// (assets/scripts/lib/common.sh), the release and the hook claims
// (assets/scripts/judge.sh), the root list (assets/scripts/lib/telemetry.sh),
// the search (assets/scripts/ops/anchors.sh) and the convoy read
// (assets/scripts/ops/prepare.sh). The reads of a run's beads are not the
// bash seat's: since gc_client 0.6.0, listByRoot's membership reads merge
// `gc bd dep list` and `gc ready`, which read every store of a split city,
// where the root list reads the work store only; since 0.7.0 a sixth read,
// one `gc bd show` over every bead they hold, gives each listed bead whole,
// dated. The failure rule is gc's own, read from
// gascity at 4f698fe2 (cmd/gc/cmd_bd.go, cmd/gc/bd_env.go).

/// `gc bd show <id> --json`
List<String> showArgs(String id) => ['bd', 'show', id, '--json'];

/// `gc bd show <id>... --json`, naming every id of [ids] in its order: the
/// read after `GcClient.listByRoot`'s membership reads that gives each bead
/// of the run whole.
List<String> showRunArgs(List<String> ids) => ['bd', 'show', ...ids, '--json'];

/// `gc bd update <id> --set-metadata <key>=<value> ...`, one flag per entry
/// in the order of [metadata]; an [ArgumentError] when [metadata] is empty or
/// a key is empty or holds a `=`.
List<String> metadataArgs(String id, Map<String, String> metadata) {
  if (metadata.isEmpty) {
    throw ArgumentError.value(metadata, 'metadata', 'sets no key');
  }
  for (final key in metadata.keys) {
    if (key.isEmpty || key.contains('=')) {
      throw ArgumentError.value(key, 'metadata', 'is not a metadata key');
    }
  }
  return [
    'bd',
    'update',
    id,
    for (final MapEntry(:key, :value) in metadata.entries) ...[
      '--set-metadata',
      '$key=$value',
    ],
  ];
}

/// The most bytes [patchArgs] puts in its `--metadata` argument. An
/// argument goes to `gc` on its command line, which the system bounds
/// (`ARG_MAX`, 1 MiB on macOS, with the environment); this keeps a patch
/// well inside that bound and still holds a findings ledger at its 512 KiB
/// ceiling beside the other keys of one write.
const patchMetadataLimit = 768 * 1024;

/// `gc bd update <id> --metadata <json> --acceptance <text>`, then
/// `--add-label <label>` for each label of [addLabels] and
/// `--remove-label <label>` for each of [removeLabels], each in its order:
/// [metadata] as one JSON object, left out when empty, and [acceptance] as
/// the bead's whole acceptance criteria, left out when null.
///
/// The metadata rides as an argument because `gc bd` refuses bd's file form
/// (`@file`): gc validates the JSON before the write and cannot read a file
/// to do so.
///
/// An [ArgumentError] when the patch changes nothing; [acceptance] is empty
/// (gc reads an empty flag as no change); a key is empty; a
/// value is null (bd would keep the key) or not a JSON value; the metadata's
/// JSON text takes more than [patchMetadataLimit] bytes; a label is empty or
/// holds a comma, a double quote or a line break (gc reads a label flag as a
/// comma-separated list); or a label is both added and removed.
List<String> patchArgs(
  String id, {
  Map<String, Object?> metadata = const {},
  Set<String> addLabels = const {},
  Set<String> removeLabels = const {},
  String? acceptance,
}) {
  if (metadata.isEmpty &&
      addLabels.isEmpty &&
      removeLabels.isEmpty &&
      acceptance == null) {
    throw ArgumentError('the patch changes nothing');
  }
  if (acceptance != null && acceptance.isEmpty) {
    throw ArgumentError.value(
      acceptance,
      'acceptance',
      'is empty, which gc would read as no change',
    );
  }
  final json = _metadataJson(metadata);
  _checkLabels([...addLabels, ...removeLabels]);
  final both = addLabels.intersection(removeLabels);
  if (both.isNotEmpty) {
    throw ArgumentError.value(
      both.join(', '),
      'labels',
      'are both added and removed',
    );
  }
  return [
    'bd',
    'update',
    id,
    if (json != null) ...['--metadata', json],
    if (acceptance != null) ...['--acceptance', acceptance],
    for (final label in addLabels) ...['--add-label', label],
    for (final label in removeLabels) ...['--remove-label', label],
  ];
}

/// [metadata] as the JSON text a `--metadata` argument carries; null when it
/// is empty. An [ArgumentError] when a key is empty, a value is null or not a
/// JSON value, or the text takes more than [patchMetadataLimit] bytes.
String? _metadataJson(Map<String, Object?> metadata) {
  for (final MapEntry(:key, :value) in metadata.entries) {
    if (key.isEmpty) {
      throw ArgumentError.value(key, 'metadata', 'is not a metadata key');
    }
    if (value == null) {
      throw ArgumentError.value(
        value,
        'metadata',
        'sets $key to null, which bd would keep as a key',
      );
    }
    if (!_isJson(value)) {
      throw ArgumentError.value(
        value,
        'metadata',
        'sets $key to no JSON value',
      );
    }
  }
  if (metadata.isEmpty) return null;
  final json = jsonEncode(metadata);
  final bytes = utf8.encode(json).length;
  if (bytes > patchMetadataLimit) {
    throw ArgumentError.value(
      '$bytes bytes',
      'metadata',
      'takes more than $patchMetadataLimit bytes as JSON',
    );
  }
  return json;
}

/// An [ArgumentError] when a label of [labels] is empty or holds a comma, a
/// double quote or a line break: gc reads a label flag as a comma-separated
/// list.
void _checkLabels(Iterable<String> labels) {
  for (final label in labels) {
    if (label.isEmpty || label.contains(RegExp('[,"\\r\\n]'))) {
      throw ArgumentError.value(
        label,
        'labels',
        'is not a label gc reads whole',
      );
    }
  }
}

/// `gc bd create --title <title> --type <type> --priority <priority>`, then
/// `--description <text>` and `--acceptance <text>` when given,
/// `--metadata <json>` when [metadata] is not empty, `--labels <label>` for
/// each of [labels], `--external-ref <ref>` when given,
/// `--deps blocked-by:<id>,...` naming each of [dependsOn] in its order, and
/// `--json` last.
///
/// An [ArgumentError] when [title] or [type] is empty or [title] holds a
/// line break; [priority] is not 0 to 4; [description], [acceptance] or
/// [externalRef] is given empty; the metadata or a label breaks a rule of
/// [patchArgs]; or an id of [dependsOn] is empty or holds a comma.
List<String> createArgs({
  required String title,
  required String type,
  required int priority,
  String? description,
  String? acceptance,
  Map<String, Object?> metadata = const {},
  Set<String> labels = const {},
  String? externalRef,
  List<String> dependsOn = const [],
}) {
  if (title.trim().isEmpty || title.contains(RegExp('[\\r\\n]'))) {
    throw ArgumentError.value(title, 'title', 'is empty or not one line');
  }
  if (type.trim().isEmpty) {
    throw ArgumentError.value(type, 'type', 'is empty');
  }
  if (priority < 0 || priority > 4) {
    throw ArgumentError.value(priority, 'priority', 'is not 0 to 4');
  }
  for (final (name, value) in [
    ('description', description),
    ('acceptance', acceptance),
    ('externalRef', externalRef),
  ]) {
    if (value != null && value.isEmpty) {
      throw ArgumentError.value(value, name, 'is given empty');
    }
  }
  final json = _metadataJson(metadata);
  _checkLabels(labels);
  for (final id in dependsOn) {
    if (id.isEmpty || id.contains(RegExp('[,\\s]'))) {
      throw ArgumentError.value(id, 'dependsOn', 'is not a bead id');
    }
  }
  return [
    'bd',
    'create',
    '--title',
    title,
    '--type',
    type,
    '--priority',
    '$priority',
    if (description != null) ...['--description', description],
    if (acceptance != null) ...['--acceptance', acceptance],
    if (json != null) ...['--metadata', json],
    for (final label in labels) ...['--labels', label],
    if (externalRef != null) ...['--external-ref', externalRef],
    if (dependsOn.isNotEmpty) ...[
      '--deps',
      [for (final id in dependsOn) 'blocked-by:$id'].join(','),
    ],
    '--json',
  ];
}

/// The id of the bead `gc bd create --json` printed for call [args]: the
/// `id` of the object, or of the first element of an array; a
/// [GcTransportException] when there is none.
String readCreatedId(List<String> args, String stdout) {
  final json = decodeJson(stdout);
  final first = json is List<Object?> && json.isNotEmpty ? json.first : json;
  final id = first is Map<String, Object?> ? first['id'] : null;
  return id is String && id.isNotEmpty
      ? id
      : throw unexpectedOutput(args, stdout);
}

/// Whether [value] is a JSON value: a string, a boolean, null, a whole or a
/// finite number, or a list or a string-keyed map of JSON values.
bool _isJson(Object? value) => switch (value) {
  null || String() || bool() || int() => true,
  double() => value.isFinite,
  List<Object?>() => value.every(_isJson),
  Map<Object?, Object?>() =>
    value.keys.every((key) => key is String) && value.values.every(_isJson),
  _ => false,
};

/// `gc bd update <id> --append-notes <text>`
List<String> notesArgs(String id, String text) => [
  'bd',
  'update',
  id,
  '--append-notes',
  text,
];

/// `gc bd update <id> --set-metadata gc.outcome=pass --status closed`, or for
/// a [Failed] outcome `gc.outcome=fail`, `gc.failure_class=<class>` and
/// `gc.failure_reason=<reason>` before `--status closed`, the reason as
/// [failureReason] writes it.
List<String> closeArgs(String id, Outcome outcome) => [
  'bd',
  'update',
  id,
  ...switch (outcome) {
    Passed() => ['--set-metadata', 'gc.outcome=pass'],
    Failed(:final failureClass, :final reason) => [
      '--set-metadata',
      'gc.outcome=fail',
      '--set-metadata',
      'gc.failure_class=${failureClass.name}',
      '--set-metadata',
      'gc.failure_reason=${failureReason(reason)}',
    ],
  },
  '--status',
  'closed',
];

/// `gc bd update <id> --status <status> --assignee '' --force`
List<String> releaseArgs(String id, String status) => [
  'bd',
  'update',
  id,
  '--status',
  status,
  '--assignee',
  '',
  '--force',
];

/// `gc convoy status <id> --json`
List<String> convoyArgs(String id) => ['convoy', 'status', id, '--json'];

/// `gc mail send <to> -s <subject> -m <body>`
List<String> mailArgs(String to, String subject, String body) => [
  'mail',
  'send',
  to,
  '-s',
  subject,
  '-m',
  body,
];

/// `gc hook --claim --json`, or `gc hook --claim --drain-ack --json`
List<String> hookArgs({required bool drainAck}) => [
  'hook',
  '--claim',
  if (drainAck) '--drain-ack',
  '--json',
];

/// `gc bd dep list <root> --direction=up --json`: the beads that depend on
/// [rootId], each row carrying its edge's `dependency_type`. The first of the
/// membership reads `GcClient.listByRoot` makes.
List<String> dependentsArgs(String rootId) => [
  'bd',
  'dep',
  'list',
  rootId,
  '--direction=up',
  '--json',
];

/// The statuses `gc ready --status` selects, in the order
/// `GcClient.listByRoot` reads them. gc refuses `deferred` there.
const readyStatuses = ['open', 'in_progress', 'blocked', 'closed'];

/// `gc ready --status <status> --include-ephemeral`, then
/// `--metadata-field gc.root_bead_id=<root> --json`: the beads in [status]
/// whose `gc.root_bead_id` is [rootId], read across every store of the city.
List<String> readyArgs(String rootId, String status) => [
  'ready',
  '--status',
  status,
  '--include-ephemeral',
  '--metadata-field',
  'gc.root_bead_id=$rootId',
  '--json',
];

/// `gc bd list --all --metadata-field gc.root_bead_id=<root>`, then
/// `--limit 0 --brief --skip-labels --flat --json`: the root list the bash
/// seat ran, and `GcClient.listByRoot`'s one read before gc_client 0.6.0.
/// `FakeGcClient` still names a failed `listByRoot` by it.
List<String> listArgs(String rootId) => [
  'bd',
  'list',
  '--all',
  '--metadata-field',
  'gc.root_bead_id=$rootId',
  '--limit',
  '0',
  '--brief',
  '--skip-labels',
  '--flat',
  '--json',
];

/// `gc bd search <query> --json --limit <limit>`
List<String> searchArgs(String query, int limit) => [
  'bd',
  'search',
  query,
  '--json',
  '--limit',
  '$limit',
];

/// A failure reason as `close_fail` writes it: each newline a space, cut to
/// its first 400 characters.
String failureReason(String reason) {
  final flat = reason.replaceAll('\n', ' ');
  return flat.runes.length <= 400
      ? flat
      : String.fromCharCodes(flat.runes.take(400));
}

/// The words a message names gc call [args] by: `gc` and the arguments
/// before the first flag, as in `gc bd show bead-1` or `gc hook`.
String gcWords(List<String> args) =>
    ['gc', ...args.takeWhile((arg) => !arg.startsWith('-'))].join(' ');

final _banner = RegExp(r'^gc (bd|ready|convoy|mail):');

/// [stderr] without gc's informational banners, as judge.sh reads an op's
/// stderr: every line that starts `gc bd:`, `gc ready:`, `gc convoy:` or
/// `gc mail:` is dropped, and the last 400 characters of the rest are kept,
/// trimmed.
String withoutBanners(String stderr) {
  final kept = stderr
      .split('\n')
      .where((line) => !_banner.hasMatch(line))
      .join('\n')
      .trim();
  final runes = kept.runes.toList();
  return runes.length <= 400
      ? kept
      : String.fromCharCodes(runes.sublist(runes.length - 400));
}

/// The exit status `gc bd` gives when its managed Dolt server was unreachable
/// and a write was dropped (`bdSilentFallbackExitCode`).
const unreachableExit = 4;

/// What gc itself reads, in any case, as a bd transport failure
/// (`bdTransportRetryableError`).
const transportMarkers = [
  'server unreachable',
  'dial tcp',
  'connection refused',
  'broken pipe',
  'unexpected eof',
  'bad connection',
  'use of closed network connection',
  'auto-importing',
  'into empty database',
];

/// The failure of gc call [args], which exited [exitCode], not 0, with
/// [stderr]: a [GcTransportException] when gc was killed by a signal (a
/// negative [exitCode]), exited [unreachableExit], or [stderr] holds one of
/// [transportMarkers]; a [GcRefusal] otherwise. Its message is
/// `<gcWords> exited <exitCode>`, then `: ` and [stderr] [withoutBanners]
/// when that is not empty, and it keeps [stderr] itself as its `stderr`.
GcException gcFailure(List<String> args, int exitCode, String stderr) {
  final said = withoutBanners(stderr);
  final message =
      '${gcWords(args)} exited $exitCode${said.isEmpty ? '' : ': $said'}';
  final lower = stderr.toLowerCase();
  if (exitCode < 0 ||
      exitCode == unreachableExit ||
      transportMarkers.any(lower.contains)) {
    return GcTransportException(message, exitCode: exitCode, stderr: stderr);
  }
  return GcRefusal(message, exitCode: exitCode, stderr: stderr);
}

/// The failure of gc call [args], which exited 0 and printed [stdout] that
/// is not the answer it asked for: `<gcWords> printed unexpected output:`
/// and [stdout], trimmed and cut to 200 characters, or `(empty)`.
GcTransportException unexpectedOutput(List<String> args, String stdout) {
  final out = stdout.trim();
  final shown = out.isEmpty
      ? '(empty)'
      : out.runes.length <= 200
      ? out
      : '${String.fromCharCodes(out.runes.take(200))}...';
  return GcTransportException(
    '${gcWords(args)} printed unexpected output: $shown',
    exitCode: 0,
  );
}

/// [stdout] decoded as JSON, or null when it is not JSON.
Object? decodeJson(String stdout) {
  try {
    return jsonDecode(stdout);
  } on FormatException {
    return null;
  }
}

/// The bead `gc bd show --json` printed for call [args]: the first element of
/// its array, or the object itself; a [GcTransportException] when there is
/// none.
Bead readBead(List<String> args, String stdout) {
  final json = decodeJson(stdout);
  final first = json is List<Object?> && json.isNotEmpty ? json.first : json;
  return Bead.fromJson(first) ?? (throw unexpectedOutput(args, stdout));
}

/// The beads of a `gc bd list --json` answer (its `issues`) or of a
/// `gc bd search --json` answer (an array) for call [args]; a
/// [GcTransportException] when [stdout] is neither or an item is no bead.
List<Bead> readBeads(List<String> args, String stdout) {
  final json = decodeJson(stdout);
  final items = json is Map<String, Object?>
      ? json['issues'] ?? const <Object?>[]
      : json;
  if (items is! List<Object?>) throw unexpectedOutput(args, stdout);
  return [
    for (final item in items)
      Bead.fromJson(item) ?? (throw unexpectedOutput(args, stdout)),
  ];
}

/// The rows of one membership read `GcClient.listByRoot` makes, for call
/// [args], each a
/// bead object: [stdout] must be JSON null (no rows), a JSON array, or an
/// object whose `issues` is an array. Anything else, including empty
/// [stdout], text that is not JSON, `{}` and `{"issues":null}`, and an item
/// that is no bead, is a [GcTransportException], so a read gc could not
/// answer never lists as an empty run. [stdout] is read with [jsonDecode]
/// itself, never [decodeJson], which reads text that is not JSON as null.
List<Map<String, Object?>> readRunRows(List<String> args, String stdout) {
  final Object? json;
  try {
    json = jsonDecode(stdout);
  } on FormatException {
    throw unexpectedOutput(args, stdout);
  }
  final items = switch (json) {
    null => const <Object?>[],
    final List<Object?> items => items,
    {'issues': final List<Object?> items} => items,
    _ => throw unexpectedOutput(args, stdout),
  };
  return [
    for (final item in items)
      item is Map<String, Object?> && Bead.fromJson(item) != null
          ? item
          : throw unexpectedOutput(args, stdout),
  ];
}

/// The beads of run [rootId] from the rows of its reads: the rows of
/// `gc bd dep list` ([dependents]) whose `dependency_type` is `tracks` and
/// whose `gc.root_bead_id` is [rootId], then the rows of each `gc ready` read
/// ([ready], in [readyStatuses] order), the union by id without the root
/// itself. A bead that tracks the root without naming it as its run's root,
/// such as a convoy holding the root, is no step of the run. A bead read
/// twice keeps its first row. The union decides which beads the run holds
/// and their order; [readShownBeads] gives each its fields.
List<Bead> runBeads(
  String rootId,
  List<Map<String, Object?>> dependents,
  List<List<Map<String, Object?>>> ready,
) {
  final beads = <String, Bead>{};
  for (final row in [
    for (final row in dependents)
      if (row case {
        'dependency_type': 'tracks',
        'metadata': {'gc.root_bead_id': final String root},
      } when root == rootId)
        row,
    for (final rows in ready) ...rows,
  ]) {
    final bead = Bead.fromJson(row)!;
    if (bead.id != rootId) beads.putIfAbsent(bead.id, () => bead);
  }
  return [...beads.values];
}

/// The beads [ids] as `gc bd show <id>... --json` (call [args]) printed them
/// in [stdout], in [ids] order, whatever order gc printed them in. A row for
/// an id [ids] does not hold is left out, and a second row for an id is
/// ignored.
///
/// [stdout] is read with [jsonDecode] itself and must be a JSON array whose
/// every item is a bead row; anything else, null, `{}` and empty [stdout]
/// included, is [unexpectedOutput]. Then a [GcTransportException] of exit
/// code 0 when an id of [ids] has no row
/// (`gc bd show printed no row for <id>, <id>`), and then when the row of an
/// id of [ids] has status `closed` and no `closed_at`, or an empty one
/// (`gc bd show printed no closed_at for closed <id>, <id>`), each naming
/// the ids at fault in [ids] order. A bead gc could not date is never listed
/// undated.
List<Bead> readShownBeads(List<String> args, List<String> ids, String stdout) {
  final Object? json;
  try {
    json = jsonDecode(stdout);
  } on FormatException {
    throw unexpectedOutput(args, stdout);
  }
  if (json is! List<Object?>) throw unexpectedOutput(args, stdout);
  final rows = <String, Bead>{};
  for (final item in json) {
    final bead = item is Map<String, Object?> ? Bead.fromJson(item) : null;
    if (bead == null) throw unexpectedOutput(args, stdout);
    rows.putIfAbsent(bead.id, () => bead);
  }
  final missing = [
    for (final id in ids)
      if (!rows.containsKey(id)) id,
  ];
  if (missing.isNotEmpty) {
    throw GcTransportException(
      'gc bd show printed no row for ${missing.join(', ')}',
      exitCode: 0,
    );
  }
  final undated = [
    for (final id in ids)
      if (rows[id]! case Bead(
        status: 'closed',
        :final closedAt,
      ) when closedAt == null || closedAt.isEmpty)
        id,
  ];
  if (undated.isNotEmpty) {
    throw GcTransportException(
      'gc bd show printed no closed_at for closed ${undated.join(', ')}',
      exitCode: 0,
    );
  }
  return [for (final id in ids) rows[id]!];
}

/// The convoy `gc convoy status --json` printed for call [args]; a
/// [GcTransportException] when [stdout] is not one.
Convoy readConvoy(String convoyId, List<String> args, String stdout) =>
    Convoy.fromJson(convoyId, decodeJson(stdout)) ??
    (throw unexpectedOutput(args, stdout));
