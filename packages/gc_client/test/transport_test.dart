import 'dart:convert';
import 'dart:io';

import 'package:gc_client/gc_client.dart';
import 'package:gc_client/testing.dart';
import 'package:test/test.dart';

/// The package root: `dart test` runs here.
final package = Directory.current.path;

/// The fixture directory both fakes serve.
final fixtures = '$package/test/fixtures';

// The one transport test: SubprocessGcClient spawns test/fake-gc.sh,
// first on PATH as `gc`, and the command lines the bash fake logs are pinned
// exactly.
void main() {
  late Directory tmp;
  late File log;

  /// The transport with the bash fake first on PATH, and [extra] variables.
  SubprocessGcClient transport([Map<String, String> extra = const {}]) =>
      SubprocessGcClient(
        environment: {
          'PATH': '${tmp.path}/bin:${Platform.environment['PATH']}',
          'GC_FIXTURES': fixtures,
          'FAKE_GC_LOG': log.path,
          ...extra,
        },
      );

  /// What the bash fake logged since the last [setUp].
  List<String> logged() => log.readAsLinesSync();

  setUpAll(() async {
    tmp = await Directory.systemTemp.createTemp('gc-transport.');
    Directory('${tmp.path}/bin').createSync();
    Link('${tmp.path}/bin/gc').createSync('$package/test/fake-gc.sh');
    log = File('${tmp.path}/gc.log')..writeAsStringSync('');
    // Nothing below may reach a real gc: the bash fake must answer first.
    final bead = await transport().showBead('fx-step');
    if (bead.title != 'A step bead') {
      throw StateError('gc on PATH is not test/fake-gc.sh');
    }
  });
  tearDownAll(() => tmp.deleteSync(recursive: true));
  setUp(() => log.writeAsStringSync(''));

  test('showBead serves the fixtures through the bash fake', () async {
    final step = await transport().showBead('fx-step');
    expect(step.metadata['gc.root_bead_id'], 'fx-root');
    final work = await transport().showBead('fx-work');
    expect(work.description, 'What to build.');
    expect(work.metadata, {'validation_plan': 'bash tests/run.sh'});
    expect(logged(), ['bd show fx-step --json', 'bd show fx-work --json']);
  });

  test('a missing bead is refused with the bash fake words', () {
    expect(
      transport().showBead('fx-missing'),
      throwsA(
        isA<GcRefusal>().having(
          (e) => e.message,
          'message',
          'gc bd show fx-missing exited 1: fake-gc: no fixture for bead '
              'fx-missing (looked in $fixtures/fx-missing.json)',
        ),
      ),
    );
  });

  test('every write is logged as the bash seat logged it', () async {
    final gc = transport();
    await gc.updateMetadata('fx-step', {
      'example.a': '1',
      'example.b': 'two words',
    });
    await gc.closeBead('fx-step', const Passed());
    await gc.closeBead(
      'fx-step',
      const Failed(FailureClass.hard, 'line one\nline two'),
    );
    await gc.release('fx-root', status: 'in_progress');
    await gc.appendNotes('fx-work', 'a note');
    await gc.mail('human', 'a subject', 'a body');
    await gc.patchBead(
      'fx-work',
      metadata: {
        'example.ledger': {'n': 1},
      },
      addLabels: {'findings:open'},
      removeLabels: {'findings:waiting'},
    );
    await gc.patchBead('fx-work', acceptance: '- [ ] it works');
    expect(
      await gc.createBead(title: 'A follow-up', dependsOn: ['fx-work']),
      'fx-new-1',
    );
    expect(logged(), [
      'bd update fx-step --set-metadata example.a=1 '
          '--set-metadata example.b=two words',
      'bd update fx-step --set-metadata gc.outcome=pass --status closed',
      'bd update fx-step --set-metadata gc.outcome=fail '
          '--set-metadata gc.failure_class=hard '
          '--set-metadata gc.failure_reason=line one line two --status closed',
      'bd update fx-root --status in_progress --assignee  --force',
      'bd update fx-work --append-notes a note',
      'mail send human -s a subject -m a body',
      'bd update fx-work --metadata {"example.ledger":{"n":1}} '
          '--add-label findings:open --remove-label findings:waiting',
      'bd update fx-work --acceptance - [ ] it works',
      'bd create --title A follow-up --type task --priority 2 '
          '--deps blocked-by:fx-work --json',
    ]);
  });

  test(
    'a refused write is logged, then refused as the fake refuses it',
    () async {
      final refused = isA<GcRefusal>().having(
        (e) => e.message,
        'message',
        'gc bd update fx-step exited 1',
      );
      await expectLater(
        transport({
          'FAKE_GC_FAIL_UPDATE': 'fx-step',
        }).updateMetadata('fx-step', {'k': 'v'}),
        throwsA(refused),
      );
      await expectLater(
        FakeGcClient(
          fixtures,
          refuseWrites: {'fx-step'},
        ).updateMetadata('fx-step', {'k': 'v'}),
        throwsA(refused),
      );
      expect(logged(), ['bd update fx-step --set-metadata k=v']);
    },
  );

  test('the reads the bash fake logs are logged', () async {
    final gc = transport();
    expect((await gc.convoyStatus('fx-convoy')).soleChild, 'fx-work');
    expect(
      [for (final b in await gc.searchBeads('fx-query', limit: 5)) b.id],
      ['fx-work', 'fx-prior'],
    );
    expect(logged(), ['convoy status fx-convoy', 'bd search fx-query']);
  });

  test('a .fail fixture fails the read, read as gc reads it', () {
    expect(
      transport().searchBeads('fx-down', limit: 5),
      throwsA(
        isA<GcTransportException>().having(
          (e) => e.message,
          'message',
          'gc bd search fx-down exited 1: '
              'dial tcp 127.0.0.1:3307: connect: connection refused',
        ),
      ),
    );
  });

  /// The run fixtures (runs/README.md).
  final runs = '$fixtures/runs';

  /// The ids of the show files of runs/: every `.json` file whose name
  /// starts with neither `deps-` nor `ready-`, sorted.
  List<String> showIds() => [
    for (final file in Directory(runs).listSync().whereType<File>())
      if (file.uri.pathSegments.last case final name
          when name.endsWith('.json') &&
              !name.startsWith('deps-') &&
              !name.startsWith('ready-'))
        name.substring(0, name.length - '.json'.length),
  ]..sort();

  test('every show file of runs/ is gc bd show\'s one-element array whose '
      'row is the bead the file names', () {
    final ids = showIds();
    expect(ids, isNotEmpty);
    for (final id in ids) {
      final json = jsonDecode(File('$runs/$id.json').readAsStringSync());
      expect(json, isA<List<Object?>>().having((l) => l.length, 'length', 1));
      expect(
        ((json as List<Object?>).single as Map<String, Object?>)['id'],
        id,
      );
    }
  });

  test('gc bd show of several ids prints one array of the rows the bash '
      'fake holds, in the order asked, leaving out an id it holds none '
      'for', () async {
    final ids = showIds();
    final asked = [ids.first, 'lp-none', ...ids.skip(1)];
    final result = await Process.run(
      '${tmp.path}/bin/gc',
      ['bd', 'show', ...asked, '--json'],
      environment: {'GC_FIXTURES': runs, 'FAKE_GC_LOG': log.path},
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect([
      for (final row in jsonDecode(result.stdout as String) as List<Object?>)
        (row as Map<String, Object?>)['id'],
    ], ids);
    expect(logged(), ['bd show ${asked.join(' ')} --json']);
  });

  group('listByRoot, through the bash fake, on runs gc 1.5.1 printed', () {
    /// What the bash fake logs for the five membership reads of run [root],
    /// in order.
    List<String> membership(String root) => [
      'bd dep list $root --direction=up --json',
      for (final status in ['open', 'in_progress', 'blocked', 'closed'])
        'ready --status $status --include-ephemeral '
            '--metadata-field gc.root_bead_id=$root --json',
    ];

    /// What the bash fake logs for the six reads of run [root] whose union
    /// holds [ids]: the membership reads, then one gc bd show over [ids].
    List<String> reads(String root, List<String> ids) => [
      ...membership(root),
      'bd show ${ids.join(' ')} --json',
    ];

    /// The beads listByRoot lists for [root], by id, from [dir].
    Future<Map<String, Bead>> list(String root, [String? dir]) async => {
      for (final bead in await transport({
        'GC_FIXTURES': dir ?? runs,
      }).listByRoot(root))
        bead.id: bead,
    };

    test(
      'a single-store run: the dependents read lists the deferred step and '
      'the blocked finalize bead gc ready --status blocked left out',
      () async {
        final beads = await list('si-rvf');
        const ids = ['si-4wx', 'si-cif', 'si-cwx', 'si-ky1', 'si-zop'];
        expect(logged(), reads('si-rvf', ids));
        expect(beads.keys, ids);
        expect(beads['si-cif']!.status, 'deferred');
        expect(beads['si-zop']!.status, 'blocked');
        // Read by both, si-ky1 is its gc bd show row: its dates and the
        // dependency rows that row prints. Timestamps in UTC with Z are kept
        // as gc printed them.
        expect(beads['si-ky1']!.closedAt, '2026-12-08T00:20:26Z');
        expect(beads['si-ky1']!.startedAt, '2026-12-08T00:20:16Z');
        expect(
          beads['si-ky1']!.dependencies,
          contains(const BeadDependency(id: 'si-rvf', type: 'tracks')),
        );
        expect(beads['si-4wx']!.startedAt, '2026-12-08T00:20:27Z');
        expect(beads['si-ky1']!.metadata['gc.root_bead_id'], 'si-rvf');
      },
    );

    test('a run migrated into the split: every step, each as gc bd show '
        'printed it, dated and tracking the root', () async {
      final beads = await list('ci-740');
      const ids = ['ci-4oa', 'ci-7c2', 'ci-uzi', 'ci-vrv', 'ci-xjq'];
      expect(logged(), reads('ci-740', ids));
      expect(beads.keys, ids);
      for (final bead in beads.values) {
        expect(
          bead.dependencies,
          contains(const BeadDependency(id: 'ci-740', type: 'tracks')),
        );
      }
      expect(beads['ci-uzi']!.status, 'closed');
      expect(beads['ci-uzi']!.closedAt, '2026-12-07T23:51:40Z');
      expect(beads['ci-uzi']!.startedAt, '2026-12-07T23:51:40Z');
      expect(beads['ci-4oa']!.startedAt, '2026-12-07T23:51:40Z');
    });

    test('a run minted after the split: every step, the deferred one '
        'included, its timestamps at a local offset read', () async {
      final beads = await list('gcg-1025');
      const ids = ['gcg-1026', 'gcg-1027', 'gcg-1028', 'gcg-1029', 'gcg-1030'];
      expect(logged(), reads('gcg-1025', ids));
      expect(beads.keys, ids);
      expect(beads['gcg-1029']!.status, 'deferred');
      expect(beads['gcg-1029']!.metadata['gc.step_ref'], 'probe-graph.step-d');
      expect(beads['gcg-1026']!.closedAt, '2026-12-07T17:55:27.426582-06:00');
    });

    test('a run with a second loop iteration: its beads, which track the '
        "iteration's scope and not the root, come from gc ready and are "
        'dated by gc bd show', () async {
      final beads = await list('houston-3wlo1');
      const ids = ['houston-1okmf', 'houston-j3xuz', 'houston-l1pc8'];
      expect(logged(), reads('houston-3wlo1', ids));
      expect(beads.keys, ids);
      expect(
        beads['houston-j3xuz']!.metadata['gc.step_ref'],
        'code.spec-check.iteration.2.coherence',
      );
      expect(
        beads['houston-j3xuz']!.dependencies,
        contains(const BeadDependency(id: 'houston-l1pc8', type: 'tracks')),
      );
      // gc ready printed houston-j3xuz without closed_at; gc bd show prints it.
      expect(beads['houston-j3xuz']!.closedAt, '2026-10-27T04:22:11Z');
      // houston-1okmf, which both reads reached, is its gc bd show row.
      expect(beads['houston-1okmf']!.closedAt, '2026-10-27T04:46:16Z');
      expect(
        beads['houston-1okmf']!.dependencies,
        contains(const BeadDependency(id: 'houston-3wlo1', type: 'tracks')),
      );
    });

    test('a loop that ran twice on a single-store city: gc ready prints its '
        'second iteration undated, and gc bd show dates every bead', () async {
      // The premise: neither gc ready file prints a date.
      for (final status in ['closed', 'in_progress']) {
        final rows =
            jsonDecode(
                  File('$runs/ready-lp-0r1-$status.json').readAsStringSync(),
                )
                as List<Object?>;
        expect(rows, isNotEmpty);
        for (final row in rows.cast<Map<String, Object?>>()) {
          expect(
            row.containsKey('started_at'),
            isFalse,
            reason: row['id'] as String?,
          );
          expect(
            row.containsKey('closed_at'),
            isFalse,
            reason: row['id'] as String?,
          );
        }
      }
      final beads = await list('lp-0r1');
      const ids = ['lp-1st', 'lp-2wk', 'lp-2sc', 'lp-2st'];
      expect(logged(), reads('lp-0r1', ids));
      expect(beads.keys, ids);
      expect(
        {
          for (final MapEntry(:key, :value) in beads.entries)
            key: (value.status, value.startedAt, value.closedAt),
        },
        {
          'lp-1st': ('closed', '2026-12-17T10:00:00Z', '2026-12-17T10:05:00Z'),
          'lp-2wk': ('in_progress', '2026-12-17T10:16:00Z', null),
          'lp-2sc': ('closed', '2026-12-17T10:06:00Z', '2026-12-17T10:20:00Z'),
          'lp-2st': ('closed', '2026-12-17T10:07:00Z', '2026-12-17T10:15:00Z'),
        },
      );
      expect(beads['lp-2st']!.notes, 'second pass');
      expect(beads['lp-2st']!.labels, ['spec:2']);
    });

    test('a bead gc bd show prints no row for fails the list, naming '
        'it', () async {
      final dir = Directory('${tmp.path}/si-rvf')..createSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      const ids = ['si-4wx', 'si-cif', 'si-cwx', 'si-ky1', 'si-zop'];
      for (final name in [
        'deps-si-rvf',
        for (final status in ['open', 'in_progress', 'blocked', 'closed'])
          'ready-si-rvf-$status',
        for (final id in ids)
          if (id != 'si-cwx') id,
      ]) {
        File('$runs/$name.json').copySync('${dir.path}/$name.json');
      }
      await expectLater(
        list('si-rvf', dir.path),
        throwsA(
          isA<GcTransportException>()
              .having(
                (e) => e.message,
                'message',
                'gc bd show printed no row for si-cwx',
              )
              .having((e) => e.exitCode, 'exitCode', 0),
        ),
      );
      expect(logged(), reads('si-rvf', ids));
    });

    test('a read the bash fake fails fails the list, and no read after it '
        'runs', () async {
      final dir = Directory('${tmp.path}/failing')..createSync();
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/ready-r-1-blocked.fail').writeAsStringSync(
        'dial tcp 127.0.0.1:3307: connect: connection refused\n',
      );
      await expectLater(
        transport({'GC_FIXTURES': dir.path}).listByRoot('r-1'),
        throwsA(
          isA<GcTransportException>().having(
            (e) => e.message,
            'message',
            'gc ready exited 1: '
                'dial tcp 127.0.0.1:3307: connect: connection refused',
          ),
        ),
      );
      expect(logged(), membership('r-1').take(4));
    });
  });

  test('sling hands gc its arguments and answers its exit status, as the '
      'in-process fake does', () async {
    const args = [
      'mingle/houston.judge',
      'fx-work',
      '--on',
      'code',
      '--var',
      'review_shape=docs',
    ];
    expect(await transport().sling(args), 0);
    expect(await transport({'FAKE_GC_SLING_RC': '4'}).sling(args), 4);
    expect(await FakeGcClient(fixtures, slingExitCode: 4).sling(args), 4);
    expect(logged(), [
      'sling mingle/houston.judge fx-work --on code --var review_shape=docs',
      'sling mingle/houston.judge fx-work --on code --var review_shape=docs',
    ]);
  });

  test('claimHook gets no answer from the bash fake', () {
    expect(
      transport().claimHook(),
      throwsA(
        isA<GcTransportException>().having(
          (e) => e.message,
          'message',
          'gc hook printed unexpected output: (empty)',
        ),
      ),
    );
  });

  test('a gc that cannot start is a transport failure', () {
    expect(
      SubprocessGcClient(
        executable: '${tmp.path}/no-such-gc',
      ).showBead('fx-step'),
      throwsA(
        isA<GcTransportException>().having(
          (e) => e.message,
          'message',
          startsWith('gc bd show fx-step could not start: '),
        ),
      ),
    );
  });

  test('the in-process fake answers every read but listByRoot as the bash '
      'fake does', () async {
    // listByRoot is left out: the transport makes six reads, which the
    // bash fake serves from runs/, while FakeGcClient keeps serving
    // list-<root>.json as it did when the transport made one.
    final gc = transport();
    final fake = FakeGcClient(fixtures);
    for (final read in <Future<Object?> Function(GcClient)>[
      (c) => c.showBead('fx-step'),
      (c) => c.showBead('fx-work'),
      (c) => c.showBead('fx-root'),
      (c) => c.showBead('fx-missing'),
      (c) => c.convoyStatus('fx-convoy'),
      (c) => c.convoyStatus('fx-pair'),
      (c) => c.convoyStatus('fx-none'),
      (c) => c.searchBeads('fx-query', limit: 5),
      (c) => c.searchBeads('fx-nothing', limit: 5),
      (c) => c.searchBeads('fx-down', limit: 5),
    ]) {
      expect(await describe(() => read(fake)), await describe(() => read(gc)));
    }
  });
}

/// What [call] answers, or how it fails, as one line.
Future<String> describe(Future<Object?> Function() call) async {
  try {
    return switch (await call()) {
      final Bead bead => _bead(bead),
      final List<Bead> beads => beads.map(_bead).join('; '),
      final Convoy convoy => 'convoy ${convoy.id} ${convoy.children}',
      final other => '$other',
    };
  } on GcException catch (error) {
    return '${error.runtimeType} ${error.exitCode}: ${error.message}';
  }
}

String _bead(Bead bead) => [
  bead.id,
  bead.title,
  bead.description,
  bead.design,
  bead.acceptanceCriteria,
  bead.notes,
  bead.status,
  bead.issueType,
  bead.startedAt,
  bead.closedAt,
  bead.metadata,
].join('|');
