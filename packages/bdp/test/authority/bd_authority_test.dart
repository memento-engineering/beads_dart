// The bd authority over a bd that answers from memory: no bd runs, so every
// read, refusal and argv here holds on a host without bd.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bdp/bd.dart';
import 'package:bdp/bdp.dart';
import 'package:bdp/src/authority/bd/bd_rows.dart';
import 'package:bdp/src/authority/bd/bd_writes.dart'
    show
        bdGateTakenTitle,
        bdMetadataFileArgument,
        bdMovedTitle,
        bdNoWriteTitle,
        bdPatchTitle,
        bdRefTakenTitle,
        bdRejectedTitle,
        bdStoodTitle,
        bdUnansweredTitle,
        bdUnconfirmedTitle,
        bdUnrunTitle;
import 'package:bdp/src/authority/identity.dart' show ScopeAddress;
import 'package:test/test.dart';

import '../support/fake_bd.dart';
import '../support/scope.dart';

/// An authority over [bd] that reads only when a test asks it to.
Future<BdScopeAuthority> _open(
  FakeBd bd, {
  int changes = 65536,
  Duration interval = const Duration(hours: 1),
  Duration within = const Duration(seconds: 10),
  TestClock? clock,
}) => BdScopeAuthority.open(
  bd: bd,
  scope: scope,
  interval: interval,
  within: within,
  changes: changes,
  clock: (clock ?? TestClock()).call,
);

String _bead(String id) => '${scope}beads/$id';

/// An authority over [bd] that reads only when a write asks it to, and gives
/// up on a write its reads do not show within 30 ms.
Future<BdScopeAuthority> _quick(FakeBd bd) => BdScopeAuthority.open(
  bd: bd,
  scope: scope,
  interval: const Duration(hours: 1),
  confirmInterval: const Duration(milliseconds: 5),
  within: const Duration(milliseconds: 30),
  clock: TestClock().call,
);

/// The message of a call the CLI killed.
const _killedMessage =
    'ran past 0:01:00.000000 and a drain of 0:00:05.000000, and was killed';

/// The message of a call whose answer the CLI could not read.
const _garbledMessage =
    'printed text that is not UTF-8: Unexpected extension byte';

/// The failure of a call of [verb] that may have run.
BdFailure _killed(String verb, [String message = _killedMessage]) =>
    BdFailure(verb, message, mayHaveRun: true);

/// What the failed [receipt] was, once its schema holds.
({BdWriteFailure kind, String message, String? instance}) _failureOf(
  AuthorityReceipt receipt,
) {
  expect(receipt.status, 'failed', reason: '${receipt.json}');
  expectSchema(receipt.json, 'mutationReceipt');
  return bdWriteFailureOf(ProblemDetails.fromJson(receipt.problem));
}

/// The path an argument of bd's metadata file form names, or null when it is
/// not one.
String? _metadataPath(String argument) =>
    argument.startsWith(bdMetadataFileArgument)
    ? argument.substring(bdMetadataFileArgument.length)
    : null;

/// An argument of bd's metadata file form naming an absolute path.
final _fileArgument = isA<String>().having(
  (argument) => switch (_metadataPath(argument)) {
    final path? => File(path).isAbsolute,
    null => false,
  },
  'a --metadata=@ naming an absolute path',
  isTrue,
);

TypeMatcher<AuthorityProblem> _problem(String code) =>
    isA<AuthorityProblem>().having((problem) => problem.code, 'code', code);

/// The change groups committed after [checkpoint].
List<Json> _groupsAfter(BdScopeAuthority authority, String checkpoint) =>
    groupsOf(authority.changePage(after: checkpoint));

String _head(BdScopeAuthority authority) =>
    authority.changePage(startNow: true).body['after']! as String;

void main() {
  group('bd explains a failure', () {
    test('from the envelope on stdout first, then one on stderr, then '
        'stderr text, then stdout text', () {
      expect(
        bdExplain(
          BdOutput(
            exitCode: 1,
            stdout: jsonEncode({
              'error': '1 of 1 issues failed to update',
              'failed': [
                {'id': 't-1', 'error': 'issue not found'},
              ],
            }),
            stderr: 'noise',
          ),
        ),
        '1 of 1 issues failed to update: issue not found',
      );
      expect(
        bdExplain(
          BdOutput(
            exitCode: 1,
            stdout: 'plain',
            stderr: 'Issue t-1 not found\n${jsonEncode({'error': 'boom'})}',
          ),
        ),
        'boom',
      );
      expect(
        bdExplain(const BdOutput(exitCode: 1, stdout: 'out', stderr: ' err ')),
        'err',
      );
      expect(bdExplain(const BdOutput(exitCode: 1, stdout: ' out ')), 'out');
      expect(
        bdExplain(const BdOutput(exitCode: 3)),
        'bd exited 3 and printed nothing',
      );
    });

    test('an argument holding NUL is refused before anything runs', () {
      final cli = BdProcessCli(
        executable: '/nonexistent/bd',
        workspace: '/nonexistent',
        actor: 'test',
      );
      expect(
        () => cli.run(['update', '--notes=a\u0000b', '--', 't-1']),
        throwsArgumentError,
      );
    });

    test('the process environment holds the store, the actor and the '
        'allowlist, and nothing else', () {
      final cli = BdProcessCli(
        executable: 'bd',
        workspace: '/store',
        actor: 'someone',
      );
      expect(cli.environment['BEADS_DIR'], '/store/.beads');
      expect(cli.environment['BEADS_ACTOR'], 'someone');
      expect(cli.environment['BD_NON_INTERACTIVE'], '1');
      expect(
        cli.environment.keys.toSet().difference({
          ...BdProcessCli.environmentAllowlist,
          'BEADS_DIR',
          'BEADS_ACTOR',
          'BD_NON_INTERACTIVE',
          'NO_COLOR',
        }),
        isEmpty,
      );
    });
  });

  group('a read is projected', () {
    test('the text fields are carried as one group: a read whose rows hold '
        'titles carries description, design, acceptance_criteria and notes '
        'as empty text on every bead', () {
      final read = projectBdRows([
        {'id': 't-1', 'title': 'one', 'dependency_count': 0},
        {'id': 't-2', 'title': 'two'},
      ]);
      for (final id in ['t-1', 't-2']) {
        for (final field in [
          'description',
          'design',
          'acceptance_criteria',
          'notes',
        ]) {
          expect(read.beads[id]![field], '', reason: '$id $field');
        }
      }
      expect(read.beads['t-1']!['title'], 'one');
      expect(read.beads['t-2']!['title'], 'two');
    });

    test('a read whose rows hold no text field carries none of the text '
        'fields', () {
      final read = projectBdRows([
        {'id': 't-1'},
        {'id': 't-2', 'status': 'open'},
      ]);
      for (final id in ['t-1', 't-2']) {
        for (final field in bdTextFields) {
          expect(
            read.beads[id]!.containsKey(field),
            isFalse,
            reason: '$id $field',
          );
        }
      }
    });

    test('every other field bd omits when empty is carried only when some '
        'row of the same read holds a value for it, beside the carried text '
        'fields', () {
      final read = projectBdRows([
        {'id': 't-1', 'title': 'one', 'dependency_count': 0},
        {'id': 't-2', 'title': 'two'},
      ]);
      for (final id in ['t-1', 't-2']) {
        final bead = read.beads[id]!;
        for (final field in [
          'external_ref',
          'await_id',
          'close_reason',
          'metadata',
        ]) {
          expect(bead.containsKey(field), isFalse, reason: '$id $field');
        }
        expect(bead.containsKey('title'), isTrue);
        expect(bead.containsKey('design'), isTrue);
      }
      final evidenced = projectBdRows([
        {
          'id': 't-1',
          'title': 'one',
          'metadata': {'k': 1},
          'close_reason': 'done',
        },
        {'id': 't-2', 'title': 'two'},
      ]);
      final second = evidenced.beads['t-2']!;
      expect(second['metadata'], isEmpty);
      expect(second.containsKey('close_reason'), isTrue);
      expect(second['close_reason'], isNull);
      for (final id in ['t-1', 't-2']) {
        expect(evidenced.beads[id]!.containsKey('external_ref'), isFalse);
        expect(evidenced.beads[id]!.containsKey('await_id'), isFalse);
      }
    });

    test('a text field a row holds is carried unchanged, and the other beads '
        'of the read hold it as empty text', () {
      final read = projectBdRows([
        {'id': 't-1', 'title': 'one', 'design': 'kept design', 'notes': 'kept'},
        {'id': 't-2', 'title': 'two'},
        {'id': 't-3', 'design': 'only'},
      ]);
      expect(read.beads['t-1']!['design'], 'kept design');
      expect(read.beads['t-1']!['notes'], 'kept');
      expect(read.beads['t-2']!['design'], '');
      expect(read.beads['t-2']!['notes'], '');
      expect(read.beads['t-3']!['design'], 'only');
      expect(read.beads['t-3']!['title'], '');
    });

    test('dependencies are carried as none only when bd counts none, and '
        'each one is a dependency of its holder', () {
      final read = projectBdRows([
        {'id': 't-1', 'dependency_count': 0},
        {'id': 't-2', 'dependency_count': 2},
        {
          'id': 't-3',
          'dependencies': [
            {'issue_id': 't-3', 'depends_on_id': 't-1', 'type': 'blocks'},
          ],
        },
      ]);
      expect(read.beads['t-1']!['dependencies'], isEmpty);
      expect(read.beads['t-2']!.containsKey('dependencies'), isFalse);
      expect(read.beads['t-3']!['dependencies'], [
        {'depends_on_id': 't-1', 'type': 'blocks'},
      ]);
      expect(read.dependencies, [
        (holder: 't-3', type: 'blocks', target: 't-1'),
      ]);
    });

    test('a row that is no object or names no bead refuses the whole read, '
        'naming its index', () {
      expect(
        () => projectBdRows([
          {'id': 't-1'},
          {'title': 'nameless'},
        ]),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'bd list row 1 names no bead',
          ),
        ),
      );
      expect(() => projectBdRows(['t-1']), throwsFormatException);
    });

    test('a read where some row holds labels carries labels on every bead, '
        'a row without them as an empty list', () {
      final read = projectBdRows([
        {
          'id': 't-1',
          'labels': ['grid.approved', 'provides:cap'],
        },
        {'id': 't-2'},
        {'id': 't-3', 'labels': <Object?>[]},
        {'id': 't-4', 'labels': null},
      ]);
      expect(read.beads['t-1']!['labels'], ['grid.approved', 'provides:cap']);
      expect(read.beads['t-1']!['labels'], isA<List<String>>());
      for (final id in ['t-2', 't-3', 't-4']) {
        final bead = read.beads[id]!;
        expect(bead.containsKey('labels'), isTrue, reason: id);
        expect(bead['labels'], isA<List<Object?>>(), reason: id);
        expect(bead['labels'], isEmpty, reason: id);
      }
    });

    test('a read where no row holds a label carries labels on no bead', () {
      final read = projectBdRows([
        {'id': 't-1', 'title': 'one'},
        {'id': 't-2', 'labels': <Object?>[]},
      ]);
      for (final id in ['t-1', 't-2']) {
        expect(read.beads[id]!.containsKey('labels'), isFalse, reason: id);
      }
    });

    test('a row whose labels are not a list of non-empty text refuses the '
        'whole read, naming its index', () {
      final malformed = <Object?>[
        'x',
        {'a': 'b'},
        [1],
        [''],
        ['ok', null],
      ];
      for (final labels in malformed) {
        for (final first in <Map<String, Object?>>[
          {
            'id': 't-1',
            'labels': ['ok'],
          },
          {'id': 't-1'},
        ]) {
          expect(
            () => projectBdRows([
              first,
              {'id': 't-2', 'labels': labels},
            ]),
            throwsA(
              isA<FormatException>().having(
                (error) => error.message,
                'message',
                'bd list row 1 holds labels that are not a list of non-empty '
                    'text',
              ),
            ),
            reason: '$labels after $first',
          );
        }
      }
    });

    test('the labels evidence is taken afresh on every read', () {
      final first = projectBdRows([
        {
          'id': 't-1',
          'labels': ['a'],
        },
      ]);
      expect(first.beads['t-1']!['labels'], ['a']);
      final second = projectBdRows([
        {'id': 't-1'},
      ]);
      expect(second.beads['t-1']!.containsKey('labels'), isFalse);
    });

    test('rows are projected under the evidence given in place of their '
        'own', () {
      const rows = <Object?>[
        {'id': 't-1'},
      ];
      final every = projectBdRows(
        rows,
        evidence: {bdTextEvidence, ...bdOptionalFields, 'metadata', 'labels'},
      ).beads['t-1']!;
      for (final field in bdTextFields) {
        expect(every[field], '', reason: field);
      }
      for (final field in bdOptionalFields) {
        expect(every.containsKey(field), isTrue, reason: field);
        expect(every[field], isNull, reason: field);
      }
      expect(every['metadata'], <String, Object?>{});
      expect(every['labels'], isEmpty);
      final none = projectBdRows(rows, evidence: {}).beads['t-1']!;
      expect(none, {'id': 't-1'});
      expect(projectBdRows(rows).beads['t-1'], {'id': 't-1'});
      final own = projectBdRows([
        {'id': 't-1', 'title': 'one'},
      ]).beads['t-1']!;
      expect(own['notes'], '');
      expect(own.containsKey('labels'), isFalse);
    });

    test('the arguments of a narrow read hold one --id naming every bead', () {
      expect(bdListArgumentsOf(['t-2', 't-1']), [
        ...bdListArguments,
        '--id=t-2,t-1',
      ]);
    });
  });

  group('the bd authority reads', () {
    late FakeBd bd;
    late BdScopeAuthority authority;

    setUp(() async {
      bd = FakeBd()
        ..add('t-1', title: 'first')
        ..add(
          't-2',
          title: 'second',
          also: {
            'dependency_count': 1,
            'dependencies': [
              {'issue_id': 't-2', 'depends_on_id': 't-1', 'type': 'blocks'},
              {
                'issue_id': 't-2',
                'depends_on_id': 'external:proj:cap',
                'type': 'related',
              },
            ],
          },
        );
      authority = await _open(bd);
    });

    tearDown(() => authority.close());

    test('reads the store only by whole lists and one config read of '
        'events-journal, and never runs bd version', () {
      const setting = ['config', 'get', 'events-journal', '--json'];
      expect(bd.calls.where((call) => call.join(' ') == setting.join(' ')), [
        setting,
      ]);
      expect(
        bd.calls.where((call) => call.join(' ') != setting.join(' ')),
        allOf(isNotEmpty, everyElement(bdListArguments)),
      );
      expect(bd.calls.where((call) => call.first == 'version'), isEmpty);
    });

    test('opens and serves the store over a bd whose version fails', () async {
      final versionless = FakeBd()
        ..add('t-1', title: 'first')
        ..intercept = (arguments) => arguments.first == 'version'
            ? const BdOutput(
                exitCode: 1,
                stdout: '{"error": "no version here"}',
              )
            : null;
      final served = await _open(versionless);
      addTearDown(served.close);
      final properties =
          served.resource(_bead('t-1')).body['properties']! as Json;
      expect(properties['title'], 'first');
      expect(
        versionless.calls.where((call) => call.first == 'version'),
        isEmpty,
      );
    });

    test('serves each bead under the bead Type, its issue type a property, '
        'and each dependency as a Link', () {
      final record = authority.resource(_bead('t-2')).body;
      expect(record['type'], '${scope}types/bead');
      expect((record['properties']! as Json)['issue_type'], 'task');
      final links =
          authority.collection(AuthorityResourceKind.link).body['items']!
              as List<Object?>;
      expect(links.cast<Json>().map((link) => link['target']), [
        _bead('t-1'),
        'urn:bd:external%3Aproj%3Acap',
      ]);
      expect((links.first! as Json)['id'], '${scope}links/t-2/blocks/t-1');
      expect(
        (authority.typeInventory().body['items']! as List<Object?>)
            .cast<Json>()
            .map((type) => type['id']),
        containsAll([
          '${scope}types/bead',
          '${scope}types/dependency/blocks',
          '${scope}types/dependency/related',
        ]),
      );
    });

    group('a dependency target as one segment of its Link', () {
      /// An authority over `t-1` and a `t-2` that `blocks`-depends on each of
      /// [targets].
      Future<BdScopeAuthority> depending(List<String> targets) async {
        final own = FakeBd()
          ..add('t-1', title: 'first')
          ..add(
            't-2',
            title: 'second',
            also: {
              'dependency_count': targets.length,
              'dependencies': [
                for (final target in targets)
                  {
                    'issue_id': 't-2',
                    'depends_on_id': target,
                    'type': 'blocks',
                  },
              ],
            },
          );
        final opened = await _open(own);
        addTearDown(opened.close);
        return opened;
      }

      List<Json> linksOf(BdScopeAuthority opened) =>
          (opened.collection(AuthorityResourceKind.link).body['items']!
                  as List<Object?>)
              .cast<Json>();

      Json propertiesOf(BdScopeAuthority opened, String id) =>
          opened.resource(_bead(id)).body['properties']! as Json;

      test('one that holds a slash is served with its bead, and another bead '
          'of the read is served and written', () async {
        const target = 'external:beads_dart:bdp/bdd-4ax';
        final opened = await depending([target]);
        expect(propertiesOf(opened, 't-2')['dependencies'], [
          {'depends_on_id': target, 'type': 'blocks'},
        ]);
        final id =
            '${scope}links/t-2/blocks/'
            'external%253Abeads_dart%253Abdp%252Fbdd-4ax';
        final link = linksOf(opened).single;
        expect(link['id'], id);
        expect(link['target'], 'urn:bd:external%3Abeads_dart%3Abdp%2Fbdd-4ax');
        expect(opened.resource(id).body['id'], id);
        expect(propertiesOf(opened, 't-1')['title'], 'first');
        final receipt = await opened.mutate('update-bead-properties', {
          'bead': _bead('t-1'),
          'change': [
            {'op': 'replace', 'path': '/status', 'value': 'in_progress'},
          ],
        }, idempotencyKey: 'k1');
        expect(receipt.status, 'completed', reason: '${receipt.json}');
        expect(propertiesOf(opened, 't-1')['status'], 'in_progress');
      });

      test('one that holds a separator, a control character or a percent sign '
          'has a canonical identity no other target has', () async {
        const segments = {
          'a/b': 'a%252Fb',
          'a%2Fb': 'a%25252Fb',
          r'a\b': 'a%255Cb',
          'a%b': 'a%2525b',
          'a\u0000b': 'a%2500b',
          'a\u001Fb': 'a%251Fb',
          'a\u007Fb': 'a%257Fb',
        };
        final opened = await depending([...segments.keys]);
        final ids = [for (final link in linksOf(opened)) link['id']! as String];
        expect(
          ids,
          unorderedEquals([
            for (final segment in segments.values)
              '${scope}links/t-2/blocks/$segment',
          ]),
        );
        for (final id in ids) {
          expect(
            ScopeAddress.idPathProblem(id.substring('${scope}links/'.length)),
            isNull,
            reason: id,
          );
        }
      });

      test('one that holds none of them is percent-encoded once', () async {
        final opened = await depending(['t-1', 'external:genesis:genesis-b61']);
        expect(
          {for (final link in linksOf(opened)) link['id']: link['target']},
          {
            '${scope}links/t-2/blocks/t-1': _bead('t-1'),
            '${scope}links/t-2/blocks/external%3Agenesis%3Agenesis-b61':
                'urn:bd:external%3Agenesis%3Agenesis-b61',
          },
        );
      });
    });

    test('discovery validates as Transactional and advertises one '
        'operation per transaction', () {
      final discovery = authority.discoveryDocument().body;
      expectSchema(discovery, 'transactionalDiscovery');
      final limits = discovery['limits']! as Json;
      expect(limits['transaction'], {'operations': 1});
      expect(limits['page'], {'defaultItems': 50, 'maximumItems': 200});
    });

    test('keeps a snapshot\'s handle for the lifetime it was opened with, '
        'and advertises it', () async {
      Object? lifetimeOf(BdScopeAuthority opened) =>
          ((opened.discoveryDocument().body['limits']! as Json)['retention']!
              as Json)['maximumSnapshotLifetime'];
      final brief = await BdScopeAuthority.open(
        bd: bd,
        scope: scope,
        interval: const Duration(hours: 1),
        snapshotLifetime: const Duration(seconds: 1),
      );
      addTearDown(brief.close);
      expect(lifetimeOf(brief), 'PT1S');
      expect(lifetimeOf(authority), 'PT300S');
    });

    test('an edit between polls arrives as exactly one change group, and an '
        'unchanged poll commits none', () async {
      final mark = _head(authority);
      await authority.refresh();
      expect(_groupsAfter(authority, mark), isEmpty);
      bd.row('t-1')['title'] = 'edited';
      bd.add('t-3');
      await authority.refresh();
      final groups = _groupsAfter(authority, mark);
      expect(groups, hasLength(1));
      expect(
        (groups.single['changes']! as List<Object?>).cast<Json>().map(
          (change) => (change['resource']! as Json)['id'],
        ),
        unorderedEquals([_bead('t-1'), _bead('t-3')]),
      );
      await authority.refresh();
      expect(_groupsAfter(authority, mark), hasLength(1));
    });

    test('a group is dated by the instant its read returned', () async {
      final clock = TestClock();
      final dated = await _open(bd, clock: clock);
      addTearDown(dated.close);
      final mark = _head(dated);
      clock.now = DateTime.utc(2026, 10, 26, 9, 30);
      bd.row('t-1')['title'] = 'later';
      await dated.refresh();
      final group = _groupsAfter(dated, mark).single;
      expect(
        (group['events']! as List<Object?>).cast<Json>().first['time'],
        '2026-10-26T09:30:00Z',
      );
    });

    test('a bead that leaves a read is tombstoned, and withheld if bd '
        'serves its id again', () async {
      final row = bd.row('t-1');
      bd.rows.remove(row);
      bd.row('t-2')
        ..remove('dependencies')
        ..['dependency_count'] = 0;
      await authority.refresh();
      expect(
        () => authority.resource(_bead('t-1')),
        throwsA(_problem('resource-not-found')),
      );
      bd.rows.add(row);
      await authority.refresh();
      expect(
        () => authority.resource(_bead('t-1')),
        throwsA(_problem('resource-not-found')),
      );
      expect(authority.resource(_bead('t-2')).body, isNotNull);
    });

    for (final (name, refuse) in <(String, void Function(FakeBd))>[
      (
        'a bd list that fails',
        (bd) => bd.intercept = (arguments) => arguments.first == 'list'
            ? BdOutput(exitCode: 1, stdout: jsonEncode({'error': 'down'}))
            : null,
      ),
      ('a row naming no bead', (bd) => bd.rows.add({'title': 'nameless'})),
      (
        'more changes than the bound',
        (bd) {
          for (var i = 0; i < 7; i++) {
            bd.add('t-9$i');
          }
        },
      ),
    ]) {
      test('$name applies nothing, and every Resource, collection, '
          'incident-link, snapshot, Event Source and changefeed read is '
          'temporarily unavailable until the next whole read', () async {
        final bounded = await _open(bd, changes: 6);
        addTearDown(bounded.close);
        final mark = _head(bounded);
        final before = bounded.resource(_bead('t-1')).body;
        refuse(bd);
        bd.row('t-1')['title'] = 'unseen';
        await bounded.refresh();
        final reads = <Object? Function()>[
          () => bounded.resource(_bead('t-1')),
          () => bounded.collection(AuthorityResourceKind.bead),
          () => bounded.incidentLinkPage(_bead('t-1')),
          () => bounded.snapshotDocument(),
          () => bounded.events(),
          () => bounded.events(resource: _bead('t-1')),
          () => bounded.changePage(after: mark),
        ];
        for (final read in reads) {
          expect(read, throwsA(_problem('temporarily-unavailable')));
        }
        await expectLater(
          bounded.readBead(_bead('t-1')),
          throwsA(
            isA<BdpProblemException>().having(
              (e) => e.problem.code,
              'code',
              'temporarily-unavailable',
            ),
          ),
        );
        expect(bounded.discoveryDocument().body, isNotNull);
        expect(bounded.typeInventory().body, isNotNull);
        bd
          ..intercept = null
          ..rows.removeWhere((row) => row['id'] == null)
          ..rows.removeWhere((row) => (row['id']! as String).startsWith('t-9'));
        bd.row('t-1')['title'] = 'first';
        await bounded.refresh();
        expect(bounded.resource(_bead('t-1')).body, before);
        expect(_groupsAfter(bounded, mark), isEmpty);
      });
    }

    test('an empty list is an empty Scope only when the control query '
        'returns rows', () async {
      final empty = FakeBd();
      final served = await _open(empty);
      addTearDown(served.close);
      expect(
        served.collection(AuthorityResourceKind.bead).body['items'],
        isEmpty,
      );
      expect(empty.calls.last, bdControlArguments);
      final unread = FakeBd()..config = {};
      final refused = await _open(unread);
      addTearDown(refused.close);
      expect(
        () => refused.collection(AuthorityResourceKind.bead),
        throwsA(_problem('temporarily-unavailable')),
      );
    });

    test('a live follow stays open while a read is refused and delivers '
        'the next whole read', () async {
      final groups = <ChangeGroup>[];
      final follow = authority.follow(
        ChangefeedStart.now(),
        (group) async => groups.add(group),
      );
      addTearDown(follow.cancel);
      bd.intercept = (arguments) =>
          arguments.first == 'list' ? const BdOutput(exitCode: 1) : null;
      await authority.refresh();
      bd
        ..intercept = null
        ..row('t-1')['title'] = 'after';
      await authority.refresh();
      await pumpEventQueue();
      expect(groups, hasLength(1));
    });
  });

  group('the bd authority reads only the beads asked for', () {
    late FakeBd bd;
    late BdScopeAuthority authority;
    late TestClock clock;

    Map<String, Object?> blocks(String holder, String target) => {
      'issue_id': holder,
      'depends_on_id': target,
      'type': 'blocks',
    };

    void depend(Row row, List<String> targets) => row
      ..['dependencies'] = [
        for (final target in targets) blocks(row['id']! as String, target),
      ]
      ..['dependency_count'] = targets.length;

    setUp(() async {
      clock = TestClock();
      bd = FakeBd()
        ..add(
          't-1',
          title: 'first',
          also: {
            'description': 'd',
            'design': 'g',
            'acceptance_criteria': 'a',
            'notes': 'n',
            'external_ref': 'ref:1',
            'await_id': 'w',
            'close_reason': 'done',
            'metadata': {'k': 'v'},
            'labels': ['held'],
          },
        )
        ..add('t-2', title: 'second')
        ..add('t-3', title: 'third');
      depend(bd.row('t-3'), ['t-2']);
      authority = await _open(bd, clock: clock);
    });

    tearDown(() => authority.close());

    List<Object?> items(BdScopeAuthority over, AuthorityResourceKind kind) =>
        over.collection(kind).body['items']! as List<Object?>;

    Json properties(String id) =>
        authority.resource(_bead(id)).body['properties']! as Json;

    /// A second authority over the same store, as it is now.
    Future<BdScopeAuthority> twin() async {
      final other = await _open(bd, clock: clock);
      addTearDown(other.close);
      return other;
    }

    /// Reads [ids] on [authority] and the whole store on [other]; expects the
    /// two to serve the same and [authority] to have taken one whole read, and
    /// [narrowLists] narrow ones before it.
    Future<void> readsWhole(
      BdScopeAuthority other,
      List<String> ids, {
      required int narrowLists,
    }) async {
      final lists = bd.lists;
      final narrow = bd.narrow.length;
      await authority.refreshBeads(ids);
      expect(bd.lists, lists + 1, reason: 'one whole read');
      expect(bd.narrow, hasLength(narrow + narrowLists));
      await other.refresh();
      for (final kind in [
        AuthorityResourceKind.bead,
        AuthorityResourceKind.link,
      ]) {
        expect(items(authority, kind), items(other, kind), reason: '$kind');
      }
    }

    test('several beads are one --id and no beads run no list', () async {
      bd.row('t-1')['title'] = 'one';
      bd.row('t-2')['title'] = 'two';
      final lists = bd.lists;
      await authority.refreshBeads(['t-1', 't-2']);
      expect(bd.narrow, ['t-1,t-2']);
      expect(bd.calls.last, bdListArgumentsOf(['t-1', 't-2']));
      expect(properties('t-1')['title'], 'one');
      expect(properties('t-2')['title'], 'two');
      expect(bd.lists, lists);

      final calls = bd.calls.length;
      await authority.refreshBeads(const []);
      expect(bd.calls, hasLength(calls));

      Future<List<Object?>> ids(List<String> flags) async => [
        for (final row
            in (await bd.json([...bdListArguments, ...flags]))! as List)
          (row as Map<String, Object?>)['id'],
      ];
      expect(await ids(['--id=t-1', '--id=t-2']), ['t-2']);
      expect(await ids(['--id= t-1 ,,t-2']), ['t-1', 't-2']);
    });

    test('a whole read is taken when an id holds a comma', () async {
      final other = await twin();
      bd.add('t,4');
      await readsWhole(other, ['t,4'], narrowLists: 0);
    });

    test('a whole read is taken when an id is empty or holds NUL', () async {
      final other = await twin();
      bd.row('t-1')['title'] = 'edited';
      await readsWhole(other, [''], narrowLists: 0);
      bd.row('t-1')['title'] = 'again';
      await readsWhole(other, ['t-1', 't\u0000'], narrowLists: 0);
    });

    test('a whole read is taken when the last read was not taken', () async {
      final other = await twin();
      bd.intercept = (arguments) =>
          arguments.first == 'list' ? const BdOutput(exitCode: 1) : null;
      await authority.refresh();
      await other.refresh();
      bd
        ..intercept = null
        ..row('t-1')['title'] = 'edited';
      await readsWhole(other, ['t-1'], narrowLists: 0);
    });

    test('a whole read is taken when a bead asked for is gone', () async {
      final other = await twin();
      bd.remove('t-2');
      await readsWhole(other, ['t-2'], narrowLists: 1);
    });

    test('a whole read is taken when a row carries a field nothing '
        'evidenced', () async {
      bd.row('t-1').remove('await_id');
      await authority.refresh();
      final other = await twin();
      bd.row('t-2')['await_id'] = 'later';
      await readsWhole(other, ['t-2'], narrowLists: 1);
      expect(properties('t-1').containsKey('await_id'), isTrue);
    });

    test('a whole read is taken when the last value that evidenced a field is '
        'dropped', () async {
      final other = await twin();
      bd.row('t-1').remove('close_reason');
      await readsWhole(other, ['t-1'], narrowLists: 1);
      expect(properties('t-1').containsKey('close_reason'), isFalse);
    });

    test('a whole read is taken when the last of two narrow reads drops the '
        'last value that evidenced a field', () async {
      bd.row('t-2')['close_reason'] = 'also';
      await authority.refresh();
      final other = await twin();
      bd.row('t-1').remove('close_reason');
      final lists = bd.lists;
      await authority.refreshBeads(['t-1']);
      expect(bd.lists, lists);
      expect(properties('t-1')['close_reason'], isNull);
      expect(properties('t-1').containsKey('close_reason'), isTrue);
      bd.row('t-2').remove('close_reason');
      await readsWhole(other, ['t-2'], narrowLists: 1);
      expect(properties('t-1').containsKey('close_reason'), isFalse);
    });

    test('a whole read is taken when a row depends on a bead neither served '
        'nor answered', () async {
      final other = await twin();
      depend(bd.row('t-2'), ['external:proj:cap']);
      await readsWhole(other, ['t-2'], narrowLists: 1);
    });

    test('a whole read is taken when a new bead is one a served bead already '
        'depends on', () async {
      depend(bd.row('t-2'), ['t-9']);
      await authority.refresh();
      final other = await twin();
      bd.add('t-9');
      await readsWhole(other, ['t-9'], narrowLists: 0);
      expect(
        items(
          authority,
          AuthorityResourceKind.link,
        ).cast<Json>().map((link) => link['target']),
        contains(_bead('t-9')),
      );
    });

    test('a whole read is taken when bd fails the narrow list', () async {
      final other = await twin();
      bd.intercept = (arguments) =>
          arguments.any((argument) => argument.startsWith('--id='))
          ? const BdOutput(exitCode: 1)
          : null;
      bd.row('t-1')['title'] = 'edited';
      await readsWhole(other, ['t-1'], narrowLists: 1);
      expect(properties('t-1')['title'], 'edited');
    });

    test('a whole read is taken when the rows do not project', () async {
      final other = await twin();
      bd.row('t-2')['labels'] = [1];
      final lists = bd.lists;
      await authority.refreshBeads(['t-2']);
      expect(bd.lists, lists + 1);
      expect(bd.narrow, ['t-2']);
      await other.refresh();
      for (final over in [authority, other]) {
        expect(
          () => over.resource(_bead('t-2')),
          throwsA(_problem('temporarily-unavailable')),
        );
      }
    });

    test('an omitted field is served as the last whole read\'s evidence '
        'says', () async {
      bd.row('t-2')['priority'] = 0;
      final lists = bd.lists;
      await authority.refreshBeads(['t-2']);
      expect(properties('t-2')['priority'], 0);
      expect(properties('t-2')['notes'], '');
      expect(properties('t-2')['labels'], isEmpty);
      expect(properties('t-2')['metadata'], <String, Object?>{});
      expect(bd.lists, lists);

      final bare = FakeBd()
        ..add('t-1', title: '')
        ..add('t-2', title: '');
      final served = await _open(bare);
      addTearDown(served.close);
      bare.row('t-2')['priority'] = 0;
      await served.refreshBeads(['t-2']);
      final held = served.resource(_bead('t-2')).body['properties']! as Json;
      expect(held['priority'], 0);
      for (final field in ['title', 'notes', 'labels', 'metadata']) {
        expect(held.containsKey(field), isFalse, reason: field);
      }
      expect(bare.lists, 1);
    });

    test('a changed bead is one change group of that bead and its own '
        'links', () async {
      final other = await twin();
      final mark = _head(authority);
      clock.now = DateTime.utc(2026, 10, 26, 9, 30);
      depend(bd.row('t-3'), ['t-2', 't-1']);
      bd.row('t-1')['title'] = 'unread';
      final lists = bd.lists;
      await authority.refreshBeads(['t-3']);
      final group = _groupsAfter(authority, mark).single;
      expect(
        (group['changes']! as List<Object?>).cast<Json>().map(
          (change) => (change['resource']! as Json)['id'],
        ),
        unorderedEquals([_bead('t-3'), '${scope}links/t-3/blocks/t-1']),
      );
      expect(
        (group['events']! as List<Object?>).cast<Json>().first['time'],
        '2026-10-26T09:30:00Z',
      );
      expect(properties('t-1')['title'], 'first');
      await authority.refreshBeads(['t-3']);
      expect(_groupsAfter(authority, mark), hasLength(1));

      // The dependency removed and added again, by narrow reads here and by
      // whole reads on the twin, takes the same Link id.
      await other.refresh();
      for (final targets in [
        ['t-2'],
        ['t-2', 't-1'],
      ]) {
        depend(bd.row('t-3'), targets);
        await authority.refreshBeads(['t-3']);
        await other.refresh();
        expect(
          items(authority, AuthorityResourceKind.link),
          items(other, AuthorityResourceKind.link),
          reason: '$targets',
        );
      }
      // Every list but the whole ones of the twin was narrow.
      expect(bd.lists, lists + 3);
    });

    test('refreshBeads waits for the writes queued before it', () async {
      final held = Completer<void>();
      bd.hold = (arguments) => arguments.first == 'update' ? held.future : null;
      var written = false;
      final writing = authority
          .mutate('update-bead-properties', {
            'bead': _bead('t-1'),
            'change': [
              {'op': 'replace', 'path': '/priority', 'value': 1},
            ],
          }, idempotencyKey: 'k1')
          .whenComplete(() => written = true);
      var read = false;
      final reading = authority.refreshBeads(['t-2']).whenComplete(() {
        expect(written, isTrue);
        read = true;
      });
      await pumpEventQueue();
      expect(bd.narrow, isNot(contains('t-2')));
      expect(read, isFalse);
      held.complete();
      expect((await writing).status, 'completed');
      await reading;
      expect(bd.calls.last, bdListArgumentsOf(['t-2']));
    });

    test('narrow reads move neither the safety interval nor the journal '
        'position', () async {
      bd.journal = true;
      final followed = await _open(
        bd,
        interval: const Duration(milliseconds: 5),
        clock: clock,
      );
      addTearDown(followed.close);
      Future<void> until(bool Function() done) async {
        final waited = Stopwatch()..start();
        while (!done()) {
          if (waited.elapsed > const Duration(seconds: 5)) {
            fail('waited five seconds');
          }
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
      }

      final lists = bd.lists;
      final half = followed.safetyInterval ~/ 2;
      clock.now = clock.now.add(half);
      await followed.refreshBeads(['t-1']);
      expect(bd.narrow, ['t-1']);
      expect(bd.lists, lists);
      clock.now = clock.now.add(half);
      await until(() => bd.lists == lists + 1);

      // No poll can run between this edit and the narrow read of it.
      await bd.run(['update', '--title=journalled', '--json', '--', 't-1']);
      await followed.refreshBeads(['t-1']);
      expect(bd.lists, lists + 1);
      await until(() => bd.lists == lists + 2);
    });
  });

  group('the bd authority writes', () {
    late FakeBd bd;
    late BdScopeAuthority authority;

    setUp(() async {
      bd = FakeBd()
        ..add(
          't-1',
          title: 'first',
          also: {
            'notes': 'theirs',
            'metadata': {'other': 'kept'},
          },
        );
      authority = await _open(bd);
    });

    tearDown(() => authority.close());

    Future<AuthorityReceipt> update(
      List<Json> change, {
      String key = 'k1',
      String? expectedRevision,
      String bead = 't-1',
    }) => authority.mutate('update-bead-properties', {
      'bead': _bead(bead),
      'change': change,
      'expectedRevision': ?expectedRevision,
    }, idempotencyKey: key);

    test(
      'a metadata change merges per key and a notes change appends, in '
      'one update, a flag value joined to its flag and the id after --',
      () async {
        final receipt = await update([
          {'op': 'add', 'path': '/metadata/mine', 'value': 'v'},
          {'op': 'add', 'path': '/metadata/count', 'value': 3},
          {'op': 'replace', 'path': '/notes', 'value': 'theirs\nmine'},
        ]);
        expect(receipt.status, 'completed', reason: '${receipt.json}');
        expectSchema(receipt.json, 'mutationReceipt');
        expect(bd.writes, [
          [
            'update',
            _fileArgument,
            '--append-notes=mine',
            '--json',
            '--',
            't-1',
          ],
        ]);
        expect(bd.metadataFiles.single.metadata, {'count': 3, 'mine': 'v'});
        expect(bd.row('t-1')['metadata'], {
          'other': 'kept',
          'mine': 'v',
          'count': 3,
        });
        final result = receipt.results.single;
        expect(result['outcome'], 'updated');
        expect(
          (result['resource']! as Json)['revision'],
          authority.resource(_bead('t-1')).body['revision'],
        );
        expect(receipt.json['effectPosition'], isNotNull);
      },
    );

    test('a removed metadata key is unset, and a status change goes through '
        'bd close or bd update --status', () async {
      await update([
        {'op': 'remove', 'path': '/metadata/other'},
        {'op': 'replace', 'path': '/status', 'value': 'in_progress'},
      ]);
      await update([
        {'op': 'replace', 'path': '/status', 'value': 'closed'},
        {'op': 'add', 'path': '/close_reason', 'value': 'done'},
      ], key: 'k2');
      expect(bd.writes, [
        ['update', '--unset-metadata=other', '--json', '--', 't-1'],
        ['update', '--status=in_progress', '--json', '--', 't-1'],
        ['close', '--reason=done', '--json', '--', 't-1'],
      ]);
      expect(bd.row('t-1')['status'], 'closed');
    });

    for (final (name, change) in <(String, List<Json>)>[
      (
        'a notes change that does not extend the notes',
        [
          {'op': 'replace', 'path': '/notes', 'value': 'mine'},
        ],
      ),
      (
        'a change of the whole metadata map',
        [
          {
            'op': 'replace',
            'path': '/metadata',
            'value': {'mine': 'v'},
          },
        ],
      ),
      (
        'a removal of the metadata map',
        [
          {'op': 'remove', 'path': '/metadata'},
        ],
      ),
      (
        'a change of the whole properties',
        [
          {
            'op': 'replace',
            'path': '',
            'value': {'title': 'x'},
          },
        ],
      ),
      (
        'a whole free-text field',
        [
          {'op': 'replace', 'path': '/description', 'value': 'replaced'},
        ],
      ),
      (
        'a property bd has no write verb for',
        [
          {'op': 'replace', 'path': '/updated_at', 'value': 'now'},
        ],
      ),
      (
        'a metadata text bd would read as a number',
        [
          {'op': 'add', 'path': '/metadata/n', 'value': '5'},
        ],
      ),
      (
        'a metadata text bd would read as a boolean',
        [
          {'op': 'add', 'path': '/metadata/b', 'value': 'true'},
        ],
      ),
      (
        'a metadata text bd would read as null',
        [
          {'op': 'add', 'path': '/metadata/z', 'value': 'null'},
        ],
      ),
      (
        'a null metadata value',
        [
          {'op': 'add', 'path': '/metadata/z', 'value': null},
        ],
      ),
      (
        'a metadata key holding =',
        [
          {'op': 'add', 'path': '/metadata/a=b', 'value': 'v'},
        ],
      ),
      (
        'an argument holding NUL',
        [
          {'op': 'add', 'path': '/metadata/k', 'value': 'a\u0000b'},
        ],
      ),
      (
        'a metadata key holding NUL',
        [
          {'op': 'add', 'path': '/metadata/a\u0000b', 'value': 'v'},
        ],
      ),
      (
        'a NUL inside a metadata object',
        [
          {
            'op': 'add',
            'path': '/metadata/k',
            'value': {
              'list': ['fine', 'a\u0000b'],
            },
          },
        ],
      ),
      (
        'a NUL in the key of a metadata object',
        [
          {
            'op': 'add',
            'path': '/metadata/k',
            'value': {'a\u0000b': 1},
          },
        ],
      ),
    ]) {
      test('$name answers a failed receipt with validation-failed before any '
          'bd write', () async {
        final receipt = await update(change);
        expect(receipt.status, 'failed');
        expect(receipt.problem!['code'], 'validation-failed');
        expect(receipt.problem!['title'], bdNoWriteTitle);
        expectSchema(receipt.json, 'mutationReceipt');
        expect(bd.writes, isEmpty);
      });
    }

    test('a stale expectedRevision is revision-mismatch, and a missing bead '
        'resource-not-found, before any bd write', () async {
      final stale = await update([
        {'op': 'add', 'path': '/metadata/k', 'value': 'v'},
      ], expectedRevision: 'stale');
      expect(stale.problem!['code'], 'revision-mismatch');
      expect(stale.problem!['pointer'], '/expectedRevision');
      final missing = await authority.mutate('update-bead-properties', {
        'bead': _bead('t-404'),
        'change': [
          {'op': 'add', 'path': '/metadata/k', 'value': 'v'},
        ],
      }, idempotencyKey: 'k2');
      expect(missing.problem!['code'], 'resource-not-found');
      expect(bd.writes, isEmpty);
    });

    test('an update whose patch changes nothing makes no bd call and carries '
        'no effectPosition', () async {
      final receipt = await update([
        {'op': 'replace', 'path': '/status', 'value': 'open'},
      ]);
      expect(receipt.status, 'completed');
      expect(receipt.json.containsKey('effectPosition'), isFalse);
      expect(bd.writes, isEmpty);
    });

    test('a metadata key a change names is merged by bd even when the read '
        'before already holds it', () async {
      final receipt = await update([
        {'op': 'add', 'path': '/metadata/other', 'value': 'kept'},
      ]);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes, [
        ['update', _fileArgument, '--json', '--', 't-1'],
      ]);
      expect(bd.metadataFiles.single.metadata, {'other': 'kept'});
      expect(bd.row('t-1')['metadata'], {'other': 'kept'});
    });

    /// The revision the authority serves [id] at now.
    String revisionOf(String id) =>
        authority.resource(_bead(id)).body['revision']! as String;

    test(
      'the guarded text update is one bd update naming description, '
      'design and acceptance in that order, all three even when one is '
      'unchanged, at an expected revision, confirmed by its own read',
      () async {
        bd.row('t-1')['design'] = 'kept design';
        await authority.refresh();
        final receipt = await update([
          {'op': 'add', 'path': '/acceptance_criteria', 'value': 'AC1: holds.'},
          {'op': 'replace', 'path': '/design', 'value': 'kept design'},
          {'op': 'add', 'path': '/description', 'value': 'decided'},
        ], expectedRevision: revisionOf('t-1'));
        expect(receipt.status, 'completed', reason: '${receipt.json}');
        expectSchema(receipt.json, 'mutationReceipt');
        expect(bd.writes, [
          [
            'update',
            '--description=decided',
            '--design=kept design',
            '--acceptance=AC1: holds.',
            '--json',
            '--',
            't-1',
          ],
        ]);
        expect(bd.row('t-1'), containsPair('description', 'decided'));
        expect(bd.row('t-1'), containsPair('design', 'kept design'));
        expect(
          bd.row('t-1'),
          containsPair('acceptance_criteria', 'AC1: holds.'),
        );
        expect(bd.row('t-1'), containsPair('notes', 'theirs'));
        final served =
            authority.resource(_bead('t-1')).body['properties']! as Json;
        expect(served['description'], 'decided');
      },
    );

    const texts = [
      {'op': 'add', 'path': '/description', 'value': 'd'},
      {'op': 'add', 'path': '/design', 'value': 'g'},
      {'op': 'add', 'path': '/acceptance_criteria', 'value': 'a'},
    ];

    for (final (name, change, atRevision) in <(String, List<Json>, bool)>[
      ('the three texts with no expected revision', texts, false),
      (
        'the description alone',
        [
          {'op': 'replace', 'path': '/description', 'value': 'd'},
        ],
        true,
      ),
      ('two of the three', texts.take(2).toList(), true),
      (
        'the three beside a metadata key',
        [
          ...texts,
          {'op': 'add', 'path': '/metadata/k', 'value': 'v'},
        ],
        true,
      ),
      (
        'the three beside the title',
        [
          ...texts,
          {'op': 'replace', 'path': '/title', 'value': 't'},
        ],
        true,
      ),
      (
        'the three beside the notes',
        [
          ...texts,
          {'op': 'replace', 'path': '/notes', 'value': 'theirs\nmine'},
        ],
        true,
      ),
      (
        'the title at a revision',
        [
          {'op': 'replace', 'path': '/title', 'value': 'retitled'},
        ],
        true,
      ),
      (
        'the title at no revision',
        [
          {'op': 'replace', 'path': '/title', 'value': 'retitled'},
        ],
        false,
      ),
      (
        'the three, one of them not a text',
        [
          texts[0],
          {'op': 'add', 'path': '/design', 'value': 3},
          texts[2],
        ],
        true,
      ),
      (
        'the three, one of them removed',
        [
          texts[0],
          {'op': 'remove', 'path': '/design'},
          texts[2],
        ],
        true,
      ),
    ]) {
      test('$name is a whole-text replace the guarded update is not, '
          'answered validation-failed before any bd write', () async {
        final receipt = await update(
          change,
          expectedRevision: atRevision ? revisionOf('t-1') : null,
        );
        expect(receipt.status, 'failed');
        expect(receipt.problem!['code'], 'validation-failed');
        expectSchema(receipt.json, 'mutationReceipt');
        expect(bd.writes, isEmpty);
      });
    }

    test('the guarded text update at a stale revision is revision-mismatch, '
        'and an edit another actor made after the client read the revision '
        'is kept', () async {
      final stale = await update(texts, expectedRevision: 'stale');
      expect(stale.problem!['code'], 'revision-mismatch');
      expect(stale.problem!['pointer'], '/expectedRevision');
      final observed = revisionOf('t-1');
      bd.row('t-1')['description'] = 'theirs';
      final moved = await update(texts, expectedRevision: observed, key: 'k2');
      expect(moved.problem!['code'], 'revision-mismatch');
      expect(moved.problem!['pointer'], '/expectedRevision');
      expectSchema(moved.json, 'mutationReceipt');
      expect(bd.writes, isEmpty);
      expect(bd.row('t-1')['description'], 'theirs');
    });

    test(
      'a close carrying no close_reason is bd update --status=closed',
      () async {
        final receipt = await update([
          {'op': 'replace', 'path': '/status', 'value': 'closed'},
        ]);
        expect(receipt.status, 'completed', reason: '${receipt.json}');
        expect(bd.writes, [
          ['update', '--status=closed', '--json', '--', 't-1'],
        ]);
        expect(bd.row('t-1')['status'], 'closed');
      },
    );

    test('a gate is closed through bd gate resolve, carrying its reason, and '
        'confirmed by its status alone', () async {
      bd.add(
        't-g',
        title: 'Gate',
        also: {'issue_type': 'gate', 'await_id': 'k'},
      );
      await authority.refresh();
      final receipt = await update([
        {'op': 'replace', 'path': '/status', 'value': 'closed'},
        {'op': 'add', 'path': '/close_reason', 'value': 'r'},
      ], bead: 't-g');
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expectSchema(receipt.json, 'mutationReceipt');
      expect(bd.writes, [
        ['gate', 'resolve', '--reason=r', '--', 't-g'],
      ]);
      expect(bd.row('t-g')['status'], 'closed');
    });

    Future<AuthorityReceipt> openGate(Json properties, {String key = 'g1'}) =>
        authority.mutate('create-bead', {
          'type': '${scope}types/bead',
          'properties': properties,
        }, idempotencyKey: key);

    const gate = {
      'issue_type': 'gate',
      'await_id': 'https://station.test/execution/beads/a-1/gate',
      'blocks': 't-1',
      'reason': 'the breaker tripped',
    };

    test('a gate create is one bd gate create blocking the bead, its receipt '
        "naming the gate, and the bead's dependencies name it", () async {
      final receipt = await openGate(gate);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expectSchema(receipt.json, 'mutationReceipt');
      expect(bd.writes, [
        [
          'gate',
          'create',
          '--blocks=t-1',
          '--type=human',
          '--reason=the breaker tripped',
          '--await-id=${gate['await_id']}',
          '--json',
        ],
      ]);
      final result = receipt.results.single;
      expect(result['outcome'], 'created');
      expect((result['resource']! as Json)['id'], _bead('t-000'));
      expect(bd.row('t-1')['dependencies'], [
        {'issue_id': 't-1', 'depends_on_id': 't-000', 'type': 'blocks'},
      ]);
    });

    test('a gate create under a key bd holds a gate under, open or closed, '
        'runs no gate call and answers that gate', () async {
      await openGate(gate);
      final again = await openGate(gate, key: 'g2');
      expect(again.status, 'completed', reason: '${again.json}');
      expectSchema(again.json, 'mutationReceipt');
      expect((again.results.single['resource']! as Json)['id'], _bead('t-000'));
      bd.row('t-000')['status'] = 'closed';
      final closed = await openGate(gate, key: 'g3');
      expect(closed.status, 'completed', reason: '${closed.json}');
      expect(
        (closed.results.single['resource']! as Json)['id'],
        _bead('t-000'),
      );
      expect(bd.writes.where((call) => call.first == 'gate'), hasLength(1));
    });

    test('two gates under one key are identity-taken, and a bead the read '
        'does not serve is resource-not-found, before any bd write', () async {
      for (final id in ['t-g1', 't-g2']) {
        bd.add(id, also: {'issue_type': 'gate', 'await_id': gate['await_id']});
      }
      final taken = await openGate(gate);
      expect(taken.problem!['code'], 'identity-taken');
      expect(
        taken.problem!['detail'],
        allOf(contains('t-g1'), contains('t-g2')),
      );
      expectSchema(taken.json, 'mutationReceipt');
      final missing = await openGate({
        ...gate,
        'await_id': 'another key',
        'blocks': 't-404',
      }, key: 'g2');
      expect(missing.problem!['code'], 'resource-not-found');
      expect(missing.problem!['pointer'], '/properties/blocks');
      expectSchema(missing.json, 'mutationReceipt');
      expect(bd.writes, isEmpty);
    });

    for (final (name, properties) in <(String, Json)>[
      ('a gate create missing its key', {...gate}..remove('await_id')),
      ('a gate create missing the bead it blocks', {...gate}..remove('blocks')),
      ('a gate create missing its reason', {...gate}..remove('reason')),
      ('a gate create with an empty reason', {...gate, 'reason': ''}),
      ('a gate create carrying a title', {...gate, 'title': 'Gate'}),
      (
        'a gate create carrying metadata',
        {
          ...gate,
          'metadata': {'k': 'v'},
        },
      ),
      (
        'a create that is not a gate carrying blocks',
        {'title': 'not a gate', 'blocks': 't-1'},
      ),
      (
        'a create that is not a gate carrying a key',
        {'title': 'not a gate', 'await_id': 'k'},
      ),
    ]) {
      test('$name is validation-failed before any bd write', () async {
        final receipt = await openGate(properties);
        expect(receipt.status, 'failed');
        expect(receipt.problem!['code'], 'validation-failed');
        expectSchema(receipt.json, 'mutationReceipt');
        expect(bd.writes, isEmpty);
      });
    }

    test('a gate opened through the Scope is closed through it with bd gate '
        'resolve', () async {
      final opened = await openGate(gate);
      final url = (opened.results.single['resource']! as Json)['id']! as String;
      final receipt = await authority.mutate('update-bead-properties', {
        'bead': url,
        'change': [
          {'op': 'replace', 'path': '/status', 'value': 'closed'},
          {'op': 'add', 'path': '/close_reason', 'value': 'resolved'},
        ],
      }, idempotencyKey: 'resolve');
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expectSchema(receipt.json, 'mutationReceipt');
      expect(bd.writes.last, [
        'gate',
        'resolve',
        '--reason=resolved',
        '--',
        't-000',
      ]);
      expect(bd.row('t-000')['status'], 'closed');
      expect(bd.row('t-000')['close_reason'], 'resolved');
    });

    test('delete-bead and every Link mutation are forbidden before '
        'admission', () async {
      for (final (target, body) in <(String, Json)>[
        ('delete-bead', {'bead': _bead('t-1')}),
        ('create-link', <String, Object?>{}),
        ('update-link-properties', <String, Object?>{}),
        ('delete-link', <String, Object?>{}),
        ('put-alias', <String, Object?>{}),
      ]) {
        await expectLater(
          authority.mutate(target, body, idempotencyKey: 'k-$target'),
          throwsA(_problem('forbidden')),
        );
      }
      await expectLater(
        authority.mutate('batch', {
          'operations': [
            {'operation': 'deleteBead', 'bead': _bead('t-1')},
          ],
        }, idempotencyKey: 'k3'),
        throwsA(_problem('forbidden')),
      );
      expect(bd.writes, isEmpty);
    });

    test(
      'a batch of two is limit-exceeded before admission, binding no key',
      () async {
        final two = {
          'operations': [
            for (final title in ['a', 'b'])
              {
                'operation': 'createBead',
                'type': '${scope}types/bead',
                'properties': {'title': title},
              },
          ],
        };
        await expectLater(
          authority.mutate('batch', two, idempotencyKey: 'same'),
          throwsA(
            _problem('limit-exceeded').having(
              (AuthorityProblem p) => p.limit,
              'limit',
              'transaction.operations',
            ),
          ),
        );
        expect(bd.writes, isEmpty);
        final one = await authority.mutate('batch', {
          'operations': [(two['operations']! as List<Object?>).first],
        }, idempotencyKey: 'same');
        expect(one.status, 'completed');
      },
    );

    test('a create with no metadata is one bd create carrying its external '
        'ref', () async {
      final receipt = await authority.mutate('create-bead', {
        'type': '${scope}types/bead',
        'properties': {'title': 'made', 'description': 'why'},
      }, idempotencyKey: 'c1');
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expectSchema(receipt.json, 'mutationReceipt');
      expect(bd.writes, [
        [
          'create',
          '--title=made',
          '--type=task',
          '--priority=2',
          '--description=why',
          '--external-ref=bdp:c1:0',
          '--json',
        ],
      ]);
      expect(receipt.results.single['outcome'], 'created');
    });

    test('a create carrying metadata is the create, then one update merging '
        'it, and a retry finds the bead by its ref', () async {
      final body = {
        'operations': [
          {
            'operation': 'createBead',
            'name': 'made',
            'type': '${scope}types/bead',
            'properties': {
              'title': 'made',
              'metadata': {'k': 'v'},
            },
          },
        ],
      };
      final receipt = await authority.mutate(
        'batch',
        body,
        idempotencyKey: 'c2',
      );
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes, [
        [
          'create',
          '--title=made',
          '--type=task',
          '--priority=2',
          '--external-ref=bdp:c2:made',
          '--json',
        ],
        ['update', _fileArgument, '--json', '--', 't-000'],
      ]);
      expect(bd.metadataFiles.single.metadata, {'k': 'v'});
      final again = await authority.mutate('batch', body, idempotencyKey: 'c2');
      expect(again.json, receipt.json);
      expect(bd.writes, hasLength(2));
    });

    test('a create merging an object and a list writes them through the '
        'metadata file and the file is gone after', () async {
      final metadata = {
        'finding': {
          'a': [1, 'b'],
        },
        'list': [1, 2],
      };
      final receipt = await authority.mutate('create-bead', {
        'type': '${scope}types/bead',
        'properties': {'title': 'made', 'metadata': metadata},
      }, idempotencyKey: 'c4');
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes.last, [
        'update',
        _fileArgument,
        '--json',
        '--',
        't-000',
      ]);
      final file = bd.metadataFiles.single;
      expect(file.metadata, metadata);
      expect(bd.row('t-000')['metadata'], metadata);
      expect(File(file.path).existsSync(), isFalse);
      expect(File(file.path).parent.existsSync(), isFalse);
    });

    test(
      'a create whose merge fails answers a failed receipt naming the '
      'bead and its ref, and a retry merges instead of creating again',
      () async {
        var failing = true;
        bd.intercept = (arguments) {
          if (failing &&
              arguments.first == 'update' &&
              arguments.any((a) => a.startsWith(bdMetadataFileArgument))) {
            failing = false;
            return BdOutput(
              exitCode: 1,
              stdout: jsonEncode({'error': 'injected merge failure'}),
            );
          }
          return null;
        };
        final body = {
          'type': '${scope}types/bead',
          'properties': {
            'title': 'made',
            'metadata': {'k': 'v'},
          },
        };
        final failed = await authority.mutate(
          'create-bead',
          body,
          idempotencyKey: 'c3',
        );
        expect(failed.status, 'failed');
        expectSchema(failed.json, 'mutationReceipt');
        final problem = failed.problem!;
        expect(problem['operationIndex'], 0);
        expect(problem['instance'], _bead('t-000'));
        expect(
          problem['detail'],
          allOf(
            contains('bdp:c3:0'),
            contains('stood and the merge of its metadata did not'),
            contains('injected merge failure'),
          ),
        );
        final retried = await authority.mutate(
          'create-bead',
          body,
          idempotencyKey: 'c3',
        );
        expect(retried.status, 'completed', reason: '${retried.json}');
        expect(retried.results.single['outcome'], 'created');
        expect(
          (retried.results.single['resource']! as Json)['id'],
          _bead('t-000'),
        );
        expect(bd.writes.where((call) => call.first == 'create'), hasLength(1));
        expect(bd.row('t-000')['metadata'], {'k': 'v'});
        final first = await authority.readReceipt(failed.json['id']! as String);
        expect(first.status, ReceiptStatus.failed);
      },
    );

    /// A create of a bead titled `mine` under `issue:1`, naming [id], the
    /// bead `t-mine` by default.
    Future<AuthorityReceipt> createMine({
      String? id,
      Json properties = const {},
      String key = 'm1',
      BdScopeAuthority? through,
    }) => (through ?? authority).mutate('create-bead', {
      'id': id ?? _bead('t-mine'),
      'type': '${scope}types/bead',
      'properties': {'title': 'mine', 'external_ref': 'issue:1', ...properties},
    }, idempotencyKey: key);

    /// The one call of [createMine] for the bead `t-mine`.
    const createsMine = [
      'create',
      '--id=t-mine',
      '--title=mine',
      '--type=task',
      '--priority=2',
      '--external-ref=issue:1',
      '--json',
    ];

    test('a create names the bead Type, and one carrying an id is one bd '
        'create with --id', () async {
      final untyped = await authority.mutate('create-bead', {
        'type': 'https://elsewhere.example/types/x',
        'properties': {'title': 'x'},
      }, idempotencyKey: 'c4');
      expect(untyped.problem!['code'], 'type-not-installed');
      expect(bd.writes, isEmpty);
      final receipt = await createMine();
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expectSchema(receipt.json, 'mutationReceipt');
      expect(bd.writes, [createsMine]);
      expect(
        (receipt.results.single['resource']! as Json)['id'],
        _bead('t-mine'),
      );
    });

    test('the local spelling of a create id and the bead URL give the same '
        'call', () async {
      final writes = <List<List<String>>>[];
      for (final id in ['beads/t-mine', _bead('t-mine')]) {
        final own = FakeBd();
        final opened = await _open(own);
        addTearDown(opened.close);
        final receipt = await createMine(id: id, through: opened);
        expect(receipt.status, 'completed', reason: '${receipt.json}');
        writes.add(own.writes);
      }
      expect(writes.first, writes.last);
      expect(writes.first, [createsMine]);
    });

    test(
      'a malformed create id is refused by the parser with no call',
      () async {
        final calls = bd.calls.length;
        for (final id in [
          'links/t-1/blocks/t-2',
          'types/bead',
          '${scope}links/t-1/blocks/t-2',
          '${scope}types/bead',
          'https://elsewhere.example/beads/t-9',
          '',
        ]) {
          await expectLater(
            createMine(id: id),
            throwsA(
              _problem(
                'malformed-request',
              ).having((problem) => problem.pointer, 'pointer', '/id'),
            ),
            reason: id,
          );
        }
        expect(bd.calls, hasLength(calls));
      },
    );

    /// Holds that a create naming [id] is refused before any write.
    Future<void> expectIdRefused(String id) async {
      final receipt = await createMine(id: id, key: 'k${id.hashCode}');
      expect(_failureOf(receipt).kind, BdWriteFailure.refused, reason: id);
      expect(receipt.problem!['code'], 'validation-failed', reason: id);
      expect(receipt.problem!['pointer'], '/id', reason: id);
      expect(bd.writes, isEmpty, reason: id);
    }

    test('a create id bd could not hold as one id is refused before any '
        'write', () async {
      for (final id in [
        'beads/t-1/x',
        'beads/-t',
        'beads/t%20x',
        'beads/t%C2%A0x',
        'beads/t%2Cx',
        'beads/t,x',
      ]) {
        await expectIdRefused(id);
      }
    });

    test(
      'a create id spelled otherwise than its bead is served is refused '
      'before any write',
      () => expectIdRefused('beads/t:x'),
    );

    test('a gate create carrying an id is refused before any write', () async {
      final receipt = await authority.mutate('create-bead', {
        'id': _bead('t-mine'),
        'type': '${scope}types/bead',
        'properties': {
          'issue_type': 'gate',
          'await_id': 'key',
          'blocks': 't-1',
          'reason': 'why',
        },
      }, idempotencyKey: 'g1');
      expect(receipt.problem!['code'], 'validation-failed');
      expect(receipt.problem!['pointer'], '/id');
      expect(bd.writes, isEmpty);
    });

    /// Another writer adds the bead `t-mine`, titled `theirs`, under [ref]
    /// as bd runs the create, so bd refuses it.
    void comesInBetween({String? ref = 'issue:1', Json also = const {}}) {
      bd.intercept = (arguments) {
        if (arguments.first == 'create') {
          bd.add(
            't-mine',
            title: 'theirs',
            also: {'external_ref': ?ref, ...also},
          );
        }
        return null;
      };
    }

    /// Holds that [receipt] failed `identity-taken` at `/id`, naming the id,
    /// [held] and the create's own ref.
    void expectIdTaken(AuthorityReceipt receipt, String held) {
      expect(_failureOf(receipt).kind, BdWriteFailure.failed);
      expect(receipt.problem!['code'], 'identity-taken');
      expect(receipt.problem!['pointer'], '/id');
      expect(
        receipt.problem!['detail'],
        allOf(contains('t-mine'), contains(held), contains('issue:1')),
      );
    }

    test('a create bd refuses because another writer made its id answers '
        'that bead and writes nothing more', () async {
      comesInBetween();
      final lists = bd.lists;
      final receipt = await createMine(
        properties: {
          'metadata': {'k': 'v'},
        },
      );
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expectSchema(receipt.json, 'mutationReceipt');
      expect(receipt.results.single['outcome'], 'created');
      expect(
        (receipt.results.single['resource']! as Json)['id'],
        _bead('t-mine'),
      );
      expect(bd.writes, hasLength(1));
      expect(bd.writes.single.first, 'create');
      expect(bd.lists, lists + 2);
      expect(bd.row('t-mine')['title'], 'theirs');
      expect(bd.row('t-mine'), isNot(contains('metadata')));
    });

    test('a create that finds the bead of another writer without a named '
        'blocker fails unconfirmed and writes nothing more', () async {
      comesInBetween();
      final failure = _failureOf(
        await createMine(
          properties: {
            'blocked_by': ['t-1'],
          },
        ),
      );
      expect(failure.kind, BdWriteFailure.unconfirmed);
      expect(failure.instance, _bead('t-mine'));
      expect(failure.message, contains('the dependency on t-1'));
      expect(bd.writes, hasLength(1));
    });

    test('a create that finds the bead of another writer with its named '
        'blocker completes', () async {
      comesInBetween(
        also: {
          'dependencies': [
            {'issue_id': 't-mine', 'depends_on_id': 't-1', 'type': 'blocks'},
          ],
          'dependency_count': 1,
        },
      );
      final receipt = await createMine(
        properties: {
          'blocked_by': ['t-1'],
        },
      );
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes, hasLength(1));
    });

    for (final (ref, held) in <(String?, String)>[
      ('issue:9', 'issue:9'),
      (null, 'no external ref'),
    ]) {
      test('a create whose id the read before it serves under another ref is '
          'identity-taken with no bd call ($held)', () async {
        bd.add('t-mine', also: {'external_ref': ?ref});
        expectIdTaken(await createMine(), held);
        expect(bd.writes, isEmpty);
      });

      test('a create whose id only the read after the refusal serves under '
          'another ref is identity-taken ($held)', () async {
        comesInBetween(ref: ref);
        expectIdTaken(await createMine(), held);
        expect(bd.writes, hasLength(1));
      });
    }

    for (final id in ['t-mine', 't-theirs']) {
      test('a create whose ref is already served merges its metadata into '
          'that bead, whatever its id ($id)', () async {
        bd.add(id, title: 'mine', also: {'external_ref': 'issue:1'});
        final receipt = await createMine(
          properties: {
            'metadata': {'k': 'v'},
          },
        );
        expect(receipt.status, 'completed', reason: '${receipt.json}');
        expect((receipt.results.single['resource']! as Json)['id'], _bead(id));
        expect(bd.writes, [
          ['update', _fileArgument, '--json', '--', id],
        ]);
        expect(bd.row(id)['metadata'], {'k': 'v'});
      });

      test('a create whose ref is already served under another title fails '
          'unconfirmed, whatever its id ($id)', () async {
        bd.add(id, title: 'theirs', also: {'external_ref': 'issue:1'});
        final slow = await _open(
          bd,
          interval: const Duration(milliseconds: 5),
          within: const Duration(milliseconds: 30),
        );
        addTearDown(slow.close);
        final failure = _failureOf(await createMine(through: slow));
        expect(failure.kind, BdWriteFailure.unconfirmed);
        expect(failure.instance, _bead(id));
        expect(bd.calls.where((call) => call.first == 'create'), isEmpty);
      });
    }

    for (final restarted in [false, true]) {
      test('a create carrying an id whose merge failed merges on a retry and '
          'creates no second bead'
          '${restarted ? ', after a restart' : ''}', () async {
        var failing = true;
        bd.intercept = (arguments) {
          if (failing && arguments.first == 'update') {
            failing = false;
            return BdOutput(
              exitCode: 1,
              stdout: jsonEncode({'error': 'injected merge failure'}),
            );
          }
          return null;
        };
        const properties = {
          'metadata': {'k': 'v'},
        };
        final failed = await createMine(properties: properties);
        expect(_failureOf(failed).kind, BdWriteFailure.stood);
        var through = authority;
        if (restarted) {
          through = await _open(bd);
          addTearDown(through.close);
        }
        final retried = await createMine(
          properties: properties,
          key: restarted ? 'm2' : 'm1',
          through: through,
        );
        expect(retried.status, 'completed', reason: '${retried.json}');
        expect(bd.calls.where((call) => call.first == 'create'), hasLength(1));
        expect(bd.row('t-mine')['metadata'], {'k': 'v'});
      });
    }

    for (final refreshed in [true, false]) {
      test('a create whose id left an earlier read is identity-taken before '
          'any write${refreshed ? '' : ', the read before it'}', () async {
        bd.add('t-mine');
        await authority.refresh();
        bd.remove('t-mine');
        if (refreshed) await authority.refresh();
        final receipt = await createMine();
        expect(receipt.problem!['code'], 'identity-taken');
        expect(receipt.problem!['pointer'], '/id');
        expect(
          receipt.problem!['detail'],
          allOf(contains('t-mine'), contains('never reuses an identity')),
        );
        expect(bd.writes, isEmpty);
      });
    }

    test('a create carrying an id that bd refuses for another reason fails in '
        'the words of bd', () async {
      /// Holds that [receipt] carries bd's refusal, [words], after one write.
      void expectRejected(AuthorityReceipt receipt, String words) {
        final failure = _failureOf(receipt);
        expect(failure.kind, BdWriteFailure.rejected);
        expect(failure.message, words);
        expect(bd.writes, hasLength(1));
        bd.calls.clear();
      }

      expectRejected(
        await createMine(id: _bead('other-1'), key: 'r1'),
        'issue ID other-1 does not match the prefix t',
      );

      bd.add('t-2', title: 'second');
      bd.intercept = (arguments) {
        if (arguments.first == 'create') bd.remove('t-2');
        return null;
      };
      expectRejected(
        await createMine(
          properties: {
            'blocked_by': ['t-2'],
          },
          key: 'r2',
        ),
        'validation failed: create: dependency target does not exist: '
        'issue t-2 not found: not found',
      );

      var refused = false;
      bd.intercept = (arguments) {
        if (arguments.first == 'create') {
          refused = true;
          return BdOutput(exitCode: 1, stdout: jsonEncode({'error': 'boom'}));
        }
        return refused && arguments.first == 'list'
            ? const BdOutput(exitCode: 1, stderr: 'the store is gone')
            : null;
      };
      expectRejected(await createMine(key: 'r3'), 'boom');
    });

    test('a create carrying an id over a bd that cannot run takes no read '
        'after it', () async {
      bd.intercept = (arguments) => arguments.first == 'create'
          ? throw const BdFailure(
              'create',
              'bd is not there',
              mayHaveRun: false,
            )
          : null;
      final lists = bd.lists;
      final failure = _failureOf(await createMine());
      expect(failure.kind, BdWriteFailure.failed);
      expect(failure.message, 'bd is not there');
      expect(bd.lists, lists + 1);
    });

    test('a write bd never serves back is failed revision-mismatch, '
        'naming the field', () async {
      final slow = await _open(
        bd,
        interval: const Duration(milliseconds: 5),
        within: const Duration(milliseconds: 30),
      );
      addTearDown(slow.close);
      bd.intercept = (arguments) => arguments.first == 'update'
          ? const BdOutput(exitCode: 0, stdout: '[]')
          : null;
      final receipt = await slow.mutate('update-bead-properties', {
        'bead': _bead('t-1'),
        'change': [
          {'op': 'add', 'path': '/metadata/k', 'value': 'v'},
        ],
      }, idempotencyKey: 'u1');
      expect(receipt.problem!['code'], 'revision-mismatch');
      expect(receipt.problem!['detail'], contains('metadata.k'));
    });

    test('the reads that confirm a write wait their own interval, not the '
        "store's poll", () async {
      final seldom = await BdScopeAuthority.open(
        bd: bd,
        scope: scope,
        interval: const Duration(hours: 1),
        confirmInterval: const Duration(milliseconds: 5),
        within: const Duration(milliseconds: 30),
      );
      addTearDown(seldom.close);
      expect(seldom.confirmInterval, const Duration(milliseconds: 5));
      expect(authority.confirmInterval, authority.interval);
      bd.intercept = (arguments) => arguments.first == 'update'
          ? const BdOutput(exitCode: 0, stdout: '[]')
          : null;
      final receipt = await seldom
          .mutate('update-bead-properties', {
            'bead': _bead('t-1'),
            'change': [
              {'op': 'add', 'path': '/metadata/k', 'value': 'v'},
            ],
          }, idempotencyKey: 'u1')
          .timeout(const Duration(seconds: 5));
      expect(receipt.problem!['code'], 'revision-mismatch');
      expect(
        bd.calls.where((call) => call.first == 'list').length,
        greaterThan(3),
        reason: 'the confirming reads ran every few milliseconds',
      );
    });

    test('a reasonless close bd refuses for its blockers is rejected, carrying '
        "bd 1.3.2's own words whole", () async {
      bd.intercept = (arguments) => arguments.first == 'update'
          ? BdOutput(
              exitCode: 1,
              stdout: jsonEncode({
                'error': '1 of 1 issues failed to update',
                'failed': [
                  {
                    'id': 't-1',
                    'error':
                        'updating issue: cannot close blocked issue: t-1 is '
                        'blocked by [t-2 t-3]',
                  },
                ],
              }),
            )
          : null;
      final receipt = await update([
        {'op': 'replace', 'path': '/status', 'value': 'closed'},
      ]);
      expect(bd.writes, [
        ['update', '--status=closed', '--json', '--', 't-1'],
      ]);
      const words =
          '1 of 1 issues failed to update: updating issue: cannot close '
          'blocked issue: t-1 is blocked by [t-2 t-3]';
      expect(receipt.problem!['code'], 'validation-failed');
      expect(receipt.problem!['detail'], words);
      final failure = _failureOf(receipt);
      expect(failure.kind, BdWriteFailure.rejected);
      expect(failure.message, words);
    });

    Future<AuthorityReceipt> createBlocked(
      Object? blockers, {
      String key = 'b1',
      BdScopeAuthority? through,
    }) => (through ?? authority).mutate('create-bead', {
      'type': '${scope}types/bead',
      'properties': {
        'title': 'follow-up',
        'external_ref': 'finding:1',
        'blocked_by': blockers,
      },
    }, idempotencyKey: key);

    test('a create carrying blockers is one bd create carrying --deps '
        'blocked-by each, no other bd write, confirmed by the dependencies it '
        'reads back, and a retry finds the bead by its ref', () async {
      bd.add('t-2', title: 'second');
      final receipt = await createBlocked(['t-1', 't-2']);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expectSchema(receipt.json, 'mutationReceipt');
      expect(bd.writes, [
        [
          'create',
          '--title=follow-up',
          '--type=task',
          '--priority=2',
          '--deps=blocked-by:t-1,blocked-by:t-2',
          '--external-ref=finding:1',
          '--json',
        ],
      ]);
      expect(
        bd.calls.where((call) => call.first == 'create' || call.first == 'dep'),
        hasLength(1),
      );
      expect(receipt.results.single['outcome'], 'created');
      expect(
        (receipt.results.single['resource']! as Json)['id'],
        _bead('t-000'),
      );
      expect(bd.row('t-000')['dependencies'], [
        {'issue_id': 't-000', 'depends_on_id': 't-1', 'type': 'blocks'},
        {'issue_id': 't-000', 'depends_on_id': 't-2', 'type': 'blocks'},
      ]);
      final again = await createBlocked(['t-1', 't-2'], key: 'b2');
      expect(again.status, 'completed', reason: '${again.json}');
      expect((again.results.single['resource']! as Json)['id'], _bead('t-000'));
      expect(bd.writes, hasLength(1), reason: 'a retry makes no second bead');
    });

    test('a create with no blockers, or an empty list of them, runs exactly '
        'the call a create without blocked_by runs', () async {
      final plain = await authority.mutate('create-bead', {
        'type': '${scope}types/bead',
        'properties': {'title': 'follow-up', 'external_ref': 'finding:1'},
      }, idempotencyKey: 'plain');
      expect(plain.status, 'completed', reason: '${plain.json}');
      // The next create under the same ref must make a bead, not find this.
      bd.remove('t-000');
      final empty = await createBlocked(const <Object?>[], key: 'empty');
      expect(empty.status, 'completed', reason: '${empty.json}');
      const call = [
        'create',
        '--title=follow-up',
        '--type=task',
        '--priority=2',
        '--external-ref=finding:1',
        '--json',
      ];
      expect(bd.writes, [call, call]);
      expect(bd.row('t-001')['dependency_count'], 0);
      expect(bd.row('t-001').containsKey('dependencies'), isFalse);
    });

    test('a create whose blocker the read does not serve is refused before '
        'any bd write, naming the blocker, and leaves no bead', () async {
      final before = [for (final row in bd.rows) row['id']];
      final receipt = await createBlocked(['t-1', 't-404']);
      expect(receipt.problem!['code'], 'validation-failed');
      expect(receipt.problem!['pointer'], '/properties/blocked_by/1');
      final failure = _failureOf(receipt);
      expect(failure.kind, BdWriteFailure.refused);
      expect(failure.message, contains('t-404'));
      expect(bd.writes, isEmpty);
      expect([for (final row in bd.rows) row['id']], before);
    });

    test("a blocker gone by the time bd runs is bd's refusal, rejected in "
        "bd's own words, and bd leaves no bead", () async {
      bd.add('t-2', title: 'second');
      bd.intercept = (arguments) {
        if (arguments.first == 'create') bd.remove('t-2');
        return null;
      };
      final receipt = await createBlocked(['t-2']);
      final failure = _failureOf(receipt);
      expect(failure.kind, BdWriteFailure.rejected);
      expect(failure.message, contains('t-2 not found'));
      expect(bd.writes.single.first, 'create');
      expect([for (final row in bd.rows) row['id']], ['t-1']);
    });

    test('a create bd makes without the dependency it carried fails '
        'unconfirmed, naming the dependency', () async {
      final slow = await _open(
        bd,
        interval: const Duration(milliseconds: 5),
        within: const Duration(milliseconds: 30),
      );
      addTearDown(slow.close);
      bd.intercept = (arguments) {
        if (arguments.first == 'list') {
          for (final row in bd.rows) {
            if (row['id'] == 't-000') {
              row
                ..remove('dependencies')
                ..['dependency_count'] = 0;
            }
          }
        }
        return null;
      };
      final failure = _failureOf(await createBlocked(['t-1'], through: slow));
      expect(failure.kind, BdWriteFailure.unconfirmed);
      expect(failure.instance, _bead('t-000'));
      expect(failure.message, contains('the dependency on t-1'));
    });

    test('a create bd makes with only its first blocker fails unconfirmed, '
        'naming the dependency on the second alone', () async {
      bd.add('t-2', title: 'second');
      final slow = await _open(
        bd,
        interval: const Duration(milliseconds: 5),
        within: const Duration(milliseconds: 30),
      );
      addTearDown(slow.close);
      bd.intercept = (arguments) {
        if (arguments.first == 'list') {
          for (final row in bd.rows) {
            if (row['id'] == 't-000') {
              final kept = [
                for (final dependency in row['dependencies']! as List<Object?>)
                  if ((dependency! as Json)['depends_on_id'] == 't-1')
                    dependency,
              ];
              expect(kept, hasLength(1), reason: 'bd wrote the first blocker');
              row
                ..['dependencies'] = kept
                ..['dependency_count'] = kept.length;
            }
          }
        }
        return null;
      };
      final failure = _failureOf(
        await createBlocked(['t-1', 't-2'], through: slow),
      );
      expect(failure.kind, BdWriteFailure.unconfirmed);
      expect(failure.instance, _bead('t-000'));
      expect(failure.message, contains('the dependency on t-2'));
      expect(failure.message, isNot(contains('the dependency on t-1')));
    });

    for (final (name, blockers) in <(String, Object?)>[
      ('a text', 't-1'),
      ('null', null),
      ('a list holding a number', [1]),
      ('a list holding an empty text', ['']),
      ('a list holding a comma', ['t-1,t-2']),
      ('a list naming one id twice', ['t-1', 't-1']),
    ]) {
      test('blocked_by as $name is refused before any bd write', () async {
        final failure = _failureOf(await createBlocked(blockers));
        expect(failure.kind, BdWriteFailure.refused);
        expect(failure.message, contains('blocked_by'));
        expect(bd.writes, isEmpty);
      });
    }

    test("a gate's create carrying blocked_by is refused before any bd "
        'write', () async {
      final receipt = await openGate({
        ...gate,
        'blocked_by': ['t-1'],
      });
      expect(_failureOf(receipt).kind, BdWriteFailure.refused);
      expect(bd.writes, isEmpty);
    });

    test('every failed write is read back as its kind', () async {
      final refused = _failureOf(
        await update([
          {'op': 'replace', 'path': '/notes', 'value': 'mine'},
        ], key: 'refused'),
      );
      expect(refused.kind, BdWriteFailure.refused);
      expect(refused.message, contains('appends'));

      final moved = _failureOf(
        await update(
          [
            {'op': 'add', 'path': '/metadata/k', 'value': 'v'},
          ],
          expectedRevision: 'stale',
          key: 'moved',
        ),
      );
      expect(moved.kind, BdWriteFailure.moved);

      final missing = _failureOf(
        await authority.mutate('update-bead-properties', {
          'bead': _bead('t-404'),
          'change': [
            {'op': 'add', 'path': '/metadata/k', 'value': 'v'},
          ],
        }, idempotencyKey: 'missing'),
      );
      expect(missing.kind, BdWriteFailure.failed);

      final untyped = _failureOf(
        await authority.mutate('create-bead', {
          'type': 'https://elsewhere.example/types/x',
          'properties': {'title': 'x'},
        }, idempotencyKey: 'untyped'),
      );
      expect(untyped.kind, BdWriteFailure.failed);

      for (final id in ['t-g1', 't-g2']) {
        bd.add(id, also: {'issue_type': 'gate', 'await_id': 'k'});
      }
      final taken = _failureOf(
        await openGate({
          'issue_type': 'gate',
          'await_id': 'k',
          'blocks': 't-1',
          'reason': 'r',
        }, key: 'taken'),
      );
      expect(taken.kind, BdWriteFailure.failed);
      expect(taken.message, contains('t-g2'));

      bd.intercept = (arguments) => arguments.first == 'update'
          ? BdOutput(
              exitCode: 1,
              stdout: jsonEncode({'error': 'injected merge failure'}),
            )
          : null;
      final stood = _failureOf(
        await authority.mutate('create-bead', {
          'type': '${scope}types/bead',
          'properties': {
            'title': 'made',
            'metadata': {'k': 'v'},
          },
        }, idempotencyKey: 'stood'),
      );
      expect(stood.kind, BdWriteFailure.stood);
      expect(stood.instance, _bead('t-000'));
      expect(stood.message, contains('injected merge failure'));

      final rejected = _failureOf(
        await update([
          {'op': 'add', 'path': '/metadata/k', 'value': 'v'},
        ], key: 'rejected'),
      );
      expect(rejected.kind, BdWriteFailure.rejected);
      expect(rejected.message, 'injected merge failure');

      final slow = await _open(
        bd,
        interval: const Duration(milliseconds: 5),
        within: const Duration(milliseconds: 30),
      );
      addTearDown(slow.close);
      bd.intercept = (arguments) => arguments.first == 'update'
          ? const BdOutput(exitCode: 0, stdout: '[]')
          : null;
      final unconfirmed = _failureOf(
        await slow.mutate('update-bead-properties', {
          'bead': _bead('t-1'),
          'change': [
            {'op': 'add', 'path': '/metadata/k', 'value': 'v'},
          ],
        }, idempotencyKey: 'unconfirmed'),
      );
      expect(unconfirmed.kind, BdWriteFailure.unconfirmed);
      expect(unconfirmed.instance, _bead('t-1'));
      expect(unconfirmed.message, contains('metadata.k'));

      bd.intercept = (arguments) => arguments.first == 'update'
          ? throw const BdFailure('update', 'gone', mayHaveRun: false)
          : null;
      final unrun = _failureOf(
        await slow.mutate('update-bead-properties', {
          'bead': _bead('t-1'),
          'change': [
            {'op': 'add', 'path': '/metadata/k', 'value': 'w'},
          ],
        }, idempotencyKey: 'unrun'),
      );
      expect(unrun.kind, BdWriteFailure.failed);
      expect(unrun.message, 'gone');
    });

    test('a bd that cannot be read before a write is a direct problem that '
        'binds no key', () async {
      bd.intercept = (arguments) =>
          arguments.first == 'list' ? const BdOutput(exitCode: 1) : null;
      await expectLater(
        update([
          {'op': 'add', 'path': '/metadata/k', 'value': 'v'},
        ]),
        throwsA(_problem('temporarily-unavailable')),
      );
      bd.intercept = null;
      final receipt = await update([
        {'op': 'add', 'path': '/metadata/k', 'value': 'v'},
      ]);
      expect(receipt.status, 'completed');
    });

    /// The labels the authority serves on [id] now.
    Object? servedLabels(String id) =>
        (authority.resource(_bead(id)).body['properties']! as Json)['labels'];

    for (final carried in [false, true]) {
      test('a label appended at /labels/- is --add-label on one bd update, '
          'the id after --, confirmed by a read holding it, when the read '
          '${carried ? 'carried labels' : 'carried none'}', () async {
        if (carried) {
          bd.row('t-1')['labels'] = ['held'];
          await authority.refresh();
        }
        expect(servedLabels('t-1'), carried ? ['held'] : isNull);
        final receipt = await update([
          {'op': 'add', 'path': '/labels/-', 'value': 'ready'},
        ]);
        expect(receipt.status, 'completed', reason: '${receipt.json}');
        expectSchema(receipt.json, 'mutationReceipt');
        expect(bd.writes, [
          ['update', '--add-label=ready', '--json', '--', 't-1'],
        ]);
        expect(bd.row('t-1')['labels'], [if (carried) 'held', 'ready']);
        expect(servedLabels('t-1'), contains('ready'));
      });
    }

    test('a provides label on a closed bead is its export label on the '
        'update, then bd ship, confirmed by a read holding both', () async {
      bd.row('t-1')['status'] = 'closed';
      await authority.refresh();
      final receipt = await update([
        {'op': 'add', 'path': '/labels/-', 'value': 'provides:x-1'},
      ]);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes, [
        ['update', '--add-label=export:x-1', '--json', '--', 't-1'],
        ['ship', '--json', '--', 'x-1'],
      ]);
      expect(bd.row('t-1')['labels'], ['export:x-1', 'provides:x-1']);
      expect(servedLabels('t-1'), ['export:x-1', 'provides:x-1']);
    });

    test('a provides label on a closed bead that holds its export label is '
        'bd ship alone', () async {
      bd.row('t-1')
        ..['status'] = 'closed'
        ..['labels'] = ['export:x-1'];
      await authority.refresh();
      final receipt = await update([
        {'op': 'add', 'path': '/labels/-', 'value': 'provides:x-1'},
      ]);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes, [
        ['ship', '--json', '--', 'x-1'],
      ]);
      expect(servedLabels('t-1'), ['export:x-1', 'provides:x-1']);
    });

    test("a provides label on an open bead fails with bd's own refusal of "
        'the ship, and no call forces it', () async {
      final receipt = await update([
        {'op': 'add', 'path': '/labels/-', 'value': 'provides:x-1'},
      ]);
      const words = 'issue t-1 is not closed (status: open)';
      expect(receipt.problem!['code'], 'validation-failed');
      expect(receipt.problem!['title'], bdRejectedTitle);
      expect(receipt.problem!['detail'], words);
      final failure = _failureOf(receipt);
      expect(failure.kind, BdWriteFailure.rejected);
      expect(failure.message, words);
      expect(bd.writes, [
        ['update', '--add-label=export:x-1', '--json', '--', 't-1'],
        ['ship', '--json', '--', 'x-1'],
      ]);
      for (final call in bd.calls) {
        expect(call, isNot(contains('--force')), reason: '$call');
      }
      expect(bd.row('t-1')['labels'], ['export:x-1']);
    });

    test('one change that closes a bead and appends a provides label adds '
        'the export label on the update, then closes, then ships', () async {
      final receipt = await update([
        {'op': 'replace', 'path': '/status', 'value': 'closed'},
        {'op': 'add', 'path': '/labels/-', 'value': 'provides:x-1'},
      ]);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes, [
        ['update', '--add-label=export:x-1', '--json', '--', 't-1'],
        ['update', '--status=closed', '--json', '--', 't-1'],
        ['ship', '--json', '--', 'x-1'],
      ]);
      expect(bd.row('t-1')['status'], 'closed');
      expect(bd.row('t-1')['labels'], ['export:x-1', 'provides:x-1']);
    });

    for (final (name, change, carried) in <(String, List<Json>, bool)>[
      (
        'an empty label',
        [
          {'op': 'add', 'path': '/labels/-', 'value': ''},
        ],
        true,
      ),
      (
        'a label holding a comma',
        [
          {'op': 'add', 'path': '/labels/-', 'value': 'a,b'},
        ],
        true,
      ),
      (
        'a provides label naming no capability',
        [
          {'op': 'add', 'path': '/labels/-', 'value': 'provides:'},
        ],
        true,
      ),
      (
        'a whole labels list over a read that carries none',
        [
          {
            'op': 'add',
            'path': '/labels',
            'value': ['ready'],
          },
        ],
        false,
      ),
      (
        'a whole labels list replace over a read that carries none',
        [
          {
            'op': 'replace',
            'path': '/labels',
            'value': ['ready'],
          },
        ],
        false,
      ),
      (
        'a whole labels list removal over a read that carries none',
        [
          {'op': 'remove', 'path': '/labels'},
        ],
        false,
      ),
      (
        'a provides label whose export label another bead holds',
        [
          {'op': 'add', 'path': '/labels/-', 'value': 'provides:taken'},
        ],
        true,
      ),
      (
        'a provides label added while its export label is removed',
        [
          {'op': 'remove', 'path': '/labels/1'},
          {'op': 'add', 'path': '/labels/-', 'value': 'provides:x-1'},
        ],
        true,
      ),
    ]) {
      test('$name is refused before any bd call, naming labels', () async {
        bd.row('t-1')['status'] = 'closed';
        if (carried) {
          bd.row('t-1')['labels'] = ['held', 'export:x-1'];
          bd.add(
            't-2',
            also: {
              'labels': ['export:taken'],
            },
          );
        }
        await authority.refresh();
        final receipt = await update(change);
        expect(receipt.status, 'failed');
        expectSchema(receipt.json, 'mutationReceipt');
        expect(receipt.problem!['code'], 'validation-failed');
        expect(receipt.problem!['title'], bdNoWriteTitle);
        expect(receipt.problem!['detail'], contains('labels'));
        expect(bd.writes, isEmpty);
      });
    }

    test('a moved label is refused before any bd call: the request admits '
        'no move', () async {
      bd.row('t-1')['labels'] = ['held'];
      await authority.refresh();
      await expectLater(
        update([
          {'op': 'move', 'from': '/labels/0', 'path': '/labels/-'},
        ]),
        throwsA(_problem('malformed-request')),
      );
      expect(bd.writes, isEmpty);
    });

    test('a label append bd answers with success and no read shows fails '
        'unconfirmed, naming labels', () async {
      final slow = await _open(
        bd,
        interval: const Duration(milliseconds: 5),
        within: const Duration(milliseconds: 30),
      );
      addTearDown(slow.close);
      bd.intercept = (arguments) => arguments.first == 'update'
          ? const BdOutput(exitCode: 0, stdout: '[]')
          : null;
      final receipt = await slow.mutate('update-bead-properties', {
        'bead': _bead('t-1'),
        'change': [
          {'op': 'add', 'path': '/labels/-', 'value': 'ready'},
        ],
      }, idempotencyKey: 'unconfirmed');
      expect(receipt.problem!['title'], bdUnconfirmedTitle);
      final failure = _failureOf(receipt);
      expect(failure.kind, BdWriteFailure.unconfirmed);
      expect(failure.message, contains('labels'));
    });

    test('a patch of metadata, label adds and label removes is one bd update '
        'through the metadata file, with no bd label call', () async {
      bd.row('t-1')['labels'] = ['old'];
      await authority.refresh();
      final receipt = await update([
        {
          'op': 'add',
          'path': '/metadata/finding',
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
        {'op': 'remove', 'path': '/labels/0'},
      ]);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes, [
        [
          'update',
          '--add-label=new',
          '--remove-label=old',
          _fileArgument,
          '--json',
          '--',
          't-1',
        ],
      ]);
      expect(bd.metadataFiles.single.metadata, {
        'finding': {
          'a': [1, 'b'],
        },
        'list': [1, 2],
      });
      for (final call in bd.writes) {
        expect(call.first, isNot('label'), reason: '$call');
        expect(
          call.where((argument) => argument.startsWith('--set-metadata=')),
          isEmpty,
          reason: '$call',
        );
      }
      expect(bd.row('t-1')['labels'], ['new']);
      expect(bd.row('t-1')['metadata'], {
        'other': 'kept',
        'finding': {
          'a': [1, 'b'],
        },
        'list': [1, 2],
      });
      expect(servedLabels('t-1'), ['new']);
    });

    /// Records, from inside the update that reads it, whether the metadata
    /// file existed then and whether its directory lay under the system
    /// temporary directory; answers the path it named.
    ({String? path, bool existed, bool private}) seen = (
      path: null,
      existed: false,
      private: false,
    );
    void watchFile(BdOutput? Function() answer) {
      seen = (path: null, existed: false, private: false);
      bd.intercept = (arguments) {
        if (arguments.first != 'update') return null;
        for (final argument in arguments) {
          if (_metadataPath(argument) case final path?) {
            final directory = File(path).parent;
            seen = (
              path: path,
              existed: File(path).existsSync(),
              private:
                  directory.path.startsWith(Directory.systemTemp.path) &&
                  directory.uri.pathSegments
                      .lastWhere((segment) => segment.isNotEmpty)
                      .startsWith('bdp-bd-metadata-'),
            );
          }
        }
        return answer();
      };
    }

    void expectGone() {
      final path = seen.path;
      expect(path, isNotNull);
      expect(seen.existed, isTrue);
      expect(seen.private, isTrue);
      expect(File(path!).existsSync(), isFalse);
      expect(File(path).parent.existsSync(), isFalse);
    }

    test('the metadata file is gone once bd succeeds', () async {
      watchFile(() => null);
      final receipt = await update([
        {'op': 'add', 'path': '/metadata/mine', 'value': 'v'},
      ]);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.metadataFiles.single.metadata, {'mine': 'v'});
      expectGone();
    });

    test('the metadata file is gone once bd refuses the update', () async {
      watchFile(
        () => BdOutput(exitCode: 1, stdout: jsonEncode({'error': 'injected'})),
      );
      final receipt = await update([
        {'op': 'add', 'path': '/metadata/mine', 'value': 'v'},
      ]);
      expect(receipt.status, 'failed');
      expect(receipt.problem!['code'], 'validation-failed');
      expect(receipt.problem!['title'], bdRejectedTitle);
      expect(receipt.problem!['detail'], 'injected');
      expectGone();
    });

    test('the metadata file is gone once bd cannot be run', () async {
      watchFile(
        () => throw const BdFailure('update', 'injected', mayHaveRun: false),
      );
      final receipt = await update([
        {'op': 'add', 'path': '/metadata/mine', 'value': 'v'},
      ]);
      expect(receipt.status, 'failed');
      expect(receipt.problem!['title'], bdUnrunTitle);
      expectGone();
    });

    test('a metadata object bd serves back as its JSON text fails '
        'unconfirmed, naming the key', () async {
      final slow = await _open(
        bd,
        interval: const Duration(milliseconds: 5),
        within: const Duration(milliseconds: 30),
      );
      addTearDown(slow.close);
      bd.intercept = (arguments) {
        if (arguments.first != 'update') return null;
        final row = bd.row('t-1');
        for (final argument in arguments) {
          if (_metadataPath(argument) case final path?) {
            final read =
                jsonDecode(File(path).readAsStringSync())
                    as Map<String, Object?>;
            row['metadata'] = {
              ...?row['metadata'] as Map<String, Object?>?,
              for (final MapEntry(:key, :value) in read.entries)
                key: jsonEncode(value),
            };
          }
        }
        return BdOutput(exitCode: 0, stdout: jsonEncode([row]));
      };
      final receipt = await slow.mutate('update-bead-properties', {
        'bead': _bead('t-1'),
        'change': [
          {
            'op': 'add',
            'path': '/metadata/finding',
            'value': {'a': 1},
          },
        ],
      }, idempotencyKey: 'as-text');
      expect(bd.row('t-1')['metadata'], {
        'other': 'kept',
        'finding': '{"a":1}',
      });
      expect(receipt.problem!['code'], 'revision-mismatch');
      expect(receipt.problem!['title'], bdUnconfirmedTitle);
      expect(receipt.problem!['detail'], contains('metadata.finding'));
    });

    test('a patch that sets and removes metadata keys is the update through '
        'the file, then one unsetting update', () async {
      final receipt = await update([
        {'op': 'add', 'path': '/metadata/mine', 'value': 'v'},
        {'op': 'remove', 'path': '/metadata/other'},
      ]);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes, [
        ['update', _fileArgument, '--json', '--', 't-1'],
        ['update', '--unset-metadata=other', '--json', '--', 't-1'],
      ]);
      expect(bd.metadataFiles.single.metadata, {'mine': 'v'});
      expect(bd.row('t-1')['metadata'], {'mine': 'v'});
    });

    test('a patch that removes a metadata key and adds a label is one '
        'update', () async {
      final receipt = await update([
        {'op': 'remove', 'path': '/metadata/other'},
        {'op': 'add', 'path': '/labels/-', 'value': 'x'},
      ]);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes, [
        [
          'update',
          '--add-label=x',
          '--unset-metadata=other',
          '--json',
          '--',
          't-1',
        ],
      ]);
      expect(bd.metadataFiles, isEmpty);
      expect(bd.row('t-1').containsKey('metadata'), isFalse);
      expect(bd.row('t-1')['labels'], ['x']);
    });

    test('a removed label is --remove-label on one bd update, confirmed by a '
        'read without it', () async {
      bd.row('t-1')['labels'] = ['held', 'keep'];
      await authority.refresh();
      final receipt = await update([
        {'op': 'remove', 'path': '/labels/0'},
      ]);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes, [
        ['update', '--remove-label=held', '--json', '--', 't-1'],
      ]);
      expect(bd.row('t-1')['labels'], ['keep']);
      expect(servedLabels('t-1'), ['keep']);
    });

    test('a replaced label adds the new and removes the old on one '
        'update', () async {
      bd.row('t-1')['labels'] = ['held', 'keep'];
      await authority.refresh();
      final receipt = await update([
        {'op': 'replace', 'path': '/labels/0', 'value': 'other'},
      ]);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes, [
        [
          'update',
          '--add-label=other',
          '--remove-label=held',
          '--json',
          '--',
          't-1',
        ],
      ]);
      expect(servedLabels('t-1'), ['keep', 'other']);
    });

    test('a /labels replace that drops labels adds and removes on one '
        'update', () async {
      bd.row('t-1')['labels'] = ['a', 'b'];
      await authority.refresh();
      final receipt = await update([
        {
          'op': 'replace',
          'path': '/labels',
          'value': ['b', 'c'],
        },
      ]);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes, [
        ['update', '--add-label=c', '--remove-label=a', '--json', '--', 't-1'],
      ]);
      expect(bd.row('t-1')['labels'], ['b', 'c']);
    });

    test('a /labels remove over a read that carries labels removes every '
        'label the bead holds', () async {
      bd.row('t-1')['labels'] = ['a', 'b'];
      bd.add(
        't-2',
        also: {
          'labels': ['other'],
        },
      );
      await authority.refresh();
      final receipt = await update([
        {'op': 'remove', 'path': '/labels'},
      ]);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes, [
        [
          'update',
          '--remove-label=a',
          '--remove-label=b',
          '--json',
          '--',
          't-1',
        ],
      ]);
      expect(bd.row('t-1').containsKey('labels'), isFalse);
      expect(servedLabels('t-1'), isEmpty);
    });

    test('removing the last label where no bead holds another is confirmed '
        'by the read that carries none', () async {
      bd.row('t-1')['labels'] = ['only'];
      await authority.refresh();
      expect(servedLabels('t-1'), ['only']);
      final receipt = await update([
        {'op': 'remove', 'path': '/labels/0'},
      ]);
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      expect(bd.writes, [
        ['update', '--remove-label=only', '--json', '--', 't-1'],
      ]);
      expect(bd.row('t-1').containsKey('labels'), isFalse);
      expect(servedLabels('t-1'), isNull);
    });

    test('a removed label bd still serves fails unconfirmed, naming '
        'labels', () async {
      bd.row('t-1')['labels'] = ['held'];
      final slow = await _open(
        bd,
        interval: const Duration(milliseconds: 5),
        within: const Duration(milliseconds: 30),
      );
      addTearDown(slow.close);
      bd.intercept = (arguments) => arguments.first == 'update'
          ? const BdOutput(exitCode: 0, stdout: '[]')
          : null;
      final receipt = await slow.mutate('update-bead-properties', {
        'bead': _bead('t-1'),
        'change': [
          {'op': 'remove', 'path': '/labels/0'},
        ],
      }, idempotencyKey: 'still-held');
      expect(bd.writes, [
        ['update', '--remove-label=held', '--json', '--', 't-1'],
      ]);
      expect(receipt.problem!['code'], 'revision-mismatch');
      expect(receipt.problem!['title'], bdUnconfirmedTitle);
      expect(receipt.problem!['detail'], contains('labels'));
    });

    test('a remove at /labels/0 over a read that carries no labels is '
        'refused as a change that cannot apply', () async {
      expect(servedLabels('t-1'), isNull);
      final receipt = await update([
        {'op': 'remove', 'path': '/labels/0'},
      ]);
      expect(receipt.status, 'failed');
      expect(receipt.problem!['code'], 'validation-failed');
      expect(receipt.problem!['title'], bdPatchTitle);
      expect(bd.writes, isEmpty);
    });

    group('a write bd gave no usable answer to', () {
      late BdScopeAuthority quick;

      setUp(() async => quick = await _quick(bd));
      tearDown(() => quick.close());

      Future<AuthorityReceipt> patch(
        List<Json> change, {
        String key = 'k1',
        String? expectedRevision,
      }) => quick.mutate('update-bead-properties', {
        'bead': _bead('t-1'),
        'change': change,
        'expectedRevision': ?expectedRevision,
      }, idempotencyKey: key);

      Future<AuthorityReceipt> make(Json properties, {String key = 'k1'}) =>
          quick.mutate('create-bead', {
            'type': '${scope}types/bead',
            'properties': properties,
          }, idempotencyKey: key);

      const metadata = {'op': 'add', 'path': '/metadata/k', 'value': 'v'};
      const closing = {'op': 'replace', 'path': '/status', 'value': 'closed'};
      const closeCall = ['update', '--status=closed', '--json', '--', 't-1'];
      const made = <String, Object?>{
        'title': 'made',
        'external_ref': 'issue:1',
      };
      const merged = <String, Object?>{
        ...made,
        'metadata': {'m': 'v'},
      };
      const gate = <String, Object?>{
        'issue_type': 'gate',
        'await_id': 'k',
        'blocks': 't-1',
        'reason': 'why',
      };

      /// Kills the next call of [verb] once the store has done it, [then]
      /// run first.
      void lose(String verb, {void Function()? then}) {
        var lost = false;
        bd.lose = (arguments) {
          if (lost || arguments.first != verb) return null;
          lost = true;
          then?.call();
          return _killed(verb);
        };
      }

      /// Fails every call of [verb] with [failure] before the store does it;
      /// with [readsToo], every read after it fails too.
      void failBefore(String verb, BdFailure failure, {bool readsToo = false}) {
        var failed = false;
        bd.intercept = (arguments) {
          if (arguments.first == verb) {
            failed = true;
            throw failure;
          }
          return readsToo && failed && arguments.first == 'list'
              ? const BdOutput(exitCode: 1, stdout: '{"error":"store down"}')
              : null;
        };
      }

      List<List<String>> callsOf(String verb) => [
        for (final call in bd.writes)
          if (call.first == verb) call,
      ];

      test('an update bd wrote before it was killed is answered '
          'completed', () async {
        lose('update');
        final receipt = await patch([metadata]);
        expect(receipt.status, 'completed', reason: '${receipt.json}');
        expectSchema(receipt.json, 'mutationReceipt');
        expect(bd.writes, hasLength(1));
        expect(bd.row('t-1')['metadata'], {'other': 'kept', 'k': 'v'});
      });

      test('an update whose first call was killed after bd wrote it makes no '
          'later call, and the same key writes the rest', () async {
        lose('update');
        final failure = _failureOf(await patch([metadata, closing]));
        expect(failure.kind, BdWriteFailure.unconfirmed);
        expect(failure.instance, _bead('t-1'));
        expect(failure.message, contains(_killedMessage));
        expect(failure.message, endsWith('still differ in status'));
        expect(bd.writes, hasLength(1));
        final retried = await patch([metadata, closing]);
        expect(retried.status, 'completed', reason: '${retried.json}');
        expect(bd.writes.sublist(1), [closeCall]);
      });

      test('a retry removes nothing a second time', () async {
        bd.row('t-1')['labels'] = ['old', 'keep'];
        await quick.refresh();
        const change = <Json>[
          {'op': 'remove', 'path': '/labels/0'},
          {'op': 'remove', 'path': '/metadata/other'},
          closing,
        ];
        lose('update');
        expect((await patch(change)).status, 'failed');
        final retried = await patch(change);
        expect(retried.status, 'completed', reason: '${retried.json}');
        expect(bd.row('t-1')['labels'], ['keep']);
        expect(bd.row('t-1').containsKey('metadata'), isFalse);
        expect(bd.writes.sublist(1), [closeCall]);
      });

      test('a retry that fails again is still planned over what the first run '
          'saw', () async {
        bd.row('t-1')['labels'] = ['old', 'keep'];
        await quick.refresh();
        const change = <Json>[
          {'op': 'remove', 'path': '/labels/0'},
          closing,
        ];
        lose('update');
        expect((await patch(change)).status, 'failed');
        failBefore('update', _killed('update'));
        expect((await patch(change)).status, 'failed');
        bd.intercept = null;
        final third = await patch(change);
        expect(third.status, 'completed', reason: '${third.json}');
        expect(bd.row('t-1')['labels'], ['keep']);
        expect(bd.row('t-1')['status'], 'closed');
      });

      test('a retried close with no call left to make still reports a reason '
          'another actor gave', () async {
        const change = <Json>[
          closing,
          {'op': 'add', 'path': '/close_reason', 'value': 'done'},
        ];
        bd.intercept = (arguments) {
          if (arguments.first != 'close') return null;
          bd.row('t-1')
            ..['status'] = 'closed'
            ..['close_reason'] = 'theirs';
          throw _killed('close');
        };
        expect((await patch(change)).problem!['title'], bdUnansweredTitle);
        bd.intercept = null;
        final writes = bd.writes.length;
        final retried = await patch(change);
        expect(retried.problem?['title'], bdUnconfirmedTitle);
        expect(retried.problem!['detail'], endsWith('differ in close_reason'));
        expect(bd.writes, hasLength(writes));
      });

      test('a retry at an expected revision fails as moved when part of the '
          'write landed', () async {
        final revision =
            quick.resource(_bead('t-1')).body['revision']! as String;
        lose('update');
        final first = await patch([
          metadata,
          closing,
        ], expectedRevision: revision);
        expect(first.problem!['title'], bdUnansweredTitle);
        final retried = await patch([
          metadata,
          closing,
        ], expectedRevision: revision);
        expect(_failureOf(retried).kind, BdWriteFailure.moved);
        expect(retried.problem!['title'], bdMovedTitle);
        expect(bd.writes, hasLength(1));
      });

      test('a create bd made before it was killed is answered completed with '
          'its bead', () async {
        lose('create');
        final receipt = await make(merged);
        expect(receipt.status, 'completed', reason: '${receipt.json}');
        expectSchema(receipt.json, 'mutationReceipt');
        expect(callsOf('create'), hasLength(1));
        final bead = receipt.results.single['resource']! as Json;
        expect(bead['id'], _bead('t-000'));
        expect(bd.row('t-000')['metadata'], {'m': 'v'});
      });

      test('a create is identity-taken when two beads hold its ref after a '
          'kill', () async {
        lose(
          'create',
          then: () => bd.add('t-2', also: {'external_ref': 'issue:1'}),
        );
        final receipt = await make(made);
        expect(_failureOf(receipt).kind, BdWriteFailure.failed);
        expect(receipt.problem!['code'], 'identity-taken');
        expect(receipt.problem!['title'], bdRefTakenTitle);
      });

      test('a gate create is identity-taken when two gates hold its await_id '
          'after a kill', () async {
        lose(
          'gate',
          then: () =>
              bd.add('t-2', also: {'issue_type': 'gate', 'await_id': 'k'}),
        );
        final receipt = await make(gate);
        expect(_failureOf(receipt).kind, BdWriteFailure.failed);
        expect(receipt.problem!['code'], 'identity-taken');
        expect(receipt.problem!['title'], bdGateTakenTitle);
      });

      test('a gate bd made before it was killed is found by its '
          'await_id', () async {
        lose('gate');
        final receipt = await make(gate);
        expect(receipt.status, 'completed', reason: '${receipt.json}');
        expectSchema(receipt.json, 'mutationReceipt');
        expect(callsOf('gate'), hasLength(1));
        final bead = receipt.results.single['resource']! as Json;
        expect(bead['id'], _bead('t-000'));
      });

      test('a merge bd wrote before it was killed completes the '
          'create', () async {
        lose('update');
        final receipt = await make(merged);
        expect(receipt.status, 'completed', reason: '${receipt.json}');
        expectSchema(receipt.json, 'mutationReceipt');
        expect(bd.row('t-000')['metadata'], {'m': 'v'});
      });

      test('a merge the store does not show fails as stood, and the same key '
          'merges', () async {
        failBefore('update', _killed('update'));
        final receipt = await make(merged);
        final failure = _failureOf(receipt);
        expect(receipt.problem!['title'], bdStoodTitle);
        expect(failure.kind, BdWriteFailure.stood);
        expect(failure.instance, _bead('t-000'));
        expect(failure.message, contains(_killedMessage));
        expect(failure.message, contains('metadata.m'));
        bd.intercept = null;
        final retried = await make(merged);
        expect(retried.status, 'completed', reason: '${retried.json}');
        expect(callsOf('create'), hasLength(1));
        expect(bd.row('t-000')['metadata'], {'m': 'v'});
      });

      test('a killed merge whose create differs in another field alone fails '
          'as the read-back does', () async {
        lose('update', then: () => bd.row('t-000')['title'] = 'theirs');
        final receipt = await make(merged);
        expect(_failureOf(receipt).kind, BdWriteFailure.unconfirmed);
        expect(receipt.problem!['title'], bdUnconfirmedTitle);
        expect(receipt.problem!['detail'], endsWith('differ in title'));
        final writes = bd.writes.length;
        expect((await make(merged)).json, receipt.json);
        expect(bd.writes, hasLength(writes));
      });

      final writes =
          <
            ({
              String name,
              String verb,
              Json properties,
              String? instance,
              String absent,
            })
          >[
            (
              name: 'an update',
              verb: 'update',
              properties: const {},
              instance: _bead('t-1'),
              absent: 'still differ in metadata.k',
            ),
            (
              name: 'a create',
              verb: 'create',
              properties: made,
              instance: null,
              absent: 'serves no bead under external ref issue:1',
            ),
            (
              name: "a gate's create",
              verb: 'gate',
              properties: gate,
              instance: null,
              absent: 'serves no gate under await_id k',
            ),
          ];

      for (final write in writes) {
        Future<AuthorityReceipt> submit() =>
            write.verb == 'update' ? patch([metadata]) : make(write.properties);

        Future<void> expectRetried() async {
          bd.intercept = null;
          final retried = await submit();
          expect(retried.status, 'completed', reason: '${retried.json}');
          expectSchema(retried.json, 'mutationReceipt');
        }

        test('${write.name} the store does not show after a kill is '
            'unconfirmed, and the same key runs again', () async {
          failBefore(write.verb, _killed(write.verb));
          final receipt = await submit();
          final failure = _failureOf(receipt);
          expect(receipt.problem!['title'], bdUnansweredTitle);
          expect(failure.kind, BdWriteFailure.unconfirmed);
          expect(failure.instance, write.instance);
          expect(failure.message, startsWith('$_killedMessage; '));
          expect(failure.message, contains(write.absent));
          await expectRetried();
        });

        test('${write.name} whose answer could not be read is treated as '
            'killed, and its detail says so', () async {
          failBefore(write.verb, _killed(write.verb, _garbledMessage));
          final receipt = await submit();
          expect(receipt.problem!['title'], bdUnansweredTitle);
          expect(receipt.problem!['detail'], contains('not UTF-8'));
          expect(receipt.problem!['detail'], isNot(contains('killed')));
          await expectRetried();
        });

        test('${write.name} bd could not be started for fails as before, and '
            'the same key runs again', () async {
          failBefore(
            write.verb,
            BdFailure(write.verb, 'could not start: no', mayHaveRun: false),
          );
          final receipt = await submit();
          expect(_failureOf(receipt).kind, BdWriteFailure.failed);
          expect(receipt.problem!['title'], bdUnrunTitle);
          expect(receipt.problem!['detail'], 'could not start: no');
          final after = bd.calls.skip(
            bd.calls.lastIndexWhere((call) => call.first == write.verb) + 1,
          );
          expect(after.where((call) => call.first == 'list'), isEmpty);
          await expectRetried();
        });

        test('${write.name} whose store cannot be read after a kill is '
            'unconfirmed and says why, and the same key runs again', () async {
          failBefore(write.verb, _killed(write.verb), readsToo: true);
          final receipt = await submit();
          final failure = _failureOf(receipt);
          expect(receipt.problem!['title'], bdUnansweredTitle);
          expect(failure.kind, BdWriteFailure.unconfirmed);
          expect(failure.message, contains(_killedMessage));
          expect(failure.message, contains('the store could not be read'));
          expect(failure.message, contains('store down'));
          await expectRetried();
        });
      }

      test('an update whose metadata file could not be written runs again '
          'under the same key', () async {
        final nowhere = Directory('${Directory.systemTemp.path}/none/at/all');
        final receipt = await IOOverrides.runZoned(
          () => patch([metadata]),
          getSystemTempDirectory: () => nowhere,
        );
        expect(receipt.problem!['title'], bdUnrunTitle);
        expect(receipt.problem!['detail'], contains('could not be written'));
        expect(bd.writes, isEmpty);
        final retried = await patch([metadata]);
        expect(retried.status, 'completed', reason: '${retried.json}');
      });

      test('a killed merge whose store cannot be read fails as stood, and the '
          'same key merges', () async {
        failBefore('update', _killed('update'), readsToo: true);
        final receipt = await make(merged);
        final failure = _failureOf(receipt);
        expect(receipt.problem!['title'], bdStoodTitle);
        expect(failure.kind, BdWriteFailure.stood);
        expect(failure.instance, _bead('t-000'));
        expect(failure.message, contains(_killedMessage));
        expect(failure.message, contains('the store could not be read'));
        expect(failure.message, contains('store down'));
        bd.intercept = null;
        final retried = await make(merged);
        expect(retried.status, 'completed', reason: '${retried.json}');
        expect(callsOf('create'), hasLength(1));
        expect(bd.row('t-000')['metadata'], {'m': 'v'});
      });
    });
  });

  group('the bd authority claims and releases', () {
    const claim = ['update', '--claim', '--json', '--', 't-1'];
    const unclaim = [
      'unclaim',
      '--if-assignee=station-a',
      '--json',
      '--',
      't-1',
    ];
    const claiming = <Json>[
      {'op': 'add', 'path': '/assignee', 'value': 'station-a'},
      {'op': 'replace', 'path': '/status', 'value': 'in_progress'},
    ];
    const releasing = <Json>[
      {'op': 'remove', 'path': '/assignee'},
      {'op': 'replace', 'path': '/status', 'value': 'open'},
    ];
    late FakeBd bd;
    late BdScopeAuthority authority;

    setUp(() async {
      bd = FakeBd(actor: 'station-a')..add('t-1');
      authority = await _open(bd);
    });

    tearDown(() => authority.close());

    Future<AuthorityReceipt> update(
      List<Json> change, {
      required String key,
      BdScopeAuthority? through,
    }) => (through ?? authority).mutate('update-bead-properties', {
      'bead': _bead('t-1'),
      'change': change,
    }, idempotencyKey: key);

    /// Puts `t-1` in progress, held by [holder] or by nobody.
    void inProgress([String? holder]) {
      final row = bd.row('t-1')..['status'] = 'in_progress';
      if (holder == null) {
        row.remove('assignee');
      } else {
        row['assignee'] = holder;
      }
    }

    test("a claim is made for the CLI's actor, confirmed, and repeated by its "
        'holder', () async {
      for (final key in ['first', 'again']) {
        final receipt = await update(claiming, key: key);
        expect(receipt.status, 'completed', reason: '${receipt.json}');
        expectSchema(receipt.json, 'mutationReceipt');
        final served =
            (receipt.results.single['resource']! as Json)['properties']!
                as Json;
        expect(served['assignee'], 'station-a');
        expect(served['status'], 'in_progress');
      }
      expect(bd.writes, [claim, claim]);
      expect(bd.row('t-1')['assignee'], 'station-a');
      expect(bd.row('t-1')['status'], 'in_progress');
    });

    test("a claim another holds is rejected in bd's own words and the other's "
        'claim stands', () async {
      inProgress('station-b');
      final failure = _failureOf(await update(claiming, key: 'lost'));
      expect(failure.kind, BdWriteFailure.rejected);
      expect(
        failure.message,
        '1 of 1 issues failed to update: claiming issue: issue already '
        'claimed by station-b',
      );
      expect(bd.writes, [claim]);
      expect(bd.row('t-1')['assignee'], 'station-b');
      expect(bd.row('t-1')['status'], 'in_progress');
    });

    test('no call is made after a refused one', () async {
      inProgress();
      bd.intercept = (arguments) => arguments.contains('--if-assignee=')
          ? BdOutput(
              exitCode: 13,
              stderr: jsonEncode({
                'error': '1 of 1 issues failed to update',
                'failed': [
                  {'id': 't-1', 'error': 'precondition failed: injected'},
                ],
              }),
            )
          : null;
      final failure = _failureOf(await update(claiming, key: 'reopen'));
      expect(failure.kind, BdWriteFailure.rejected);
      expect(
        failure.message,
        '1 of 1 issues failed to update: precondition failed: injected',
      );
      expect(bd.writes, [
        [
          'update',
          '--status=open',
          '--if-assignee=',
          '--if-status=in_progress',
          '--json',
          '--',
          't-1',
        ],
      ]);
    });

    test(
      "a release gives back the actor's claim, and never another's",
      () async {
        inProgress('station-a');
        final released = await update(releasing, key: 'mine');
        expect(released.status, 'completed', reason: '${released.json}');
        expectSchema(released.json, 'mutationReceipt');
        expect(bd.writes, [unclaim]);
        expect(bd.row('t-1').containsKey('assignee'), isFalse);
        expect(bd.row('t-1')['status'], 'open');

        inProgress('station-b');
        await authority.refresh();
        expect(
          (await authority.readBead(_bead('t-1'))).properties['assignee'],
          'station-b',
        );
        final before = {...bd.row('t-1')};
        final failure = _failureOf(await update(releasing, key: 'theirs'));
        expect(failure.kind, BdWriteFailure.rejected);
        expect(
          failure.message,
          'Error unclaiming t-1: assignee mismatch: t-1 is held by '
          '"station-b", expected "station-a"',
        );
        expect(bd.writes, [unclaim, unclaim]);
        expect(bd.row('t-1'), before);
      },
    );

    test('a claim and a release no read shows fail unconfirmed, naming both '
        'fields', () async {
      final slow = await _open(
        bd,
        interval: const Duration(milliseconds: 5),
        within: const Duration(milliseconds: 30),
      );
      addTearDown(slow.close);
      bd.intercept = (arguments) =>
          const {'update', 'unclaim'}.contains(arguments.first)
          ? const BdOutput(exitCode: 0, stdout: '[]')
          : null;
      final claimed = _failureOf(
        await update(claiming, key: 'claim', through: slow),
      );
      expect(claimed.kind, BdWriteFailure.unconfirmed);
      expect(claimed.message, contains('assignee, status'));

      inProgress('station-a');
      final released = _failureOf(
        await update(releasing, key: 'release', through: slow),
      );
      expect(released.kind, BdWriteFailure.unconfirmed);
      expect(released.message, contains('assignee, status'));
      expect(bd.writes, [claim, unclaim]);
    });

    test('a claim whose reopening was killed makes no claim, and the same key '
        'claims', () async {
      inProgress();
      final quick = await _quick(bd);
      addTearDown(quick.close);
      var lost = false;
      bd.lose = (arguments) {
        if (lost || arguments.first != 'update') return null;
        lost = true;
        return _killed('update');
      };
      final failure = _failureOf(
        await update(claiming, key: 'reopen', through: quick),
      );
      expect(failure.kind, BdWriteFailure.unconfirmed);
      expect(bd.writes, hasLength(1));
      expect(bd.writes.single, contains('--if-assignee='));
      final retried = await update(claiming, key: 'reopen', through: quick);
      expect(retried.status, 'completed', reason: '${retried.json}');
      expect(bd.writes.sublist(1), [claim]);
    });

    test('a release that landed before a kill is not made again', () async {
      inProgress('station-a');
      final quick = await _quick(bd);
      addTearDown(quick.close);
      var down = false;
      bd
        ..lose = (arguments) {
          if (arguments.first != 'unclaim') return null;
          down = true;
          return _killed('unclaim');
        }
        ..intercept = (arguments) => down && arguments.first == 'list'
            ? const BdOutput(exitCode: 1, stdout: '{"error":"store down"}')
            : null;
      final failure = _failureOf(
        await update(releasing, key: 'release', through: quick),
      );
      expect(failure.kind, BdWriteFailure.unconfirmed);
      down = false;
      final retried = await update(releasing, key: 'release', through: quick);
      expect(retried.status, 'completed', reason: '${retried.json}');
      expect(bd.writes, [unclaim]);
    });

    test('a claim that carries a test operation is malformed before any bd '
        'write', () async {
      await expectLater(
        update([
          {'op': 'test', 'path': '/status', 'value': 'open'},
          ...claiming,
        ], key: 'tested'),
        throwsA(_problem('malformed-request')),
      );
      expect(bd.writes, isEmpty);
    });
  });

  group('the bd authority renews and takes back claims', () {
    late FakeBd bd;
    late BdScopeAuthority authority;

    setUp(() async {
      bd = FakeBd(actor: 'station-a')..add('t-1');
      authority = await _open(bd);
    });

    tearDown(() => authority.close());

    /// Puts [id] in [status], held by [holder] or by nobody.
    void put(String id, String status, [String? holder]) {
      final row = bd.row(id)..['status'] = status;
      if (holder == null) {
        row.remove('assignee');
      } else {
        row['assignee'] = holder;
      }
    }

    BdOutput refusal(String error) =>
        BdOutput(exitCode: 1, stdout: jsonEncode({'error': error}));

    Matcher lost(Object? message) =>
        isA<BdClaimLost>().having((it) => it.message, 'message', message);

    Matcher failed(Object? message) => isA<BdClaimRenewalFailed>().having(
      (it) => it.message,
      'message',
      message,
    );

    test(
      'a renewal by the holder is one heartbeat and no whole read',
      () async {
        put('t-1', 'in_progress', 'station-a');
        final calls = bd.calls.length;
        final lists = bd.lists;
        expect(await authority.renewClaim('t-1'), isA<BdClaimRenewed>());
        expect(bd.calls.skip(calls), [
          ['heartbeat', '--json', '--', 't-1'],
        ]);
        expect(bd.lists, lists);
      },
    );

    test('a refused renewal is lost when the one whole read after it shows the '
        'claim gone', () async {
      for (final id in ['t-2', 't-3', 't-4', 't-5']) {
        bd.add(id);
      }
      await authority.refresh();
      put('t-1', 'in_progress', 'station-b');
      put('t-3', 'in_progress');
      put('t-4', 'closed', 'station-a');
      bd.remove('t-5');
      for (final (id, text) in [
        ('t-1', 'heartbeat t-1: issue already claimed by station-b'),
        ('t-2', 'heartbeat t-2: issue not claimable: t-2 status open'),
        ('t-3', 'heartbeat t-3: issue not claimable: t-3 status in_progress'),
        ('t-4', 'heartbeat t-4: issue not claimable: t-4 status closed'),
        ('t-5', 'issue t-5 not found'),
      ]) {
        final lists = bd.lists;
        expect(await authority.renewClaim(id), lost(text), reason: id);
        expect(bd.lists, lists + 1, reason: id);
        if (id == 't-1') {
          expect(
            (await authority.readBead(_bead(id))).properties['assignee'],
            'station-b',
          );
        }
      }
    });

    test(
      'a renewal is failed when bd cannot run and no read follows',
      () async {
        put('t-1', 'in_progress', 'station-a');
        bd.intercept = (arguments) => arguments.first == 'heartbeat'
            ? throw const BdFailure('heartbeat', 'gone', mayHaveRun: true)
            : null;
        final lists = bd.lists;
        expect(await authority.renewClaim('t-1'), failed('gone'));
        expect(bd.calls.last.first, 'heartbeat');
        expect(bd.lists, lists);
      },
    );

    test('a refused renewal is failed while the store still shows the actor '
        'holding the bead', () async {
      put('t-1', 'in_progress', 'station-a');
      bd.intercept = (arguments) =>
          arguments.first == 'heartbeat' ? refusal('database is locked') : null;
      final lists = bd.lists;
      expect(await authority.renewClaim('t-1'), failed('database is locked'));
      expect(bd.lists, lists + 1);
    });

    test('a refused renewal is failed when the read after it cannot be '
        'taken', () async {
      put('t-1', 'in_progress', 'station-b');
      bd.intercept = (arguments) =>
          arguments.first == 'list' ? refusal('down') : null;
      final lists = bd.lists;
      expect(
        await authority.renewClaim('t-1'),
        failed(
          allOf(
            contains('issue already claimed by station-b'),
            contains('down'),
          ),
        ),
      );
      expect(bd.lists, lists + 1);
    });

    const grace = Duration(minutes: 5);
    const startWithin = Duration(minutes: 10);

    Matcher reclaimed(List<BdLapsedClaim> claims, {Object? unread}) =>
        isA<BdReclaimed>()
            .having((it) => it.claims, 'claims', claims)
            .having((it) => it.unread, 'unread', unread);

    Matcher reclaimFailed(Object? message) =>
        isA<BdReclaimFailed>().having((it) => it.message, 'message', message);

    test('a take-back passes the grace in whole seconds rounded up and each '
        'holder', () async {
      for (final (asked, passed) in const [
        (Duration.zero, '0s'),
        (Duration(microseconds: 1), '1s'),
        (Duration(milliseconds: 1500), '2s'),
        (Duration(minutes: 10), '600s'),
      ]) {
        await authority.reclaimLapsed(
          grace: asked,
          holders: {'station-b', 'station-c'},
          startWithin: startWithin,
        );
        expect(bd.calls.last, [
          'reclaim',
          '--older-than=$passed',
          '--assignee=station-b',
          '--assignee=station-c',
          '--json',
        ]);
      }
      for (final call in bd.calls) {
        expect(call, everyElement(isNot(startsWith('--any-replica'))));
      }
    });

    test('a take-back of nothing is answered with no claims and no '
        'read', () async {
      final lists = bd.lists;
      expect(
        await authority.reclaimLapsed(
          grace: grace,
          holders: {'station-b'},
          startWithin: startWithin,
        ),
        reclaimed([]),
      );
      bd.intercept = (arguments) => arguments.first == 'reclaim'
          ? BdOutput(
              exitCode: 0,
              stdout: jsonEncode({'count': 0, 'reclaimed': <Object?>[]}),
            )
          : null;
      expect(
        await authority.reclaimLapsed(
          grace: grace,
          holders: {'station-b'},
          startWithin: startWithin,
        ),
        reclaimed([]),
      );
      expect(bd.lists, lists);
    });

    test('a take-back with no usable holder or a negative grace throws before '
        'any call', () async {
      final calls = bd.calls.length;
      for (final holders in <Set<String>>[
        {},
        {'station-b', ''},
        {'  '},
        {'station-b,station-c'},
        {'station"b'},
        {'station-b\r'},
        {'station-b\nstation-c'},
        {'station-b\u0000'},
      ]) {
        await expectLater(
          authority.reclaimLapsed(
            grace: grace,
            holders: holders,
            startWithin: startWithin,
          ),
          throwsArgumentError,
          reason: '$holders',
        );
      }
      await expectLater(
        authority.reclaimLapsed(
          grace: const Duration(seconds: -1),
          holders: {'station-b'},
          startWithin: startWithin,
        ),
        throwsArgumentError,
      );
      expect(bd.calls, hasLength(calls));
    });

    test('a take-back bd cannot make or answers unreadably is failed with why '
        'and no read', () async {
      BdOutput printed(String text) => BdOutput(exitCode: 0, stdout: text);
      final lists = bd.lists;
      for (final (answer, message) in <(BdOutput Function(), Object)>[
        (
          () => throw const BdFailure('reclaim', 'gone', mayHaveRun: true),
          'gone',
        ),
        (() => refusal('database is locked'), 'database is locked'),
        (() => printed('Reclaimed 1 issue'), isNotEmpty),
        (() => printed(''), isNotEmpty),
        (() => printed('[]'), isNotEmpty),
        (() => printed('{"count":0}'), isNotEmpty),
        (() => printed('{"reclaimed":"t-1"}'), isNotEmpty),
        (() => printed('{"reclaimed":[{"id":"t-1"}]}'), isNotEmpty),
        (
          () => printed('{"reclaimed":[{"id":1,"previous_owner":"b"}]}'),
          isNotEmpty,
        ),
      ]) {
        bd.intercept = (arguments) =>
            arguments.first == 'reclaim' ? answer() : null;
        expect(
          await authority.reclaimLapsed(
            grace: grace,
            holders: {'station-b'},
            startWithin: startWithin,
          ),
          reclaimFailed(message),
        );
        expect(bd.calls.last.first, 'reclaim');
      }
      expect(bd.lists, lists);
    });

    test('a take-back is served by the time it answers', () async {
      put('t-1', 'in_progress', 'station-b');
      await authority.refresh();
      bd.lapsed.add('t-1');
      final lists = bd.lists;
      expect(
        await authority.reclaimLapsed(
          grace: grace,
          holders: {'station-b'},
          startWithin: startWithin,
        ),
        reclaimed([(id: 't-1', previousOwner: 'station-b')]),
      );
      expect(bd.lists, lists + 1);
      final served = (await authority.readBead(_bead('t-1'))).properties;
      expect(served['status'], 'open');
      expect(served, isNot(contains('assignee')));
      expect(bd.lists, lists + 1);
    });

    test('a take-back outlives the read that fails after it', () async {
      put('t-1', 'in_progress', 'station-b');
      await authority.refresh();
      bd
        ..lapsed.add('t-1')
        ..intercept = (arguments) =>
            arguments.first == 'list' ? refusal('down') : null;
      expect(
        await authority.reclaimLapsed(
          grace: grace,
          holders: {'station-b'},
          startWithin: startWithin,
        ),
        reclaimed([
          (id: 't-1', previousOwner: 'station-b'),
        ], unread: contains('down')),
      );
      expect(
        () => authority.resource(_bead('t-1')),
        throwsA(_problem('temporarily-unavailable')),
      );
      bd.intercept = null;
      await authority.refresh();
      final served = (await authority.readBead(_bead('t-1'))).properties;
      expect(served['status'], 'open');
      expect(served, isNot(contains('assignee')));
    });

    test('a take-back waits for the write queued before it', () async {
      bd.add('t-2');
      put('t-2', 'in_progress', 'station-a');
      await authority.refresh();
      final calls = bd.calls.length;
      final claim = authority.mutate('update-bead-properties', {
        'bead': _bead('t-1'),
        'change': [
          {'op': 'add', 'path': '/assignee', 'value': 'station-a'},
          {'op': 'replace', 'path': '/status', 'value': 'in_progress'},
        ],
      }, idempotencyKey: 'claim');
      final renewal = authority.renewClaim('t-2');
      final takeBack = authority.reclaimLapsed(
        grace: grace,
        holders: {'station-b'},
        startWithin: startWithin,
      );
      expect((await claim).status, 'completed');
      expect(await renewal, isA<BdClaimRenewed>());
      expect(await takeBack, reclaimed([]));
      final verbs = [for (final call in bd.calls.skip(calls)) call.first];
      expect(verbs.where((verb) => verb == 'heartbeat'), hasLength(1));
      expect(verbs.where((verb) => verb != 'heartbeat'), [
        'list',
        'update',
        'list',
        'reclaim',
      ]);
    });

    /// A completer a test holds calls with, completed once the test ends when
    /// it has not been by then, so that closing the authority never waits.
    Completer<void> gate() {
      final completer = Completer<void>();
      addTearDown(() {
        if (!completer.isCompleted) completer.complete();
      });
      return completer;
    }

    /// Lets every call that can go on do so.
    Future<void> turn() => Future<void>.delayed(Duration.zero);

    /// Holds every `bd [verb]` until the completer answered completes.
    Completer<void> holdEvery(String verb) {
      final held = gate();
      bd.hold = (arguments) => arguments.first == verb ? held.future : null;
      return held;
    }

    /// Adds the beads [ids], each in progress and held by [holder], and reads
    /// them.
    Future<void> claimed(
      List<String> ids, [
      String holder = 'station-a',
    ]) async {
      for (final id in ids) {
        bd.add(id);
        put(id, 'in_progress', holder);
      }
      await authority.refresh();
    }

    /// Starts a write of the priority of `t-1`.
    Future<AuthorityReceipt> write() async =>
        authority.mutate('update-bead-properties', {
          'bead': _bead('t-1'),
          'change': [
            {'op': 'replace', 'path': '/priority', 'value': 1},
          ],
        }, idempotencyKey: 'priority');

    /// The beads of the heartbeats made since the first [calls] calls.
    List<String> heartbeats([int calls = 0]) => [
      for (final call in bd.calls.skip(calls))
        if (call.first == 'heartbeat') call.last,
    ];

    test('a renewal runs and answers while a write is in flight', () async {
      await claimed(['t-2']);
      final held = holdEvery('update');
      var ended = false;
      final writing = write().whenComplete(() => ended = true);
      await turn();
      expect(bd.calls.last.first, 'update');
      expect(await authority.renewClaim('t-2'), isA<BdClaimRenewed>());
      expect(bd.calls.last.first, 'heartbeat');
      expect(ended, isFalse);
      held.complete();
      expect((await writing).status, 'completed');
    });

    test('a write starts and ends while renewals are in flight', () async {
      final ids = ['t-2', 't-3', 't-4', 't-5', 't-6'];
      await claimed(ids);
      final held = holdEvery('heartbeat');
      var answered = 0;
      final renewals = [
        for (final id in ids)
          authority.renewClaim(id).whenComplete(() => answered++),
      ];
      expect((await write()).status, 'completed');
      expect(answered, 0);
      held.complete();
      expect(await Future.wait(renewals), everyElement(isA<BdClaimRenewed>()));
    });

    /// Holds a write open, asks for a take-back of the lapsed claim of `t-2`
    /// that may wait [startWithin], and lets the write go once the clock has
    /// moved on by [waited]. Answers the take-back's answer and the calls made
    /// from the write on, its own read before it left out.
    Future<(BdReclaim, List<String>)> tookBackAfter(
      Duration waited, {
      Future<void> Function(BdScopeAuthority over)? behind,
    }) async {
      final clock = TestClock();
      bd.add('t-2');
      put('t-2', 'in_progress', 'station-b');
      bd.lapsed.add('t-2');
      final over = await _open(bd, clock: clock);
      addTearDown(over.close);
      final held = holdEvery('update');
      final writing = over.mutate('update-bead-properties', {
        'bead': _bead('t-1'),
        'change': [
          {'op': 'replace', 'path': '/priority', 'value': 1},
        ],
      }, idempotencyKey: 'held');
      await turn();
      expect(bd.calls.last.first, 'update');
      final calls = bd.calls.length - 1;
      final takeBack = over.reclaimLapsed(
        grace: grace,
        holders: {'station-b'},
        startWithin: startWithin,
      );
      final after = behind?.call(over);
      clock.now = clock.now.add(waited);
      await turn();
      held.complete();
      expect((await writing).status, 'completed');
      final answer = await takeBack;
      await after;
      return (answer, [for (final call in bd.calls.skip(calls)) call.first]);
    }

    test('a take-back that waited longer than its startWithin is failed with '
        'the wait, and runs neither bd nor a read', () async {
      final (answer, verbs) = await tookBackAfter(
        startWithin + const Duration(microseconds: 1),
      );
      expect(
        answer,
        reclaimFailed(
          allOf(contains('0:10:00.000001'), contains('0:10:00.000000')),
        ),
      );
      // The write and the read that confirms it.
      expect(verbs, ['update', 'list']);
      expect(bd.row('t-2')['assignee'], 'station-b');
    });

    test('a take-back that waited exactly its startWithin runs', () async {
      final (answer, verbs) = await tookBackAfter(startWithin);
      expect(answer, reclaimed([(id: 't-2', previousOwner: 'station-b')]));
      expect(verbs, ['update', 'list', 'reclaim', 'list']);
    });

    test('a take-back with a negative startWithin throws before any call, and '
        'one of zero runs when nothing is queued', () async {
      final calls = bd.calls.length;
      await expectLater(
        authority.reclaimLapsed(
          grace: grace,
          holders: {'station-b'},
          startWithin: const Duration(microseconds: -1),
        ),
        throwsArgumentError,
      );
      expect(bd.calls, hasLength(calls));
      expect(
        await authority.reclaimLapsed(
          grace: grace,
          holders: {'station-b'},
          startWithin: Duration.zero,
        ),
        reclaimed([]),
      );
      expect(bd.calls.last.first, 'reclaim');
    });

    test('the calls queued after a take-back that was not started still '
        'run', () async {
      late final BdReclaim second;
      final (answer, verbs) = await tookBackAfter(
        const Duration(minutes: 30),
        behind: (over) async {
          final refreshed = over.refresh();
          second = await over.reclaimLapsed(
            grace: grace,
            holders: {'station-b'},
            startWithin: const Duration(hours: 1),
          );
          await refreshed;
        },
      );
      expect(answer, reclaimFailed(contains('0:30:00.000000')));
      expect(second, reclaimed([(id: 't-2', previousOwner: 'station-b')]));
      expect(verbs, ['update', 'list', 'list', 'reclaim', 'list']);
    });

    test('of six renewals four run at once and the others start in order as '
        'earlier ones end', () async {
      final ids = ['t-2', 't-3', 't-4', 't-5', 't-6', 't-7'];
      await claimed(ids);
      final held = {for (final id in ids) id: gate()};
      bd.hold = (arguments) =>
          arguments.first == 'heartbeat' ? held[arguments.last]!.future : null;
      final calls = bd.calls.length;
      final renewals = {for (final id in ids) id: authority.renewClaim(id)};
      await turn();
      expect(heartbeats(calls), ids.take(4));
      held['t-3']!.complete();
      await turn();
      expect(heartbeats(calls), ids.take(5));
      held['t-2']!.completeError(
        const BdFailure('heartbeat', 'gone', mayHaveRun: true),
      );
      expect(await renewals['t-2'], failed('gone'));
      await turn();
      expect(heartbeats(calls), ids);
      for (final id in ids.skip(2)) {
        held[id]!.complete();
      }
      for (final id in ids.skip(1)) {
        expect(await renewals[id], isA<BdClaimRenewed>(), reason: id);
      }
    });

    test('a refused renewal is judged after the write in flight, and holds no '
        'place meanwhile', () async {
      final refused = ['t-2', 't-3', 't-4', 't-5'];
      await claimed(refused, 'station-b');
      await claimed(['t-6']);
      final held = holdEvery('update');
      final calls = bd.calls.length;
      final writing = write();
      await turn();
      final renewals = [for (final id in refused) authority.renewClaim(id)];
      expect(await authority.renewClaim('t-6'), isA<BdClaimRenewed>());
      expect(
        [for (final call in bd.calls.skip(calls)) call.first],
        ['list', 'update', for (var i = 0; i < 5; i++) 'heartbeat'],
      );
      final lists = bd.lists;
      held.complete();
      expect((await writing).status, 'completed');
      final answers = await Future.wait(renewals);
      for (final (i, id) in refused.indexed) {
        expect(
          answers[i],
          lost('heartbeat $id: issue already claimed by station-b'),
        );
      }
      expect(bd.lists, lists + 4);
    });

    test('close waits for the renewals in flight, and one still waiting runs '
        'nothing', () async {
      await claimed(['t-2'], 'station-b');
      await claimed(['t-3', 't-4', 't-5', 't-6']);
      final held = holdEvery('heartbeat');
      final calls = bd.calls.length;
      final lists = bd.lists;
      final answers = <String, BdClaimRenewal>{};
      for (final id in ['t-2', 't-3', 't-4', 't-5', 't-6']) {
        unawaited(
          authority.renewClaim(id).then((answer) => answers[id] = answer),
        );
      }
      var closed = false;
      final closing = authority.close().whenComplete(() => closed = true);
      await turn();
      expect(closed, isFalse);
      held.complete();
      await closing;
      expect(answers, hasLength(5));
      expect(
        answers['t-2'],
        failed(
          allOf(
            contains('issue already claimed by station-b'),
            contains('the authority is closed'),
          ),
        ),
      );
      for (final id in ['t-3', 't-4', 't-5']) {
        expect(answers[id], isA<BdClaimRenewed>(), reason: id);
      }
      expect(answers['t-6'], failed('the authority is closed'));
      expect(heartbeats(calls), ['t-2', 't-3', 't-4', 't-5']);
      expect(bd.lists, lists);
    });

    test('a closed authority and one with no named actor make no lease '
        'call', () async {
      final nobody = FakeBd(actor: '')..add('t-1');
      final unnamed = await _open(nobody);
      addTearDown(unnamed.close);
      await authority.close();
      for (final (cli, over, why) in [
        (bd, authority, 'closed'),
        (nobody, unnamed, 'no named actor'),
      ]) {
        final calls = cli.calls.length;
        expect(await over.renewClaim('t-1'), failed(contains(why)));
        expect(
          await over.reclaimLapsed(
            grace: grace,
            holders: {'station-b'},
            startWithin: startWithin,
          ),
          reclaimFailed(contains(why)),
        );
        expect(cli.calls, hasLength(calls));
      }

      final closing = await _open(bd);
      put('t-1', 'in_progress', 'station-b');
      bd.lapsed.add('t-1');
      late final Future<void> closed;
      bd.intercept = (arguments) {
        if (arguments.first == 'reclaim') closed = closing.close();
        return null;
      };
      expect(
        await closing.reclaimLapsed(
          grace: grace,
          holders: {'station-b'},
          startWithin: startWithin,
        ),
        reclaimed([
          (id: 't-1', previousOwner: 'station-b'),
        ], unread: contains('closed')),
      );
      await closed;

      // This one last read the bead as open, so a renewal judged by that
      // read, now that the close lets no other be taken, would be lost.
      put('t-1', 'open');
      bd.intercept = null;
      final renewing = await _open(bd);
      put('t-1', 'in_progress', 'station-b');
      late final Future<void> ended;
      bd.intercept = (arguments) {
        if (arguments.first == 'heartbeat') ended = renewing.close();
        return null;
      };
      final lists = bd.lists;
      expect(
        await renewing.renewClaim('t-1'),
        failed(
          allOf(
            contains('issue already claimed by station-b'),
            contains('the authority is closed'),
          ),
        ),
      );
      expect(bd.lists, lists);
      await ended;
    });
  });

  group("the bd authority follows bd's events journal", () {
    const interval = Duration(milliseconds: 5);
    const setting = ['config', 'get', 'events-journal', '--json'];
    late FakeBd bd;
    late TestClock clock;

    setUp(() {
      clock = TestClock();
      bd = FakeBd()..journal = true;
      bd
        ..add('t-1', title: 'first')
        ..add('t-2', title: 'second');
    });

    Future<BdScopeAuthority> follow() async {
      final authority = await _open(bd, interval: interval, clock: clock);
      addTearDown(authority.close);
      return authority;
    }

    /// Waits, at most five seconds, until [done] holds.
    Future<void> until(bool Function() done, String what) async {
      final waited = Stopwatch()..start();
      while (!done()) {
        if (waited.elapsed > const Duration(seconds: 5)) {
          fail('waited five seconds for $what');
        }
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
    }

    /// Waits until the fake has answered [n] more `bd events tail` calls.
    Future<void> tails(int n) {
      final target = bd.tails + n;
      return until(() => bd.tails >= target, '$n journal ticks');
    }

    List<String> lastTail() =>
        bd.calls.lastWhere((call) => call.first == 'events');

    int settingReads() =>
        bd.calls.where((call) => call.join(' ') == setting.join(' ')).length;

    /// Fails the next `bd events tail` with [answer], then passes calls on.
    void failNextTail(BdOutput answer) {
      var spent = false;
      bd.intercept = (arguments) {
        if (spent || arguments.first != 'events') return null;
        spent = true;
        return answer;
      };
    }

    /// Expects one whole read past [lists] after an untrusted tick, a
    /// baseline at the journal's head, and quiet ticks that read nothing.
    Future<void> expectRebaselined(int lists) async {
      await until(() => bd.lists == lists + 1, 'the whole read');
      final head = bd.events.last['seq']! as int;
      await tails(3);
      expect(bd.lists, lists + 1);
      expect(lastTail(), ['events', 'tail', '--since=${head - 1}', '--json']);
    }

    test('quiet ticks read nothing past the whole read open takes, one '
        'events tail each', () async {
      final authority = await follow();
      expect(authority.followsJournal, isTrue);
      expect(authority.safetyInterval, interval * 30);
      expect(bd.lists, 1);
      final opened = bd.calls.length;
      await tails(5);
      expect(bd.lists, 1);
      final ticks = bd.calls.skip(opened).toList();
      expect(ticks.length, greaterThanOrEqualTo(5));
      expect(ticks, everyElement(['events', 'tail', '--since=1', '--json']));
    });

    test('a bead another actor adds is read whole once on the next tick and '
        'reaches the changefeed, and the tick after reads nothing', () async {
      final authority = await follow();
      await tails(2);
      final mark = _head(authority);
      bd.add('t-3', title: 'third');
      await until(
        () => _groupsAfter(authority, mark).isNotEmpty,
        'the change group',
      );
      expect(bd.lists, 2);
      final group = _groupsAfter(authority, mark).single;
      expect(
        (group['events']! as List<Object?>).cast<Json>().map(
          (event) => (event['type'], event['subject']),
        ),
        [('created', _bead('t-3'))],
      );
      await tails(3);
      expect(bd.lists, 2);
      expect(lastTail(), ['events', 'tail', '--since=2', '--json']);
    });

    for (final (name, configure) in [
      ('is off', (FakeBd bd) => bd.journal = false),
      (
        'cannot be read',
        (FakeBd bd) =>
            bd.intercept = (arguments) =>
                arguments.first == 'config' && arguments[1] == 'get'
                ? const BdOutput(exitCode: 1, stdout: '{"error": "no config"}')
                : null,
      ),
    ]) {
      test('a store whose journal setting $name is polled with whole reads, '
          'and its journal is never read', () async {
        configure(bd);
        final authority = await follow();
        expect(authority.followsJournal, isFalse);
        await until(() => bd.lists >= 4, 'four whole reads');
        expect(bd.tails, 0);
        expect(settingReads(), 1);
      });
    }

    for (final (name, answer) in [
      (
        'exits non-zero',
        const BdOutput(exitCode: 1, stdout: '{"error": "journal unreadable"}'),
      ),
      (
        'prints a line that is no JSON',
        const BdOutput(exitCode: 0, stdout: 'x\n'),
      ),
      (
        'prints a record with no integer seq',
        const BdOutput(exitCode: 0, stdout: '{"seq": "2", "ts": "t"}\n'),
      ),
      (
        'prints a record with no text ts',
        const BdOutput(exitCode: 0, stdout: '{"seq": 2}\n'),
      ),
    ]) {
      test('a tick whose events tail $name reads whole once and takes the '
          "journal's head again", () async {
        await follow();
        await tails(1);
        failNextTail(answer);
        await expectRebaselined(1);
      });
    }

    test('a journal whose head fell below the last seq seen is read whole '
        'once, and its head taken again', () async {
      final authority = await follow();
      await tails(1);
      final mark = _head(authority);
      bd
        ..restartJournal()
        ..add('t-3');
      await expectRebaselined(1);
      expect(bd.events.last['seq'], 1);
      expect(_groupsAfter(authority, mark), hasLength(1));
    });

    test('a journal whose record at the last seq seen has another ts is read '
        'whole once, and its head taken again', () async {
      await follow();
      await tails(1);
      bd
        ..restartJournal()
        ..add('t-3')
        ..add('t-4');
      expect(bd.events.last['seq'], 2);
      await expectRebaselined(1);
    });

    test('a tail whose seqs do not rise is read whole once, and the '
        "journal's head taken again", () async {
      await follow();
      await tails(1);
      final last = jsonEncode(bd.events.last);
      failNextTail(BdOutput(exitCode: 0, stdout: '$last\n$last\n'));
      await expectRebaselined(1);
    });

    test(
      "a baseline bd refuses as below the journal's retained window takes "
      'the head from its floor, and the authority follows the journal',
      () async {
        bd
          ..add('t-3')
          ..pruneBelow(3);
        final authority = await follow();
        expect(authority.followsJournal, isTrue);
        expect(
          bd.calls.where((call) => call.first == 'events').take(2).toList(),
          [
            ['events', 'tail', '--since=0', '--json'],
            ['events', 'tail', '--since=2', '--json'],
          ],
        );
        await tails(3);
        expect(bd.lists, 1);
        expect(lastTail(), ['events', 'tail', '--since=2', '--json']);
      },
    );

    test('a safety whole read runs once the clock reaches the safety interval '
        'past the last whole read, and carries a change the journal did not '
        'record', () async {
      final authority = await follow();
      await tails(1);
      final mark = _head(authority);
      bd.row('t-1')['title'] = 'edited by bd sql';
      clock.now = clock.now.add(
        authority.safetyInterval - const Duration(milliseconds: 1),
      );
      await tails(3);
      expect(bd.lists, 1);
      expect(_groupsAfter(authority, mark), isEmpty);
      clock.now = clock.now.add(const Duration(milliseconds: 1));
      await until(() => bd.lists == 2, 'the safety read');
      expect(settingReads(), 2);
      await until(
        () => _groupsAfter(authority, mark).isNotEmpty,
        'the change group',
      );
      final properties =
          authority.resource(_bead('t-1')).body['properties']! as Json;
      expect(properties['title'], 'edited by bd sql');
      expect(authority.followsJournal, isTrue);
      await tails(3);
      expect(bd.lists, 2);
    });

    test('a safety read that finds the journal turned off drops to polling '
        'with whole reads', () async {
      final authority = await follow();
      await tails(1);
      bd.journal = false;
      clock.now = clock.now.add(authority.safetyInterval);
      await until(() => bd.lists == 2, 'the safety read');
      await until(() => !authority.followsJournal, 'polling mode');
      final tailed = bd.tails;
      await until(() => bd.lists >= 5, 'whole reads on every tick');
      expect(bd.tails, tailed);
      expect(settingReads(), 2);
    });

    test('a write reads back by its own narrow read, and makes no events or '
        'config call among its writes', () async {
      final authority = await follow();
      await tails(1);
      final receipt = await authority.mutate('update-bead-properties', {
        'bead': _bead('t-1'),
        'change': [
          {'op': 'replace', 'path': '/status', 'value': 'in_progress'},
        ],
      }, idempotencyKey: 'k1');
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      final written = bd.calls.indexWhere((call) => call.first == 'update');
      expect(
        bd.calls.skip(written + 1).takeWhile((call) => call.first != 'events'),
        anyElement(bdListArgumentsOf(['t-1'])),
      );
      expect(bd.writes, [
        ['update', '--status=in_progress', '--json', '--', 't-1'],
      ]);
      expect(
        bd.writes.where(
          (call) => call.first == 'events' || call.first == 'config',
        ),
        isEmpty,
      );
    });
  });
}
