// A bd that answers from memory, for tests that need no bd on the PATH. It
// keeps rows as `bd list --json` prints them, answers the verbs the bd
// authority calls, its gate, ship and lease verbs among them, the way bd 1.3
// prints them, and records every call. With [FakeBd.journal] on it keeps bd's
// events journal as bd 1.3.4 does: a row a test edits through `row` journals
// nothing, as a `bd sql` write would not.
import 'dart:convert';
import 'dart:io';

import 'package:bdp/bd.dart';

typedef Row = Map<String, Object?>;

/// A scripted bd over an in-memory store.
final class FakeBd implements BdCli {
  /// A bd that writes as [actor].
  FakeBd({this.actor = 'bdp-test'});

  @override
  final String actor;

  /// The rows `bd list --json` prints, in id order.
  final List<Row> rows = [];

  /// What `bd config list --json` prints.
  Map<String, Object?> config = {'issue_prefix': 't'};

  /// The line `bd version` prints.
  String versionLine = 'bd version 1.3.2 (fake)';

  /// Every call's arguments, in order.
  final List<List<String>> calls = [];

  /// Every metadata file a `bd update --metadata=@<file>` read, its path and
  /// the JSON it held, in order.
  final List<({String path, Object? metadata})> metadataFiles = [];

  /// Keeps a recorded call back until the future it answers completes; null
  /// keeps none.
  Future<void>? Function(List<String> arguments)? hold;

  /// Answers a call before the store does; null passes it on.
  BdOutput? Function(List<String> arguments)? intercept;

  /// Asked once the store has done a call: a failure it answers is thrown in
  /// place of the answer, as for a call bd committed and did not report.
  BdFailure? Function(List<String> arguments)? lose;

  /// The ids of the beads whose claim's lease has lapsed, whatever grace a
  /// `bd reclaim` asks for.
  final Set<String> lapsed = {};

  var _next = 0;

  /// Whether the events journal is on: `bd config get events-journal`
  /// answers it, and while it holds every mutation the fake makes appends
  /// one record to [events].
  bool journal = false;

  /// The journal's retained records, each `{seq, ts, op, issue_id}`, in seq
  /// order.
  final List<Row> events = [];

  var _seq = 0;
  var _floor = 1;
  var _stamp = 0;

  /// The calls that write: every one but `list`, `config`, `events` and
  /// `version`.
  List<List<String>> get writes => [
    for (final call in calls)
      if (!const {'list', 'config', 'events', 'version'}.contains(call.first))
        call,
  ];

  /// The text of the `--id=` of every narrow `list` call, in order.
  List<String> get narrow => [
    for (final call in calls)
      if (call.first == 'list') ?_flags(call, 'id').lastOrNull,
  ];

  /// The `bd events tail` calls made so far.
  int get tails => calls.where((call) => call.first == 'events').length;

  /// The whole reads taken so far: each one's `bd list`.
  int get lists =>
      calls.where((call) => call.join(' ') == bdListArguments.join(' ')).length;

  /// Drops the journal's records below [floor], as a prune would.
  void pruneBelow(int floor) {
    events.removeWhere((event) => (event['seq']! as int) < floor);
    _floor = floor;
  }

  /// Clears the journal and counts its seq from 1 again, as another replica
  /// would.
  void restartJournal() {
    events.clear();
    _seq = 0;
    _floor = 1;
  }

  /// Journals [op] of [id] while [journal] holds.
  void _journal(String op, String id) {
    if (!journal) return;
    events.add({
      'seq': ++_seq,
      'ts': DateTime.utc(
        2026,
        10,
        27,
      ).add(Duration(seconds: ++_stamp)).toIso8601String(),
      'op': op,
      'issue_id': id,
    });
  }

  /// Removes the bead [id] as another actor would.
  void remove(String id) {
    rows.removeWhere((row) => row['id'] == id);
    _journal('delete', id);
  }

  /// Adds a bead as another actor would, answering its row.
  Row add(String id, {String title = 'A bead', Map<String, Object?>? also}) {
    final row = <String, Object?>{
      'id': id,
      'title': title,
      'status': 'open',
      'priority': 2,
      'issue_type': 'task',
      'updated_at': '2026-10-26T12:00:00Z',
      'dependency_count': 0,
      ...?also,
    };
    rows
      ..add(row)
      ..sort((a, b) => (a['id']! as String).compareTo(b['id']! as String));
    _journal('create', id);
    return row;
  }

  /// The row of [id].
  Row row(String id) => rows.singleWhere((row) => row['id'] == id);

  @override
  Future<BdOutput> run(List<String> arguments) async {
    for (final argument in arguments) {
      if (argument.contains('\u0000')) {
        throw ArgumentError.value(arguments, 'arguments', 'holds NUL');
      }
    }
    calls.add(List.of(arguments));
    if (hold?.call(arguments) case final held?) await held;
    if (intercept?.call(arguments) case final answer?) return answer;
    final done = _do(arguments);
    if (lose?.call(arguments) case final lost?) throw lost;
    return done;
  }

  BdOutput _do(List<String> arguments) {
    return switch (arguments.first) {
      'version' => BdOutput(exitCode: 0, stdout: '$versionLine\n'),
      'config' => _config(arguments),
      'events' => _events(arguments),
      'list' => _list(arguments),
      'create' => _create(arguments),
      'update' => _update(arguments),
      'unclaim' => _unclaim(arguments),
      'heartbeat' => _heartbeat(arguments),
      'reclaim' => _reclaim(arguments),
      'close' => _close(arguments),
      'gate' => _gate(arguments),
      'ship' => _ship(arguments),
      _ => _error('unknown command "${arguments.first}"'),
    };
  }

  /// `bd ship`: labels the closed bead holding `export:<cap>` with
  /// `provides:<cap>`, an open one only under `--force`.
  BdOutput _ship(List<String> arguments) {
    final capability = _subject(arguments);
    final holder = rows
        .where(
          (row) => [
            ...?row['labels'] as List<Object?>?,
          ].contains('export:$capability'),
        )
        .firstOrNull;
    if (holder == null) {
      return _error('no issue found with export:$capability label');
    }
    if (holder['status'] != 'closed' && !arguments.contains('--force')) {
      return _error(
        'issue ${holder['id']} is not closed (status: ${holder['status']})',
      );
    }
    _addLabel(holder, 'provides:$capability');
    return _ok({
      'status': 'shipped',
      'capability': capability,
      'issue_id': holder['id'],
    });
  }

  void _addLabel(Row row, String label) {
    final labels = [...?row['labels'] as List<Object?>?];
    if (!labels.contains(label)) labels.add(label);
    row['labels'] = labels;
    _touch(row);
  }

  /// `bd config get events-journal --json` as bd 1.3.4 prints it, the value
  /// as text; every other `config` call prints [config].
  BdOutput _config(List<String> arguments) {
    if (arguments.elementAtOrNull(1) == 'get' &&
        arguments.elementAtOrNull(2) == 'events-journal') {
      return BdOutput(
        exitCode: 0,
        stdout:
            '${const JsonEncoder.withIndent('  ').convert({'key': 'events-journal', 'location': 'config.yaml', 'schema_version': 1, 'value': '$journal'})}\n',
      );
    }
    return _ok(config);
  }

  /// `bd events tail --since=<n> --json`: the retained records past n, one
  /// JSON object per line; below the retained window, bd 1.3.4's refusal.
  BdOutput _events(List<String> arguments) {
    final since = _flag(arguments, 'since');
    if (arguments.elementAtOrNull(1) != 'tail' || since == null) {
      return _error('unknown events command');
    }
    final after = int.parse(since);
    if (after < _floor - 1) {
      return BdOutput(
        exitCode: 1,
        stdout:
            '${const JsonEncoder.withIndent('  ').convert({'code': 'events_journal_truncated', 'error': 'events journal truncated: checkpoint $after is below the retained window [$_floor..$_seq]', 'floor': _floor, 'head': _seq, 'schema_version': 1, 'since': after})}\n',
      );
    }
    return BdOutput(
      exitCode: 0,
      stdout: [
        for (final event in events)
          if ((event['seq']! as int) > after) '${jsonEncode(event)}\n',
      ].join(),
    );
  }

  static BdOutput _ok(Object? json) =>
      BdOutput(exitCode: 0, stdout: jsonEncode(json));

  /// bd's error envelope on stdout, stderr empty.
  static BdOutput _error(String error) =>
      BdOutput(exitCode: 1, stdout: jsonEncode({'error': error}));

  /// How bd's update refuses the bead [id]: stdout empty, and on stderr a
  /// line for a person and then the envelope naming [error].
  static BdOutput _refusedUpdate(String id, String error, {int exitCode = 1}) =>
      BdOutput(
        exitCode: exitCode,
        stderr:
            'Error updating $id: $error\n'
            '${jsonEncode({
              'error': '1 of 1 issues failed to update',
              'failed': [
                {'id': id, 'error': error},
              ],
              'schema_version': 1,
            })}\n',
      );

  /// Who holds [row], empty when nobody does.
  static String _holder(Row row) => row['assignee'] as String? ?? '';

  static String? _flag(List<String> arguments, String flag) {
    for (final argument in arguments) {
      if (argument.startsWith('--$flag=')) {
        return argument.substring(flag.length + 3);
      }
    }
    return null;
  }

  static List<String> _flags(List<String> arguments, String flag) => [
    for (final argument in arguments)
      if (argument.startsWith('--$flag=')) argument.substring(flag.length + 3),
  ];

  static String? _subject(List<String> arguments) {
    final at = arguments.indexOf('--');
    return at < 0 || at == arguments.length - 1 ? null : arguments[at + 1];
  }

  /// `bd list`, its `--id=` as bd 1.3.4 takes it: the last one wins, its
  /// text is split on commas, each part is trimmed and empty parts are
  /// dropped, and when no part is left nothing is filtered.
  BdOutput _list(List<String> arguments) {
    final ref = _flag(arguments, 'external-ref');
    final ids = {
      for (final part
          in _flags(arguments, 'id').lastOrNull?.split(',') ?? <String>[])
        if (part.trim().isNotEmpty) part.trim(),
    };
    return _ok([
      for (final row in rows)
        if ((ref == null || row['external_ref'] == ref) &&
            (ids.isEmpty || ids.contains(row['id'])))
          row,
    ]);
  }

  String _nextId() => 't-${(_next++).toRadixString(36).padLeft(3, '0')}';

  /// `bd gate create`, printing the gate as one object, and `bd gate
  /// resolve`, printing plain text, as bd 1.3 does.
  BdOutput _gate(List<String> arguments) {
    switch (arguments.elementAtOrNull(1)) {
      case 'create':
        final work = _flag(arguments, 'blocks');
        final blocked = rows.where((row) => row['id'] == work).firstOrNull;
        if (blocked == null) return _error('issue not found: $work');
        final id = _nextId();
        final gate = add(
          id,
          title: 'Gate: human',
          also: {
            'issue_type': 'gate',
            'await_type': _flag(arguments, 'type') ?? 'human',
            'await_id': ?_flag(arguments, 'await-id'),
            'description':
                'Ad-hoc gate blocking $work\n\n'
                'Reason: ${_flag(arguments, 'reason') ?? ''}',
          },
        );
        final dependencies = [
          ...?blocked['dependencies'] as List<Object?>?,
          {'issue_id': work, 'depends_on_id': id, 'type': 'blocks'},
        ];
        blocked
          ..['dependencies'] = dependencies
          ..['dependency_count'] = dependencies.length;
        _touch(blocked);
        return _ok(gate);
      case 'resolve':
        final id = _subject(arguments);
        final found = rows.where((row) => row['id'] == id).firstOrNull;
        if (found == null) return _error('issue not found: $id');
        found['status'] = 'closed';
        if (_flag(arguments, 'reason') case final reason?) {
          found['close_reason'] = reason;
        }
        _touch(found);
        return BdOutput(exitCode: 0, stdout: 'Gate $id resolved\n');
      default:
        return _error('unknown gate command');
    }
  }

  /// `bd create`. Its `--deps=blocked-by:<id>,...` makes the new bead
  /// depend on each id as `blocks`; a target the store does not hold is
  /// bd 1.3.4's refusal, and no bead is made. Its `--id=<id>` names the new
  /// bead, as bd 1.4.2 takes it: an id a bead already holds, or one without
  /// the store's `issue_prefix`, is refused and no bead is made.
  BdOutput _create(List<String> arguments) {
    final blockers = [
      for (final dependency in _flag(arguments, 'deps')?.split(',') ?? [])
        dependency.substring('blocked-by:'.length),
    ];
    for (final blocker in blockers) {
      if (!rows.any((row) => row['id'] == blocker)) {
        return _error(
          'validation failed: create: dependency target does not exist: '
          'issue $blocker not found: not found',
        );
      }
    }
    final asked = _flag(arguments, 'id');
    if (asked != null) {
      if (rows.any((row) => row['id'] == asked)) {
        return _error('$asked already exists');
      }
      final prefix = config['issue_prefix'];
      if (!asked.startsWith('$prefix-')) {
        return _error('issue ID $asked does not match the prefix $prefix');
      }
    }
    final id = asked ?? _nextId();
    final row = add(
      id,
      title: _flag(arguments, 'title') ?? '',
      also: {
        'issue_type': _flag(arguments, 'type') ?? 'task',
        'priority': int.parse(_flag(arguments, 'priority') ?? '2'),
        'description': ?_flag(arguments, 'description'),
        'design': ?_flag(arguments, 'design'),
        'acceptance_criteria': ?_flag(arguments, 'acceptance'),
        'notes': ?_flag(arguments, 'notes'),
        'assignee': ?_flag(arguments, 'assignee'),
        'external_ref': ?_flag(arguments, 'external-ref'),
        if (blockers.isNotEmpty) ...{
          'dependencies': [
            for (final blocker in blockers)
              {'issue_id': id, 'depends_on_id': blocker, 'type': 'blocks'},
          ],
          'dependency_count': blockers.length,
        },
      },
    );
    return _ok(row);
  }

  /// `bd update`, as bd 1.3.4 takes it: every refusal is checked before
  /// anything changes. `--metadata=@<file>` merges the JSON object the file
  /// holds over the row's metadata, one top-level key at a time, and bd
  /// refuses it beside `--set-metadata=` or `--unset-metadata=`.
  /// `--if-assignee=` and `--if-status=` guard the update, and `--claim` is
  /// [_claim].
  BdOutput _update(List<String> arguments) {
    final id = _subject(arguments);
    final found = rows.where((row) => row['id'] == id).firstOrNull;
    if (found == null) return _error('issue not found: $id');
    final ifAssignee = _flag(arguments, 'if-assignee');
    final ifStatus = _flag(arguments, 'if-status');
    if (arguments.contains('--claim')) {
      if (ifAssignee != null || ifStatus != null) {
        return _error(
          'cannot combine --if-assignee/--if-status with --claim (--claim is '
          'already an atomic compare-and-set)',
        );
      }
      return _claim(found);
    }
    if (ifAssignee != null && ifAssignee != _holder(found)) {
      return _refusedUpdate(
        id!,
        'precondition failed: assignee mismatch: $id is held by '
        '"${_holder(found)}", expected "$ifAssignee"',
        exitCode: 13,
      );
    }
    if (ifStatus != null && ifStatus != found['status']) {
      return _refusedUpdate(
        id!,
        'precondition failed: status mismatch: $id has status '
        '"${found['status']}", expected "$ifStatus"',
        exitCode: 13,
      );
    }
    final files = [
      for (final argument in arguments)
        if (argument.startsWith('--metadata=@'))
          argument.substring('--metadata=@'.length),
    ];
    Map<String, Object?>? merge;
    if (files.isNotEmpty) {
      if (_flags(arguments, 'set-metadata').isNotEmpty ||
          _flags(arguments, 'unset-metadata').isNotEmpty) {
        return _error(
          'cannot combine --metadata with --set-metadata or --unset-metadata',
        );
      }
      final path = files.last;
      final Object? read;
      try {
        read = jsonDecode(File(path).readAsStringSync());
      } on Exception catch (error) {
        return _error('failed to read metadata file $path: $error');
      }
      if (read is! Map<String, Object?>) {
        return _error(
          'validation failed: metadata merge must be a JSON object',
        );
      }
      metadataFiles.add((path: path, metadata: read));
      merge = read;
    }
    for (final (flag, key) in const [
      ('title', 'title'),
      ('description', 'description'),
      ('design', 'design'),
      ('acceptance', 'acceptance_criteria'),
      ('type', 'issue_type'),
      ('assignee', 'assignee'),
      ('external-ref', 'external_ref'),
      ('status', 'status'),
    ]) {
      if (_flag(arguments, flag) case final value?) found[key] = value;
    }
    if (_flag(arguments, 'priority') case final value?) {
      found['priority'] = int.parse(value);
    }
    if (_flag(arguments, 'append-notes') case final text?) {
      final notes = found['notes'] as String? ?? '';
      found['notes'] = notes.isEmpty ? text : '$notes\n$text';
    }
    final metadata = {...?found['metadata'] as Map<String, Object?>?};
    for (final entry in _flags(arguments, 'set-metadata')) {
      final at = entry.indexOf('=');
      final text = entry.substring(at + 1);
      Object? value;
      try {
        value = jsonDecode(text);
      } on FormatException {
        value = text;
      }
      metadata[entry.substring(0, at)] = value;
    }
    for (final key in _flags(arguments, 'unset-metadata')) {
      metadata.remove(key);
    }
    if (merge != null) metadata.addAll(merge);
    if (metadata.isEmpty) {
      found.remove('metadata');
    } else {
      found['metadata'] = metadata;
    }
    final adds = _flags(arguments, 'add-label');
    final removes = _flags(arguments, 'remove-label');
    if (adds.isNotEmpty || removes.isNotEmpty) {
      final labels = [...?found['labels'] as List<Object?>?];
      for (final label in adds) {
        if (!labels.contains(label)) labels.add(label);
      }
      removes.forEach(labels.remove);
      if (labels.isEmpty) {
        // bd's list omits the labels of a bead that holds none.
        found.remove('labels');
      } else {
        found['labels'] = labels;
      }
    }
    _touch(found);
    return _ok([found]);
  }

  /// `bd update --claim` of [row] for [actor], as bd 1.3.4 decides it: an
  /// open bead nobody else holds is claimed, the holder of a bead in progress
  /// repeats its claim and changes nothing, and every other claim is refused.
  BdOutput _claim(Row row) {
    final id = row['id']! as String;
    final holder = _holder(row);
    switch (row['status']) {
      case 'open' when holder.isEmpty || holder == actor:
        row
          ..['assignee'] = actor
          ..['status'] = 'in_progress';
        _touch(row);
        return _ok([row]);
      case 'in_progress' when holder.isNotEmpty && holder == actor:
        return _ok([row]);
      case 'in_progress' when holder.isNotEmpty:
        return _refusedUpdate(
          id,
          'claiming issue: issue already claimed by $holder',
        );
      case 'open':
        return _refusedUpdate(
          id,
          'claiming issue: issue already claimed: already assigned to '
          '"$holder"',
        );
      case final status:
        return _refusedUpdate(
          id,
          'claiming issue: issue not claimable: status $status',
        );
    }
  }

  /// `bd unclaim --if-assignee=<name>`: gives the bead back while that name
  /// holds it. A refusal is plain text on stderr, under `--json` too.
  BdOutput _unclaim(List<String> arguments) {
    final id = _subject(arguments);
    final found = rows.where((row) => row['id'] == id).firstOrNull;
    if (found == null) return _error('issue not found: $id');
    final name = _flag(arguments, 'if-assignee');
    if (name == null || name.isEmpty) {
      return _error('--if-assignee requires a non-empty assignee');
    }
    BdOutput refused(String why) =>
        BdOutput(exitCode: 1, stderr: 'Error unclaiming $id: $why\n');
    if (found['status'] == 'closed') {
      return refused('cannot unclaim closed issue $id');
    }
    if (_holder(found) != name) {
      return refused(
        'assignee mismatch: $id is held by "${_holder(found)}", expected '
        '"$name"',
      );
    }
    found
      ..remove('assignee')
      ..['status'] = 'open';
    _touch(found);
    return _ok([found]);
  }

  /// `bd heartbeat`, as bd 1.3.4 answers it: the holder of a bead in
  /// progress renews its lease, which no row shows and no event journals.
  BdOutput _heartbeat(List<String> arguments) {
    final id = _subject(arguments);
    final found = rows.where((row) => row['id'] == id).firstOrNull;
    if (found == null) return _error('issue $id not found');
    final holder = _holder(found);
    if (found['status'] != 'in_progress' || holder.isEmpty) {
      return _error(
        'heartbeat $id: issue not claimable: $id status ${found['status']}',
      );
    }
    if (holder != actor) {
      return _error('heartbeat $id: issue already claimed by $holder');
    }
    return _ok({'id': id, 'status': 'heartbeat', 'owner': actor});
  }

  /// `bd reclaim`, as bd 1.3.4 answers it: opens each [lapsed] bead in
  /// progress that an `--assignee` holds, or anybody when none is named, and
  /// prints `reclaimed` as null when there was none.
  BdOutput _reclaim(List<String> arguments) {
    final holders = _flags(arguments, 'assignee');
    final reclaimed = <Row>[];
    for (final row in rows) {
      final holder = _holder(row);
      if (row['status'] != 'in_progress' || !lapsed.contains(row['id'])) {
        continue;
      }
      if (holders.isNotEmpty && !holders.contains(holder)) continue;
      reclaimed.add({'id': row['id'], 'previous_owner': holder});
      lapsed.remove(row['id']);
      row
        ..remove('assignee')
        ..['status'] = 'open';
      _touch(row);
    }
    return _ok({
      'count': reclaimed.length,
      'reclaimed': reclaimed.isEmpty ? null : reclaimed,
      'schema_version': 1,
      'scoped': holders.isNotEmpty,
    });
  }

  BdOutput _close(List<String> arguments) {
    final id = _subject(arguments);
    final found = rows.where((row) => row['id'] == id).firstOrNull;
    if (found == null) return _error('issue not found: $id');
    found['status'] = 'closed';
    if (_flag(arguments, 'reason') case final reason?) {
      found['close_reason'] = reason;
    }
    _touch(found);
    return _ok([found]);
  }

  var _tick = 0;

  void _touch(Row row) {
    row['updated_at'] =
        '2026-10-26T12:${(++_tick).toString().padLeft(2, '0')}:00Z';
    _journal('update', row['id']! as String);
  }
}
