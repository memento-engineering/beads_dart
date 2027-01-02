// The bd authority's writes. First, how a claim and a release are planned:
// those tests call the planner alone and run no bd. Then writes against a
// real bd store in proxied-server mode: each is seen both through the Scope
// and by a human's own bd list, beside what another actor wrote, once over a
// store whose events journal is off and once over one whose journal is on;
// among them, two creates of one id started together leave one bead.
// Last, the leases of claims over the same stores: a renewal and a take-back.
// These are skipped, naming why, where no bd runs or the store's version
// stamp does not name it.
@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bdp/bd.dart';
import 'package:bdp/bdp.dart';
import 'package:bdp/src/authority/bd/bd_rows.dart' show bdListArgumentsOf;
import 'package:bdp/src/authority/bd/bd_writes.dart'
    show
        BdUpdatePlan,
        BdWriteRefused,
        bdMetadataFileArgument,
        bdNoWriteTitle,
        planBdUpdate;
import 'package:bdp/src/authority/operations.dart'
    show CanonicalRef, OperationKind, UpdateProperties;
import 'package:test/test.dart';

import '../support/fake_bd.dart';
import '../support/real_bd.dart';
import '../support/scope.dart';

typedef _Opened = ({BdScopeAuthority authority, RecordingCli bd});

/// An argument of bd's metadata file form naming an absolute path.
final _fileArgument = isA<String>().having(
  (argument) =>
      argument.startsWith(bdMetadataFileArgument) &&
      File(argument.substring(bdMetadataFileArgument.length)).isAbsolute,
  'a --metadata=@ naming an absolute path',
  isTrue,
);

/// The change of a claim for [actor], its assignee first.
List<Json> _claimFor(String actor) => [
  {'op': 'add', 'path': '/assignee', 'value': actor},
  {'op': 'replace', 'path': '/status', 'value': 'in_progress'},
];

/// The change of a release, its assignee first.
const _release = <Json>[
  {'op': 'remove', 'path': '/assignee'},
  {'op': 'replace', 'path': '/status', 'value': 'open'},
];

void main() {
  group('a claim or a release, planned', _planned);
  group('a retried update, planned', _retried);
  group('over a bd that answers from memory', _fromMemory);
  group('journal off', () => _writes(journal: false));
  group('journal on', () => _writes(journal: true));
}

/// How the planner lowers a claim and a release, no bd run.
void _planned() {
  const claim = ['update', '--claim', '--json', '--', 't-1'];
  const reopen = [
    'update',
    '--status=open',
    '--if-assignee=',
    '--if-status=in_progress',
    '--json',
    '--',
    't-1',
  ];
  const unclaim = ['unclaim', '--if-assignee=station-a', '--json', '--', 't-1'];

  /// The bead `t-1` as a read serves it.
  Json bead({required String status, String? assignee}) => {
    'id': 't-1',
    'title': 'the work',
    'priority': 2,
    'status': status,
    'assignee': ?assignee,
    'labels': <Object?>[],
    'metadata': <String, Object?>{},
  };

  BdUpdatePlan plan(
    List<Json> change,
    Json current, {
    String actor = 'station-a',
  }) => planBdUpdate(
    UpdateProperties(
      0,
      null,
      '',
      kind: OperationKind.updateBeadProperties,
      subject: const CanonicalRef('${scope}beads/t-1'),
      change: change,
      expectedRevision: null,
      attribution: null,
    ),
    't-1',
    current,
    actor: actor,
  );

  Matcher refusedWith(String detail) => throwsA(
    isA<BdWriteRefused>()
        .having((it) => it.problem.code, 'code', 'validation-failed')
        .having((it) => it.problem.title, 'title', bdNoWriteTitle)
        .having((it) => it.problem.detail, 'detail', contains(detail)),
  );

  test('a claim is one update --claim, in either order and whoever holds the '
      'bead', () {
    for (final current in [
      bead(status: 'open'),
      bead(status: 'in_progress', assignee: 'station-a'),
      bead(status: 'in_progress', assignee: 'station-b'),
    ]) {
      for (final change in [
        _claimFor('station-a'),
        _claimFor('station-a').reversed.toList(),
      ]) {
        final planned = plan(change, current);
        expect(planned.calls, [claim], reason: '$change over $current');
        expect(planned.metadata, isNull);
        expect(
          planned.differing(bead(status: 'in_progress', assignee: 'station-a')),
          isEmpty,
        );
        expect(
          planned.differing(bead(status: 'in_progress', assignee: 'station-b')),
          ['assignee'],
        );
        expect(planned.differing(bead(status: 'open')), ['assignee', 'status']);
      }
    }
  });

  test('a claim of an in_progress bead with no assignee is the guarded '
      'reopen, then the claim', () {
    for (final current in [
      bead(status: 'in_progress'),
      bead(status: 'in_progress', assignee: ''),
    ]) {
      for (final change in [
        _claimFor('station-a'),
        _claimFor('station-a').reversed.toList(),
      ]) {
        expect(plan(change, current).calls, [
          reopen,
          claim,
        ], reason: '$change over $current');
      }
    }
  });

  test('a release is unclaim guarded by the actor, whoever the read '
      'serves', () {
    for (final holder in ['station-a', 'station-b']) {
      for (final change in [_release, _release.reversed.toList()]) {
        final planned = plan(
          change,
          bead(status: 'in_progress', assignee: holder),
        );
        expect(planned.calls, [unclaim], reason: '$change held by $holder');
        expect(planned.metadata, isNull);
        expect(planned.differing(bead(status: 'open')), isEmpty);
        expect(planned.differing(bead(status: 'open', assignee: '')), isEmpty);
        expect(
          planned.differing(bead(status: 'in_progress', assignee: holder)),
          ['assignee', 'status'],
        );
      }
    }
  });

  test('either pair beside another change, a release with no assignee and a '
      'release by no actor are refused', () {
    final held = bead(status: 'in_progress', assignee: 'station-a');
    for (final other in <Json>[
      {'op': 'add', 'path': '/metadata/k', 'value': 'v'},
      {'op': 'add', 'path': '/labels/-', 'value': 'ready'},
      {'op': 'replace', 'path': '/priority', 'value': 1},
      {'op': 'add', 'path': '/description', 'value': 'text'},
    ]) {
      for (final pair in [_claimFor('station-a'), _release]) {
        expect(
          () => plan([...pair, other], held),
          refusedWith('rides alone'),
          reason: '$pair, then $other',
        );
        expect(
          () => plan([other, ...pair], held),
          refusedWith('rides alone'),
          reason: '$other, then $pair',
        );
      }
    }
    for (final unheld in [
      bead(status: 'in_progress'),
      bead(status: 'in_progress', assignee: ''),
    ]) {
      expect(
        () => plan(_release, unheld),
        refusedWith('no assignee to release'),
        reason: '$unheld',
      );
    }
    expect(
      () => plan(_release, held, actor: ''),
      refusedWith('no named actor'),
    );
    expect(
      () => plan(_claimFor(''), bead(status: 'open'), actor: ''),
      refusedWith('assignee is a non-empty text'),
    );
  });

  test('an assignee other than the actor is planned as before', () {
    expect(plan(_claimFor('station-b'), bead(status: 'open')).calls, [
      ['update', '--assignee=station-b', '--json', '--', 't-1'],
      ['update', '--status=in_progress', '--json', '--', 't-1'],
    ]);
    expect(
      plan([
        {'op': 'add', 'path': '/assignee', 'value': 'station-a'},
      ], bead(status: 'open')).calls,
      [
        ['update', '--assignee=station-a', '--json', '--', 't-1'],
      ],
    );
    final held = bead(status: 'in_progress', assignee: 'station-a');
    for (final change in <List<Json>>[
      [
        {'op': 'remove', 'path': '/assignee'},
        {'op': 'replace', 'path': '/status', 'value': 'closed'},
      ],
      [
        {'op': 'remove', 'path': '/assignee'},
      ],
    ]) {
      expect(
        () => plan(change, held),
        refusedWith('bd cannot remove assignee'),
        reason: '$change',
      );
    }
  });
}

/// How the planner lowers the retry of an update, no bd run.
void _retried() {
  const claim = ['update', '--claim', '--json', '--', 't-1'];
  const close = ['update', '--status=closed', '--json', '--', 't-1'];

  /// The bead `t-1` as a read serves it, [also] over its defaults.
  Json bead([Json also = const {}]) => {
    'id': 't-1',
    'title': 'the work',
    'priority': 2,
    'status': 'open',
    'labels': <Object?>[],
    'metadata': <String, Object?>{},
    ...also,
  };

  BdUpdatePlan retry(
    List<Json> change, {
    required Json first,
    required Json current,
    Map<String, Json> served = const {},
  }) => planBdUpdate(
    UpdateProperties(
      0,
      null,
      '',
      kind: OperationKind.updateBeadProperties,
      subject: const CanonicalRef('${scope}beads/t-1'),
      change: change,
      expectedRevision: null,
      attribution: null,
    ),
    't-1',
    current,
    actor: 'station-a',
    served: served,
    first: first,
  );

  const closing = {'op': 'replace', 'path': '/status', 'value': 'closed'};

  test('a metadata key already removed is not unset again, and the status '
      'call remains', () {
    final planned = retry(
      [
        {'op': 'remove', 'path': '/metadata/other'},
        closing,
      ],
      first: bead({
        'metadata': {'other': 'v'},
      }),
      current: bead(),
    );
    expect(planned.calls, [close]);
    expect(planned.metadata, isNull);
    expect(planned.differing(bead({'status': 'closed'})), isEmpty);
    expect(
      planned.differing(
        bead({
          'status': 'closed',
          'metadata': {'other': 'v'},
        }),
      ),
      ['metadata.other'],
    );
  });

  test('a remove at /labels/0 already in effect removes nothing', () {
    final planned = retry(
      [
        {'op': 'remove', 'path': '/labels/0'},
      ],
      first: bead({
        'labels': ['old', 'keep'],
      }),
      current: bead({
        'labels': ['keep'],
      }),
    );
    expect(planned.calls, isEmpty);
    expect(
      planned.differing(
        bead({
          'labels': ['keep'],
        }),
      ),
      isEmpty,
    );
  });

  test('a replace at /labels/0 already in effect makes no call', () {
    final planned = retry(
      [
        {'op': 'replace', 'path': '/labels/0', 'value': 'new'},
      ],
      first: bead({
        'labels': ['old', 'keep'],
      }),
      current: bead({
        'labels': ['keep', 'new'],
      }),
    );
    expect(planned.calls, isEmpty);
  });

  test('of two metadata keys one already set, only the other is in the '
      'metadata', () {
    final planned = retry(
      [
        {'op': 'add', 'path': '/metadata/a', 'value': '1st'},
        {'op': 'add', 'path': '/metadata/b', 'value': '2nd'},
      ],
      first: bead(),
      current: bead({
        'metadata': {'a': '1st'},
      }),
    );
    expect(jsonDecode(planned.metadata!), {'b': '2nd'});
    expect(planned.calls, [
      ['update', bdMetadataFileArgument, '--json', '--', 't-1'],
    ]);
    expect(planned.differing(bead()), ['metadata.a', 'metadata.b']);
  });

  test('a scalar already written is left out', () {
    final planned = retry(
      [
        {'op': 'replace', 'path': '/priority', 'value': 1},
        closing,
      ],
      first: bead(),
      current: bead({'priority': 1}),
    );
    expect(planned.calls, [close]);
  });

  test('an append already made is not repeated, and one whose text the first '
      'notes already held is still made', () {
    List<Json> appending(String notes) => [
      {'op': 'replace', 'path': '/notes', 'value': notes},
    ];
    final made = retry(
      appending('theirs\nmine'),
      first: bead({'notes': 'theirs'}),
      current: bead({'notes': 'theirs\nmine'}),
    );
    expect(made.calls, isEmpty);
    final held = retry(
      appending('theirs\ntheirs'),
      first: bead({'notes': 'theirs'}),
      current: bead({'notes': 'theirs'}),
    );
    expect(held.calls, [
      ['update', '--append-notes=theirs', '--json', '--', 't-1'],
    ]);
    expect(held.differing(bead({'notes': 'theirs'})), ['notes']);
    expect(held.differing(bead({'notes': 'theirs\ntheirs'})), isEmpty);
  });

  test('a status already reached makes no call', () {
    final planned = retry(
      [closing],
      first: bead(),
      current: bead({'status': 'closed'}),
    );
    expect(planned.calls, isEmpty);
  });

  test('a ship already made is not repeated', () {
    final planned = retry(
      [
        {'op': 'add', 'path': '/labels/-', 'value': 'provides:x'},
      ],
      first: bead({'status': 'closed'}),
      current: bead({
        'status': 'closed',
        'labels': ['export:x', 'provides:x'],
      }),
      // Another holder of the export label refuses only a ship still to make.
      served: {
        't-2': {
          'labels': ['export:x'],
        },
      },
    );
    expect(planned.calls, isEmpty);
  });

  test('a release already in effect makes no call', () {
    final planned = retry(
      _release,
      first: bead({'status': 'in_progress', 'assignee': 'station-a'}),
      current: bead(),
    );
    expect(planned.calls, isEmpty);
    expect(planned.differing(bead()), isEmpty);
  });

  test('a retried claim is still made', () {
    final planned = retry(
      _claimFor('station-a'),
      first: bead(),
      current: bead({'status': 'in_progress', 'assignee': 'station-a'}),
    );
    expect(planned.calls, [claim]);
  });
}

/// Which beads a write reads, no bd run.
void _fromMemory() {
  late FakeBd bd;
  late BdScopeAuthority authority;
  late int opened;

  setUp(() async {
    // Every field bd omits when empty is evidenced by a bead no test writes.
    bd = FakeBd()
      ..add('t-1', title: 'the work')
      ..add(
        't-8',
        title: 'a gate',
        also: {'issue_type': 'gate', 'await_id': 'held'},
      )
      ..add(
        't-9',
        title: 'the evidence',
        also: {
          'status': 'closed',
          'external_ref': 'ref:9',
          'close_reason': 'done',
          'metadata': {'k': 'v'},
          'labels': ['held'],
        },
      );
    authority = await BdScopeAuthority.open(
      bd: bd,
      scope: scope,
      interval: const Duration(hours: 1),
    );
    addTearDown(authority.close);
    opened = bd.calls.length;
  });

  /// The calls made since the store was opened.
  List<List<String>> made() => bd.calls.sublist(opened);

  String url(String id) => '${scope}beads/$id';

  Future<AuthorityReceipt> update(
    String id,
    List<Json> change, {
    String key = 'k',
    String? expectedRevision,
  }) => authority.mutate('update-bead-properties', {
    'bead': url(id),
    'change': change,
    'expectedRevision': ?expectedRevision,
  }, idempotencyKey: key);

  Future<AuthorityReceipt> create(Json properties) => authority.mutate(
    'create-bead',
    {'type': authority.beadType, 'properties': properties},
    idempotencyKey: 'create',
  );

  test('an update is one narrow list, its call and one narrow list', () async {
    final narrow = bdListArgumentsOf(['t-1']);
    for (final (key, change, call) in [
      (
        'priority',
        <Json>[
          {'op': 'replace', 'path': '/priority', 'value': 1},
        ],
        ['update', '--priority=1', '--json', '--', 't-1'],
      ),
      (
        'claim',
        _claimFor('bdp-test'),
        ['update', '--claim', '--json', '--', 't-1'],
      ),
      (
        'release',
        _release,
        ['unclaim', '--if-assignee=bdp-test', '--json', '--', 't-1'],
      ),
      (
        'close',
        <Json>[
          {'op': 'replace', 'path': '/status', 'value': 'closed'},
          {'op': 'add', 'path': '/close_reason', 'value': 'finished'},
        ],
        ['close', '--reason=finished', '--json', '--', 't-1'],
      ),
    ]) {
      opened = bd.calls.length;
      final receipt = await update('t-1', change, key: key);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(made(), [narrow, call, narrow], reason: key);
    }
  });

  for (final (name, metadata, verbs) in <(String, Json?, List<String>)>[
    ('without metadata', null, ['list', 'create', 'list']),
    ('with metadata', {'k': 'v'}, ['list', 'create', 'update', 'list']),
  ]) {
    test('a create $name is one whole list, its calls and one narrow '
        'list', () async {
      final receipt = await create({
        'title': 'new',
        'external_ref': 'ref:new',
        'metadata': ?metadata,
      });
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect([for (final call in made()) call.first], verbs);
      expect(made().first, bdListArguments);
      expect(made().last, bdListArgumentsOf(['t-000']));
    });
  }

  test('an update that adds a provides label is one whole list, its calls and '
      'one narrow list', () async {
    bd.row('t-1')['status'] = 'closed';
    await authority.refresh();
    for (final (key, change) in <(String, Json)>[
      ('append', {'op': 'add', 'path': '/labels/-', 'value': 'provides:cap'}),
      (
        'replace',
        {
          'op': 'replace',
          'path': '/labels',
          'value': ['export:cap', 'provides:cap', 'provides:other'],
        },
      ),
    ]) {
      opened = bd.calls.length;
      final receipt = await update('t-1', [change], key: key);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(
        [for (final call in made()) call.first],
        ['list', 'update', 'ship', 'list'],
        reason: key,
      );
      expect(made().first, bdListArguments);
      expect(made().last, bdListArgumentsOf(['t-1']));
    }
  });

  test("a gate's create is confirmed by one narrow list of the gate and the "
      'bead it blocks', () async {
    final receipt = await create({
      'issue_type': 'gate',
      'await_id': 'key',
      'blocks': 't-1',
      'reason': 'why',
    });
    expect(receipt.status, 'completed', reason: '${receipt.json}');
    expect([for (final call in made()) call.first], ['list', 'gate', 'list']);
    expect(made().first, bdListArguments);
    expect(made().last, bdListArgumentsOf(['t-000', 't-1']));
  });

  test('an update at a revision only the narrow read saw pass is '
      'revision-mismatch', () async {
    final revision = authority.resource(url('t-1')).body['revision']! as String;
    bd.row('t-1')['title'] = 'moved behind the authority';
    final receipt = await update('t-1', [
      {'op': 'replace', 'path': '/priority', 'value': 1},
    ], expectedRevision: revision);
    expect(receipt.status, 'failed');
    expect(receipt.problem!['code'], 'revision-mismatch');
    expect(made(), [
      bdListArgumentsOf(['t-1']),
    ]);
  });

  test('an update of a bead made since the last read finds it by a narrow '
      'list', () async {
    bd.add('t-5');
    final receipt = await update('t-5', [
      {'op': 'replace', 'path': '/priority', 'value': 1},
    ]);
    expect(receipt.status, 'completed', reason: '${receipt.json}');
    final narrow = bdListArgumentsOf(['t-5']);
    expect(made(), [
      narrow,
      ['update', '--priority=1', '--json', '--', 't-5'],
      narrow,
    ]);
  });
}

/// Every write test, over a store of its own whose events journal is on
/// when [journal] holds.
void _writes({required bool journal}) {
  late StampedStore? store;
  late String? absence;
  final opened = <_Opened>[];

  setUpAll(() async {
    (store, absence) = await StampedStore.create();
    if (journal && store != null) {
      await human(store!, ['config', 'set', 'events-journal', 'true']);
    }
  });

  tearDownAll(() async => store?.delete());

  tearDown(() async {
    for (final each in opened) {
      await each.authority.close();
    }
    opened.clear();
  });

  /// An authority over the store whose bd writes as [actor], or null with the
  /// test skipped naming why.
  Future<_Opened?> open({
    String actor = 'bdp-test',
    Duration interval = const Duration(milliseconds: 100),
    Duration? confirmInterval,
  }) async {
    final cli = await stampedCli(store, absence, actor: actor);
    if (cli == null) return null;
    final bd = RecordingCli(cli);
    final authority = await BdScopeAuthority.open(
      bd: bd,
      scope: scope,
      interval: interval,
      confirmInterval: confirmInterval,
    );
    final made = (authority: authority, bd: bd);
    opened.add(made);
    expect(authority.followsJournal, journal);
    return made;
  }

  String url(String id) => '${scope}beads/${Uri.encodeComponent(id)}';

  /// The bead [id] as a human's own `bd list --all --json` shows it.
  Future<Json> humanRow(String id) async {
    final rows = await human(store!, [
      'list',
      '--all',
      '--flat',
      '--limit',
      '0',
      '--json',
    ]);
    return (rows! as List<Object?>).cast<Json>().singleWhere(
      (row) => row['id'] == id,
    );
  }

  Future<AuthorityReceipt> update(
    BdScopeAuthority authority,
    String id,
    List<Json> change, {
    required String key,
  }) => authority.mutate('update-bead-properties', {
    'bead': url(id),
    'change': change,
  }, idempotencyKey: key);

  test('a metadata change merges per key through the metadata file and keeps '
      'the key another actor set', () async {
    final o = await open();
    if (o == null) return;
    final id = await humanCreate(store!, 'metadata');
    await human(store!, [
      'update',
      '--set-metadata=theirs=kept',
      '--json',
      '--',
      id,
    ]);
    await o.authority.refresh();
    final receipt = await update(o.authority, id, [
      {'op': 'add', 'path': '/metadata/mine', 'value': 'added'},
      {'op': 'add', 'path': '/metadata/count', 'value': 2},
    ], key: 'merge');
    expect(receipt.status, 'completed', reason: '${receipt.json}');
    expect(o.bd.writes, [
      ['update', _fileArgument, '--json', '--', id],
    ]);
    expect((await humanRow(id))['metadata'], {
      'theirs': 'kept',
      'mine': 'added',
      'count': 2,
    });
    final served = await o.authority.readBead(url(id));
    expect(served.properties['metadata'], {
      'theirs': 'kept',
      'mine': 'added',
      'count': 2,
    });
  });

  test('a metadata object larger than 1 MB is written through the file in one '
      'bd update and read back equal', () async {
    final o = await open();
    if (o == null) return;
    final value = {
      'findings': [
        for (var i = 0; i < 1100; i++) {'id': 'f-$i', 'text': 'x' * 1000},
      ],
    };
    expect(utf8.encode(jsonEncode(value)).length, greaterThan(1 << 20));
    final id = await humanCreate(store!, 'ledger');
    await human(store!, [
      'update',
      '--set-metadata=theirs=kept',
      '--json',
      '--',
      id,
    ]);
    await o.authority.refresh();
    final receipt = await update(o.authority, id, [
      {'op': 'add', 'path': '/metadata/ledger', 'value': value},
      {'op': 'add', 'path': '/labels/-', 'value': 'ledger'},
    ], key: 'ledger');
    expect(receipt.status, 'completed', reason: '${receipt.problem}');
    expect(o.bd.writes, [
      ['update', '--add-label=ledger', _fileArgument, '--json', '--', id],
    ]);
    final row = await humanRow(id);
    expect(row['metadata'], {'theirs': 'kept', 'ledger': value});
    expect(row['labels'], contains('ledger'));
    expect((await o.authority.readBead(url(id))).properties['metadata'], {
      'theirs': 'kept',
      'ledger': value,
    });
  });

  test('objects and lists, a label add and a label remove land in one bd '
      'update, and keys the patch does not name are kept', () async {
    final o = await open();
    if (o == null) return;
    final id = await humanCreate(store!, 'objects');
    await human(store!, ['label', 'add', id, 'old', '--json']);
    await human(store!, [
      'update',
      '--set-metadata=theirs=kept',
      '--json',
      '--',
      id,
    ]);
    await o.authority.refresh();
    final held =
        (await o.authority.readBead(url(id))).properties['labels']!
            as List<Object?>;
    final receipt = await update(o.authority, id, [
      {
        'op': 'add',
        'path': '/metadata/obj',
        'value': {
          'a': [1, 'b'],
        },
      },
      {
        'op': 'add',
        'path': '/metadata/list',
        'value': [1, 2],
      },
      {'op': 'add', 'path': '/labels/-', 'value': 'new'},
      {'op': 'remove', 'path': '/labels/${held.indexOf('old')}'},
    ], key: 'objects');
    expect(receipt.status, 'completed', reason: '${receipt.json}');
    expect(o.bd.writes, [
      [
        'update',
        '--add-label=new',
        '--remove-label=old',
        _fileArgument,
        '--json',
        '--',
        id,
      ],
    ]);
    final row = await humanRow(id);
    expect(row['labels'], ['new']);
    expect(row['metadata'], {
      'theirs': 'kept',
      'obj': {
        'a': [1, 'b'],
      },
      'list': [1, 2],
    });
    expect((await o.authority.readBead(url(id))).properties['labels'], ['new']);
  });

  test('a patch that sets and removes metadata keys is the update through the '
      'file, then one unsetting update, and both land', () async {
    final o = await open();
    if (o == null) return;
    final id = await humanCreate(store!, 'unset');
    await human(store!, [
      'update',
      '--set-metadata=theirs=kept',
      '--set-metadata=gone=x',
      '--json',
      '--',
      id,
    ]);
    await o.authority.refresh();
    final receipt = await update(o.authority, id, [
      {'op': 'add', 'path': '/metadata/mine', 'value': 'added'},
      {'op': 'remove', 'path': '/metadata/gone'},
    ], key: 'unset');
    expect(receipt.status, 'completed', reason: '${receipt.json}');
    expect(o.bd.writes, [
      ['update', _fileArgument, '--json', '--', id],
      ['update', '--unset-metadata=gone', '--json', '--', id],
    ]);
    expect((await humanRow(id))['metadata'], {
      'theirs': 'kept',
      'mine': 'added',
    });
  });

  test('a notes change that extends the notes is appended and keeps the '
      'note another actor wrote', () async {
    final o = await open();
    if (o == null) return;
    final id = await humanCreate(store!, 'notes');
    await human(store!, [
      'update',
      '--append-notes=theirs',
      '--json',
      '--',
      id,
    ]);
    await o.authority.refresh();
    final receipt = await update(o.authority, id, [
      {'op': 'replace', 'path': '/notes', 'value': 'theirs\nmine'},
    ], key: 'append');
    expect(receipt.status, 'completed', reason: '${receipt.json}');
    expect(o.bd.writes.single, contains('--append-notes=mine'));
    expect((await humanRow(id))['notes'], 'theirs\nmine');
    expect(
      (await o.authority.readBead(url(id))).properties['notes'],
      'theirs\nmine',
    );
  });

  test('a notes change that does not extend the notes, a change of the '
      'whole metadata map and a property bd has no write verb for each fail '
      'validation-failed and leave bd unchanged', () async {
    final o = await open();
    if (o == null) return;
    final id = await humanCreate(store!, 'refused');
    await human(store!, [
      'update',
      '--append-notes=theirs',
      '--set-metadata=theirs=kept',
      '--json',
      '--',
      id,
    ]);
    await o.authority.refresh();
    final before = await humanRow(id);
    for (final (index, change) in <List<Json>>[
      [
        {'op': 'replace', 'path': '/notes', 'value': 'mine'},
      ],
      [
        {
          'op': 'replace',
          'path': '/metadata',
          'value': {'mine': 'v'},
        },
      ],
      [
        {'op': 'remove', 'path': '/metadata'},
      ],
      [
        {'op': 'replace', 'path': '/updated_at', 'value': 'someday'},
      ],
    ].indexed) {
      final receipt = await update(o.authority, id, change, key: 'r$index');
      expect(receipt.status, 'failed', reason: '$change');
      expect(receipt.problem!['code'], 'validation-failed');
    }
    expect(o.bd.writes, isEmpty);
    expect(jsonEncode(await humanRow(id)), jsonEncode(before));
  });

  // bd 1.3.2 runs no ship in proxied-server mode, the mode every store here
  // is made in: on a closed bead the label adds land in the human's own list
  // and the ship comes back as bd's own refusal, carried unchanged.
  test('a closed human bead gains an ordinary label and the export label '
      'on one bd update, seen in the human\'s own list, and the ship bd '
      'refuses in proxied-server mode is the write\'s refusal', () async {
    final o = await open();
    if (o == null) return;
    final id = await humanCreate(store!, 'shipped');
    await human(store!, ['close', '--reason=done', '--json', '--', id]);
    await o.authority.refresh();
    final receipt = await update(o.authority, id, [
      {'op': 'add', 'path': '/labels/-', 'value': 'ready'},
      {'op': 'add', 'path': '/labels/-', 'value': 'provides:$id'},
    ], key: 'ship');
    expect(o.bd.writes, [
      [
        'update',
        '--add-label=ready',
        '--add-label=export:$id',
        '--json',
        '--',
        id,
      ],
      ['ship', '--json', '--', id],
    ]);
    expect(receipt.status, 'failed', reason: '${receipt.json}');
    expect(receipt.problem!['title'], 'bd refused the write');
    expect(receipt.problem!['detail'], contains('proxied-server'));
    final labels = (await humanRow(id))['labels']! as List<Object?>;
    expect(labels, containsAll(['ready', 'export:$id']));
    expect(labels, isNot(contains('provides:$id')));
  });

  test('a provides label on an open human bead is refused with bd\'s reason, '
      'never forced, and leaves no provides label', () async {
    final o = await open();
    if (o == null) return;
    final id = await humanCreate(store!, 'unshipped');
    await o.authority.refresh();
    final receipt = await update(o.authority, id, [
      {'op': 'add', 'path': '/labels/-', 'value': 'provides:$id'},
    ], key: 'refused-ship');
    expect(receipt.status, 'failed', reason: '${receipt.json}');
    expect(receipt.problem!['title'], 'bd refused the write');
    expect(
      receipt.problem!['detail'],
      isA<String>().having((detail) => detail.isNotEmpty, 'non-empty', isTrue),
    );
    for (final call in o.bd.calls) {
      expect(call, isNot(contains('--force')), reason: '$call');
    }
    final labels = [...?(await humanRow(id))['labels'] as List<Object?>?];
    expect(
      labels.whereType<String>().where(
        (label) => label.startsWith('provides:'),
      ),
      isEmpty,
    );
  });

  test('a change of status to closed goes through bd close', () async {
    final o = await open();
    if (o == null) return;
    final id = await humanCreate(store!, 'closing');
    await o.authority.refresh();
    final receipt = await update(o.authority, id, [
      {'op': 'replace', 'path': '/status', 'value': 'closed'},
      {'op': 'add', 'path': '/close_reason', 'value': 'done'},
    ], key: 'close');
    expect(receipt.status, 'completed', reason: '${receipt.json}');
    expect(o.bd.writes, [
      ['close', '--reason=done', '--json', '--', id],
    ]);
    final row = await humanRow(id);
    expect(row['status'], 'closed');
    expect(row['close_reason'], 'done');
  });

  test('a gate created over a human\'s bead blocks it in the human\'s own '
      'list, a retry finds it, and its close through the Scope is bd gate '
      'resolve, seen closed by the human', () async {
    final o = await open();
    if (o == null) return;
    final work = await humanCreate(store!, 'gated');
    await o.authority.refresh();
    const key = 'https://station.test/execution/beads/attempt-1/gate';
    final body = {
      'type': o.authority.beadType,
      'properties': {
        'issue_type': 'gate',
        'await_id': key,
        'blocks': work,
        'reason': 'the breaker tripped',
      },
    };
    final opened = await o.authority.mutate(
      'create-bead',
      body,
      idempotencyKey: 'gate',
    );
    expect(opened.status, 'completed', reason: '${opened.json}');
    expectSchema(opened.json, 'mutationReceipt');
    expect(o.bd.writes.single.take(2), ['gate', 'create']);
    final gate =
        ((opened.results.single['resource']! as Json)['properties']!
                as Json)['id']!
            as String;
    final blocked = await humanRow(work);
    expect(
      (blocked['dependencies']! as List<Object?>).cast<Json>().map(
        (dependency) => dependency['depends_on_id'],
      ),
      contains(gate),
    );
    final again = await o.authority.mutate(
      'create-bead',
      body,
      idempotencyKey: 'gate-again',
    );
    expect(again.status, 'completed', reason: '${again.json}');
    expect(
      ((again.results.single['resource']! as Json)['properties']!
          as Json)['id'],
      gate,
    );
    expect(o.bd.writes, hasLength(1), reason: 'a retry opens no second gate');
    final resolved = await update(o.authority, gate, [
      {'op': 'replace', 'path': '/status', 'value': 'closed'},
      {'op': 'add', 'path': '/close_reason', 'value': 'the station closed it'},
    ], key: 'resolve');
    expect(resolved.status, 'completed', reason: '${resolved.json}');
    expectSchema(resolved.json, 'mutationReceipt');
    expect(o.bd.writes.last, [
      'gate',
      'resolve',
      '--reason=the station closed it',
      '--',
      gate,
    ]);
    final gates = (await human(store!, bdListArguments))! as List<Object?>;
    expect(
      gates.cast<Json>().singleWhere((row) => row['id'] == gate)['status'],
      'closed',
    );
  });

  test('a create blocked by a human\'s bead is one bd create, and the bead '
      'it makes is shown by bd show as depending on it with type blocks, '
      'confirmed by the read-back', () async {
    final o = await open();
    if (o == null) return;
    final work = await humanCreate(store!, 'the work');
    await o.authority.refresh();
    final receipt = await o.authority.mutate('create-bead', {
      'type': o.authority.beadType,
      'properties': {
        'title': 'a follow-up',
        'external_ref': 'finding:$work',
        'blocked_by': [work],
      },
    }, idempotencyKey: 'blocked');
    expect(receipt.status, 'completed', reason: '${receipt.json}');
    expectSchema(receipt.json, 'mutationReceipt');
    expect(o.bd.writes, [
      [
        'create',
        '--title=a follow-up',
        '--type=task',
        '--priority=2',
        '--deps=blocked-by:$work',
        '--external-ref=finding:$work',
        '--json',
      ],
    ]);
    final made =
        ((receipt.results.single['resource']! as Json)['properties']!
                as Json)['id']!
            as String;
    final shown = (await human(store!, ['show', made, '--json']))!;
    final bead = shown is List<Object?> ? shown.single! as Json : shown as Json;
    expect(
      [
        for (final dependency
            in (bead['dependencies']! as List<Object?>).cast<Json>())
          (dependency['id'], dependency['dependency_type']),
      ],
      [(work, 'blocks')],
    );
  });

  test('a create blocked by a bead bd does not hold is refused before any '
      'bd write, and leaves no bead', () async {
    final o = await open();
    if (o == null) return;
    final before = (await human(store!, bdListArguments))! as List<Object?>;
    final receipt = await o.authority.mutate('create-bead', {
      'type': o.authority.beadType,
      'properties': {
        'title': 'an orphan',
        'blocked_by': ['t-nowhere'],
      },
    }, idempotencyKey: 'orphan');
    expect(receipt.status, 'failed');
    expectSchema(receipt.json, 'mutationReceipt');
    expect(
      bdWriteFailureOf(ProblemDetails.fromJson(receipt.problem)).kind,
      BdWriteFailure.refused,
    );
    expect(o.bd.writes, isEmpty);
    final after = (await human(store!, bdListArguments))! as List<Object?>;
    expect(
      [for (final row in after.cast<Json>()) row['id']],
      [for (final row in before.cast<Json>()) row['id']],
    );
  });

  test('two creates of one id and one ref started together leave one bead, '
      'and both name it', () async {
    final a = await open(actor: 'station-a');
    if (a == null) return;
    final b = await open(actor: 'station-b');
    if (b == null) return;
    // Each create waits for the other, so each authority has looked for the
    // ref and found none.
    var arrived = 0;
    final both = Completer<void>();
    Future<void> hold(List<String> arguments) async {
      if (arguments.first != 'create') return;
      if (++arrived == 2) both.complete();
      await both.future;
    }

    a.bd.hold = hold;
    b.bd.hold = hold;
    Future<AuthorityReceipt> create(_Opened o, String title) =>
        o.authority.mutate('create-bead', {
          'id': 'beads/t-gh41',
          'type': o.authority.beadType,
          'properties': {'title': title, 'external_ref': 'issue:41'},
        }, idempotencyKey: 'race');

    final receipts = await Future.wait([
      create(a, 'as station-a read it'),
      create(b, 'as station-b read it'),
    ]);
    for (final receipt in receipts) {
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expectSchema(receipt.json, 'mutationReceipt');
      expect(
        (receipt.results.single['resource']! as Json)['id'],
        url('t-gh41'),
      );
    }
    for (final o in [a, b]) {
      expect(o.bd.writes, hasLength(1));
      expect(o.bd.writes.single.take(2), ['create', '--id=t-gh41']);
    }
    final rows = (await human(store!, bdListArguments))! as List<Object?>;
    final made = rows.cast<Json>().where(
      (row) => row['external_ref'] == 'issue:41',
    );
    expect(made, hasLength(1));
    expect(made.single['id'], 't-gh41');
    expect(
      made.single['title'],
      anyOf('as station-a read it', 'as station-b read it'),
    );
  });

  test('the guarded text update over a human\'s bead is seen whole in the '
      'human\'s own list, beside the notes the human wrote', () async {
    final o = await open();
    if (o == null) return;
    final id = await humanCreate(store!, 'refined');
    await human(store!, [
      'update',
      '--description=first draft',
      '--append-notes=theirs',
      '--json',
      '--',
      id,
    ]);
    await o.authority.refresh();
    final revision = (await o.authority.readBead(url(id))).revision.value;
    final receipt = await o.authority.mutate('update-bead-properties', {
      'bead': url(id),
      'expectedRevision': revision,
      'change': [
        {'op': 'add', 'path': '/description', 'value': 'decided'},
        {'op': 'add', 'path': '/design', 'value': 'Step 1. Do it.'},
        {'op': 'add', 'path': '/acceptance_criteria', 'value': 'AC1: holds.'},
      ],
    }, idempotencyKey: 'text');
    expect(receipt.status, 'completed', reason: '${receipt.json}');
    expectSchema(receipt.json, 'mutationReceipt');
    expect(o.bd.writes, [
      [
        'update',
        '--description=decided',
        '--design=Step 1. Do it.',
        '--acceptance=AC1: holds.',
        '--json',
        '--',
        id,
      ],
    ]);
    final row = await humanRow(id);
    expect(row['description'], 'decided');
    expect(row['design'], 'Step 1. Do it.');
    expect(row['acceptance_criteria'], 'AC1: holds.');
    expect(row['notes'], 'theirs');
  });

  test(
    'a create with no metadata is one bd call, and one carrying metadata '
    'is the create under its external ref, then one merging update',
    () async {
      final o = await open();
      if (o == null) return;
      final plain = await o.authority.mutate('create-bead', {
        'type': o.authority.beadType,
        'properties': {'title': 'plain'},
      }, idempotencyKey: 'plain');
      expect(plain.status, 'completed', reason: '${plain.json}');
      expect(o.bd.writes, hasLength(1));
      expect(o.bd.writes.single, contains('--external-ref=bdp:plain:0'));
      final carried = await o.authority.mutate('batch', {
        'operations': [
          {
            'operation': 'createBead',
            'name': 'carried',
            'type': o.authority.beadType,
            'properties': {
              'title': 'carried',
              'metadata': {'k': 'v'},
            },
          },
        ],
      }, idempotencyKey: 'meta');
      expect(carried.status, 'completed', reason: '${carried.json}');
      final writes = o.bd.writes.skip(1).toList();
      expect(writes, hasLength(2));
      expect(writes.first.first, 'create');
      expect(writes.first, contains('--external-ref=bdp:meta:carried'));
      final id = writes.last.last;
      expect(writes.last, ['update', _fileArgument, '--json', '--', id]);
      final row = await humanRow(id);
      expect(row['external_ref'], 'bdp:meta:carried');
      expect(row['metadata'], {'k': 'v'});
    },
  );

  test(
    'a create whose merge fails stays findable by its external ref, and '
    'a retry under the same key merges instead of creating it again',
    () async {
      final o = await open();
      if (o == null) return;
      var failing = true;
      o.bd.intercept = (arguments) {
        if (failing &&
            arguments.first == 'update' &&
            arguments.any(
              (argument) => argument.startsWith(bdMetadataFileArgument),
            )) {
          failing = false;
          return BdOutput(
            exitCode: 1,
            stdout: jsonEncode({'error': 'injected merge failure'}),
          );
        }
        return null;
      };
      final body = {
        'type': o.authority.beadType,
        'properties': {
          'title': 'findable',
          'metadata': {'k': 'v'},
        },
      };
      const ref = 'bdp:findable:0';
      final failed = await o.authority.mutate(
        'create-bead',
        body,
        idempotencyKey: 'findable',
      );
      expect(failed.status, 'failed');
      expectSchema(failed.json, 'mutationReceipt');
      final problem = failed.problem!;
      expect(problem['operationIndex'], 0);
      final byRef = await human(store!, [
        'list',
        '--all',
        '--flat',
        '--limit',
        '0',
        '--external-ref=$ref',
        '--json',
      ]);
      expect(byRef, hasLength(1));
      final id = ((byRef! as List<Object?>).single! as Json)['id']! as String;
      expect(problem['instance'], url(id));
      expect(
        problem['detail'],
        allOf(
          contains(ref),
          contains('the create of $id'),
          contains('stood and the merge of its metadata did not'),
          contains('injected merge failure'),
        ),
      );
      final retried = await o.authority.mutate(
        'create-bead',
        body,
        idempotencyKey: 'findable',
      );
      expect(retried.status, 'completed', reason: '${retried.json}');
      expect(retried.results.single['outcome'], 'created');
      expect((retried.results.single['resource']! as Json)['id'], url(id));
      expect(o.bd.writes.where((call) => call.first == 'create'), hasLength(1));
      final again = await human(store!, [
        'list',
        '--all',
        '--flat',
        '--limit',
        '0',
        '--external-ref=$ref',
        '--json',
      ]);
      expect(again, hasLength(1));
      expect(((again! as List<Object?>).single! as Json)['metadata'], {
        'k': 'v',
      });
    },
  );

  group('claims and releases over bd', () {
    List<String> claim(String id) => ['update', '--claim', '--json', '--', id];
    List<String> unclaim(String actor, String id) => [
      'unclaim',
      '--if-assignee=$actor',
      '--json',
      '--',
      id,
    ];

    test('of two actors that claim one bead, one holds it and the other fails '
        "in bd's words", () async {
      final a = await open(actor: 'station-a');
      if (a == null) return;
      final b = await open(actor: 'station-b');
      if (b == null) return;
      final id = await humanCreate(store!, 'contended');
      await a.authority.refresh();
      await b.authority.refresh();
      final receipts = await Future.wait([
        update(a.authority, id, _claimFor('station-a'), key: 'claim'),
        update(b.authority, id, _claimFor('station-b'), key: 'claim'),
      ]);
      final statuses = [for (final receipt in receipts) receipt.status];
      expect(
        statuses,
        unorderedEquals(['completed', 'failed']),
        reason: '${[for (final receipt in receipts) receipt.json]}',
      );
      final aWon = statuses.first == 'completed';
      final winner = aWon ? 'station-a' : 'station-b';
      final (loser, loserName, lost) = aWon
          ? (b, 'station-b', receipts.last)
          : (a, 'station-a', receipts.first);
      expect(lost.problem!['title'], 'bd refused the write');
      expect(
        lost.problem!['detail'],
        isA<String>().having((detail) => detail, 'bd text', isNotEmpty),
      );
      final row = await humanRow(id);
      expect(row['assignee'], winner);
      expect(row['status'], 'in_progress');

      // Two commits that collide may end in bd's text for exhausted retries;
      // a claim made once the other stands is always told who holds it.
      final again = await update(
        loser.authority,
        id,
        _claimFor(loserName),
        key: 'claim-again',
      );
      expect(again.status, 'failed', reason: '${again.json}');
      expect(again.problem!['title'], 'bd refused the write');
      expect(
        again.problem!['detail'],
        contains('issue already claimed by $winner'),
      );
      expect(loser.bd.writes.last, claim(id));
      expect((await humanRow(id))['assignee'], winner);
    });

    test('an in_progress bead with no assignee is claimed, its holder repeats '
        'the claim, and a release leaves it open with no assignee', () async {
      final o = await open(actor: 'station-a');
      if (o == null) return;
      final id = await humanCreate(store!, 'abandoned');
      await human(store!, [
        'update',
        '--status=in_progress',
        '--json',
        '--',
        id,
      ]);
      await o.authority.refresh();
      final claimed = await update(
        o.authority,
        id,
        _claimFor('station-a'),
        key: 'claim-abandoned',
      );
      expect(claimed.status, 'completed', reason: '${claimed.json}');
      final writes = [
        [
          'update',
          '--status=open',
          '--if-assignee=',
          '--if-status=in_progress',
          '--json',
          '--',
          id,
        ],
        claim(id),
      ];
      expect(o.bd.writes, writes);
      final held = await humanRow(id);
      expect(held['assignee'], 'station-a');
      expect(held['status'], 'in_progress');

      final repeated = await update(
        o.authority,
        id,
        _claimFor('station-a'),
        key: 'claim-repeated',
      );
      expect(repeated.status, 'completed', reason: '${repeated.json}');
      expect(o.bd.writes, [...writes, claim(id)]);

      final released = await update(
        o.authority,
        id,
        _release,
        key: 'release-mine',
      );
      expect(released.status, 'completed', reason: '${released.json}');
      expect(o.bd.writes, [...writes, claim(id), unclaim('station-a', id)]);
      final row = await humanRow(id);
      expect(row['status'], 'open');
      expect(row['assignee'] ?? '', isEmpty);
    });

    test('a release by an actor whose bead another has since claimed fails '
        "and leaves the other's claim", () async {
      final a = await open(actor: 'station-a');
      if (a == null) return;
      final b = await open(actor: 'station-b');
      if (b == null) return;
      final id = await humanCreate(store!, 'reclaimed');
      await a.authority.refresh();
      final first = await update(
        a.authority,
        id,
        _claimFor('station-a'),
        key: 'first-holder',
      );
      expect(first.status, 'completed', reason: '${first.json}');
      await human(store!, ['unclaim', '--force', '--json', '--', id]);
      final second = await update(
        b.authority,
        id,
        _claimFor('station-b'),
        key: 'second-holder',
      );
      expect(second.status, 'completed', reason: '${second.json}');

      await a.authority.refresh();
      expect(
        (await a.authority.readBead(url(id))).properties['assignee'],
        'station-b',
      );
      final refused = await update(
        a.authority,
        id,
        _release,
        key: 'late-release',
      );
      expect(refused.status, 'failed', reason: '${refused.json}');
      expect(refused.problem!['title'], 'bd refused the write');
      expect(
        refused.problem!['detail'],
        allOf(contains('assignee mismatch'), contains('station-b')),
      );
      expect(a.bd.writes.last, unclaim('station-a', id));
      final row = await humanRow(id);
      expect(row['assignee'], 'station-b');
      expect(row['status'], 'in_progress');
    });

    test('a late release after a narrow read leaves the later holder\'s '
        'claim', () async {
      Future<_Opened?> station(String actor) => open(
        actor: actor,
        interval: const Duration(hours: 1),
        confirmInterval: const Duration(milliseconds: 100),
      );
      final a = await station('station-a');
      if (a == null) return;
      final b = await station('station-b');
      if (b == null) return;
      final id = await humanCreate(store!, 'reclaimed narrowly');
      final first = await update(
        a.authority,
        id,
        _claimFor('station-a'),
        key: 'first',
      );
      expect(first.status, 'completed', reason: '${first.json}');
      await human(store!, ['unclaim', '--force', '--json', '--', id]);
      final second = await update(
        b.authority,
        id,
        _claimFor('station-b'),
        key: 'second',
      );
      expect(second.status, 'completed', reason: '${second.json}');

      final from = a.bd.calls.length;
      final refused = await update(a.authority, id, _release, key: 'late');
      expect(refused.status, 'failed', reason: '${refused.json}');
      expect(refused.problem!['title'], 'bd refused the write');
      expect(
        refused.problem!['detail'],
        allOf(contains('assignee mismatch'), contains('station-b')),
      );
      expect(a.bd.calls.sublist(from), [
        bdListArgumentsOf([id]),
        ['unclaim', '--if-assignee=station-a', '--json', '--', id],
      ]);
      expect(
        (await a.authority.readBead(url(id))).properties['assignee'],
        'station-b',
      );
      final row = await humanRow(id);
      expect(row['assignee'], 'station-b');
      expect(row['status'], 'in_progress');
    });
  });

  group('leases over bd', () {
    /// Ages the lease of the claim of [id] by the test's own hand, to have
    /// lapsed [ago] or, when null, in the year 2000: bd's lease lasts five
    /// minutes and no flag shortens it. The authority itself never touches
    /// bd's tables.
    Future<void> lapse(String id, {Duration? ago}) async {
      final at = ago == null
          ? '2000-01-01 00:00:00'
          : DateTime.now()
                .toUtc()
                .subtract(ago)
                .toIso8601String()
                .substring(0, 19)
                .replaceFirst('T', ' ');
      final answer = await human(store!, [
        'sql',
        '--json',
        "UPDATE leases SET lease_expires_at = '$at' WHERE issue_id = '$id'",
      ]);
      expect((answer! as Json)['rows_affected'], 1, reason: '$answer');
    }

    /// Claims a new bead titled [title] for the actor of [o]; its id.
    Future<String> claimed(_Opened o, String title) async {
      final id = await humanCreate(store!, title);
      await o.authority.refresh();
      final receipt = await update(
        o.authority,
        id,
        _claimFor(o.bd.actor),
        key: 'claim-$id',
      );
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      return id;
    }

    Matcher lost(String text) => isA<BdClaimLost>().having(
      (it) => it.message,
      'message',
      contains(text),
    );

    Matcher reclaimed(List<BdLapsedClaim> claims) => isA<BdReclaimed>()
        .having((it) => it.claims, 'claims', claims)
        .having((it) => it.unread, 'unread', isNull);

    test('a renewal moves the lease of its holder and is lost for anybody '
        'else', () async {
      final a = await open(actor: 'renewer-a');
      if (a == null) return;
      final b = await open(actor: 'renewer-b');
      if (b == null) return;
      final id = await claimed(a, 'renewed');
      await lapse(id);
      expect(await a.authority.renewClaim(id), isA<BdClaimRenewed>());
      expect(
        await a.authority.reclaimLapsed(
          grace: Duration.zero,
          holders: {'renewer-a'},
          startWithin: const Duration(minutes: 1),
        ),
        reclaimed([]),
      );
      final row = await humanRow(id);
      expect(row['assignee'], 'renewer-a');
      expect(row['status'], 'in_progress');

      // Only these words: bd 1.4.2 puts others before them.
      expect(
        await b.authority.renewClaim(id),
        lost('already claimed by renewer-a'),
      );
      final unclaimed = await humanCreate(store!, 'unclaimed');
      expect(await a.authority.renewClaim(unclaimed), lost('not claimable'));
      final closed = await update(a.authority, id, [
        {'op': 'replace', 'path': '/status', 'value': 'closed'},
        {'op': 'add', 'path': '/close_reason', 'value': 'done'},
      ], key: 'close-renewed');
      expect(closed.status, 'completed', reason: '${closed.json}');
      expect(await a.authority.renewClaim(id), lost('not claimable'));
    });

    test('a take-back takes the lapsed claim of a named holder and leaves '
        'every other', () async {
      final a = await open(actor: 'lapsed-a');
      if (a == null) return;
      final b = await open(actor: 'lapsed-b');
      if (b == null) return;
      final station = await open(actor: 'lapsed-station');
      if (station == null) return;
      final lapsed = await claimed(a, 'lapsed and named');
      final live = await claimed(a, 'live and named');
      final recent = await claimed(a, 'lapsed by less than the grace');
      final unnamed = await claimed(b, 'lapsed and not named');
      await lapse(lapsed);
      await lapse(unnamed);
      await lapse(recent, ago: const Duration(minutes: 1));
      expect(
        await station.authority.reclaimLapsed(
          grace: const Duration(minutes: 5),
          holders: {'lapsed-a'},
          startWithin: const Duration(minutes: 1),
        ),
        reclaimed([(id: lapsed, previousOwner: 'lapsed-a')]),
      );
      final served = (await station.authority.readBead(url(lapsed))).properties;
      expect(served['status'], 'open');
      expect(served['assignee'] ?? '', isEmpty);
      final row = await humanRow(lapsed);
      expect(row['status'], 'open');
      expect(row['assignee'] ?? '', isEmpty);
      for (final (id, holder) in [
        (live, 'lapsed-a'),
        (recent, 'lapsed-a'),
        (unnamed, 'lapsed-b'),
      ]) {
        final left = await humanRow(id);
        expect(left['status'], 'in_progress', reason: id);
        expect(left['assignee'], holder, reason: id);
      }

      // Its lease had lapsed all the same: only the grace kept the claim.
      expect(
        await station.authority.reclaimLapsed(
          grace: Duration.zero,
          holders: {'lapsed-a'},
          startWithin: const Duration(minutes: 1),
        ),
        reclaimed([(id: recent, previousOwner: 'lapsed-a')]),
      );
    });
  });
}
