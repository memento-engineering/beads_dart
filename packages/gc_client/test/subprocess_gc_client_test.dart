import 'dart:convert';
import 'dart:io';

import 'package:gc_client/gc_client.dart';
import 'package:test/test.dart';

/// One run of `gc` that a [Runner] answered.
typedef Run = ({
  String executable,
  List<String> arguments,
  String? workingDirectory,
  Map<String, String>? environment,
});

/// A [GcRunner] that answers every run with [exitCode], [stdout] and
/// [stderr], or throws [error], and records each run in [runs].
final class Runner {
  Runner({this.exitCode = 0, this.stdout = '', this.stderr = '', this.error});

  final int exitCode;
  final String stdout;
  final String stderr;
  final ProcessException? error;
  final runs = <Run>[];

  Future<ProcessResult> call(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    runs.add((
      executable: executable,
      arguments: arguments,
      workingDirectory: workingDirectory,
      environment: environment,
    ));
    if (error case final error?) throw error;
    return ProcessResult(1, exitCode, stdout, stderr);
  }
}

/// A [GcRunner] that answers its run number `n` (from 0) with the exit
/// code, stdout and stderr [answers] holds for `n`, and every other run with
/// exit 0 and `[]`, recording each run in [runs].
final class Scripted {
  Scripted([this.answers = const {}]);

  final Map<int, (int, String, String)> answers;
  final runs = <Run>[];

  Future<ProcessResult> call(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    final (exitCode, stdout, stderr) = answers[runs.length] ?? (0, '[]', '');
    runs.add((
      executable: executable,
      arguments: arguments,
      workingDirectory: workingDirectory,
      environment: environment,
    ));
    return ProcessResult(1, exitCode, stdout, stderr);
  }
}

const drained =
    '{"schema_version":"1","ok":true,"command":"hook","action":"drain",'
    '"reason":"no_work"}';

void main() {
  group('each call runs the command line the bash seat ran', () {
    for (final (name, call, stdout, arguments)
        in <(String, Future<Object?> Function(GcClient), String, List<String>)>[
          (
            'showBead',
            (gc) => gc.showBead('b-1'),
            '[{"id":"b-1"}]',
            ['bd', 'show', 'b-1', '--json'],
          ),
          (
            'updateMetadata',
            (gc) => gc.updateMetadata('b-1', {
              'k.one': 'v=1',
              'k.two': 'two words',
            }),
            '',
            [
              'bd',
              'update',
              'b-1',
              '--set-metadata',
              'k.one=v=1',
              '--set-metadata',
              'k.two=two words',
            ],
          ),
          (
            'patchBead',
            (gc) => gc.patchBead(
              'b-1',
              metadata: {
                'k.ledger': {
                  'findings': [1, 'two'],
                  'ok': true,
                },
                'k.text': 'true, as text',
              },
              addLabels: {'findings:open', 'findings:waiting'},
              removeLabels: {'stale'},
            ),
            '',
            [
              'bd',
              'update',
              'b-1',
              '--metadata',
              '{"k.ledger":{"findings":[1,"two"],"ok":true},'
                  '"k.text":"true, as text"}',
              '--add-label',
              'findings:open',
              '--add-label',
              'findings:waiting',
              '--remove-label',
              'stale',
            ],
          ),
          (
            'patchBead, with acceptance',
            (gc) => gc.patchBead(
              'b-1',
              metadata: {
                'k.spec': {'schema': 1},
              },
              acceptance: '- [ ] one\n- [ ] two',
              addLabels: {'l'},
            ),
            '',
            [
              'bd',
              'update',
              'b-1',
              '--metadata',
              '{"k.spec":{"schema":1}}',
              '--acceptance',
              '- [ ] one\n- [ ] two',
              '--add-label',
              'l',
            ],
          ),
          (
            'patchBead, acceptance only',
            (gc) => gc.patchBead('b-1', acceptance: '- [ ] it works'),
            '',
            ['bd', 'update', 'b-1', '--acceptance', '- [ ] it works'],
          ),
          (
            'createBead',
            (gc) => gc.createBead(
              title: 'A follow-up',
              type: 'bug',
              priority: 3,
              description: 'line one\nline two',
              acceptance: '- [ ] it works',
              metadata: {
                'validation_plan': 'bash tests/run.sh',
                'k.of': {'finding': 'F2'},
              },
              labels: {'findings:followup'},
              externalRef: 'gh-61',
              dependsOn: ['b-1', 'b-2'],
            ),
            '{"id":"b-9"}',
            [
              'bd',
              'create',
              '--title',
              'A follow-up',
              '--type',
              'bug',
              '--priority',
              '3',
              '--description',
              'line one\nline two',
              '--acceptance',
              '- [ ] it works',
              '--metadata',
              '{"validation_plan":"bash tests/run.sh","k.of":{"finding":"F2"}}',
              '--labels',
              'findings:followup',
              '--external-ref',
              'gh-61',
              '--deps',
              'blocked-by:b-1,blocked-by:b-2',
              '--json',
            ],
          ),
          (
            'createBead, title only',
            (gc) => gc.createBead(title: 'T'),
            '{"id":"b-9"}',
            [
              'bd',
              'create',
              '--title',
              'T',
              '--type',
              'task',
              '--priority',
              '2',
              '--json',
            ],
          ),
          (
            'patchBead, labels only',
            (gc) => gc.patchBead('b-1', removeLabels: {'findings:open'}),
            '',
            ['bd', 'update', 'b-1', '--remove-label', 'findings:open'],
          ),
          (
            'appendNotes',
            (gc) => gc.appendNotes('b-1', 'a\nnote'),
            '',
            ['bd', 'update', 'b-1', '--append-notes', 'a\nnote'],
          ),
          (
            'closeBead, passed',
            (gc) => gc.closeBead('b-1', const Passed()),
            '',
            [
              'bd',
              'update',
              'b-1',
              '--set-metadata',
              'gc.outcome=pass',
              '--status',
              'closed',
            ],
          ),
          (
            'closeBead, failed',
            (gc) => gc.closeBead(
              'b-1',
              const Failed(FailureClass.transient, 'line one\nline two'),
            ),
            '',
            [
              'bd',
              'update',
              'b-1',
              '--set-metadata',
              'gc.outcome=fail',
              '--set-metadata',
              'gc.failure_class=transient',
              '--set-metadata',
              'gc.failure_reason=line one line two',
              '--status',
              'closed',
            ],
          ),
          (
            'release',
            (gc) => gc.release('b-1', status: 'open'),
            '',
            [
              'bd',
              'update',
              'b-1',
              '--status',
              'open',
              '--assignee',
              '',
              '--force',
            ],
          ),
          (
            'convoyStatus',
            (gc) => gc.convoyStatus('c-1'),
            '{"children":[]}',
            ['convoy', 'status', 'c-1', '--json'],
          ),
          (
            'mail',
            (gc) => gc.mail('human', 'a subject', 'a\nbody'),
            '',
            ['mail', 'send', 'human', '-s', 'a subject', '-m', 'a\nbody'],
          ),
          (
            'claimHook',
            (gc) => gc.claimHook(),
            drained,
            ['hook', '--claim', '--json'],
          ),
          (
            'claimHook, acknowledging a drain',
            (gc) => gc.claimHook(drainAck: true),
            drained,
            ['hook', '--claim', '--drain-ack', '--json'],
          ),
          (
            'searchBeads',
            (gc) => gc.searchBeads('needle', limit: 5),
            '[]',
            ['bd', 'search', 'needle', '--json', '--limit', '5'],
          ),
        ]) {
      test(name, () async {
        final runner = Runner(stdout: stdout);
        await call(SubprocessGcClient(runner: runner.call));
        expect(runner.runs, hasLength(1));
        expect(runner.runs.single.executable, 'gc');
        expect(runner.runs.single.arguments, arguments);
      });
    }
  });

  test('runs its executable in its directory with its environment', () async {
    final runner = Runner(stdout: '[{"id":"b-1"}]');
    final gc = SubprocessGcClient(
      executable: '/opt/gc/bin/gc',
      workingDirectory: '/city',
      environment: {'GC_CITY': '/city'},
      runner: runner.call,
    );
    await gc.showBead('b-1');
    expect(runner.runs.single.executable, '/opt/gc/bin/gc');
    expect(runner.runs.single.workingDirectory, '/city');
    expect(runner.runs.single.environment, {'GC_CITY': '/city'});
  });

  test('sling starts gc itself, never through the runner, and a gc that '
      'cannot start is a transport failure', () async {
    final runner = Runner();
    await expectLater(
      SubprocessGcClient(
        executable: '/no/such/gc',
        runner: runner.call,
      ).sling(['b-1', '--on', 'code']),
      throwsA(
        isA<GcTransportException>().having(
          (e) => e.message,
          'message',
          startsWith('gc sling b-1 could not start: '),
        ),
      ),
    );
    expect(runner.runs, isEmpty);
  });

  group('the PATH of the given environment', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('gc-path.'));
    tearDown(() => tmp.deleteSync(recursive: true));

    /// Makes the directory [name], holding a script named `uname` that
    /// prints [word], and answers the directory's path. `uname` is a name
    /// the caller's PATH holds on macOS and Linux.
    String directoryOf(String name, String word, {bool executable = true}) {
      final directory = Directory('${tmp.path}/$name')..createSync();
      final script = File('${directory.path}/uname')
        ..writeAsStringSync('#!/bin/sh\necho $word\n');
      if (executable) {
        expect(Process.runSync('chmod', ['+x', script.path]).exitCode, 0);
      }
      return directory.path;
    }

    /// Runs `uname` on the caller's PATH, which must hold it, and answers
    /// what it prints.
    Future<String> callersUname() async {
      final result = await processRun('uname', []);
      expect(result.exitCode, 0, reason: 'the PATH of the caller holds uname');
      return result.stdout as String;
    }

    test('processRun runs the executable the given PATH holds, not the one '
        'of the same name on the PATH of the caller', () async {
      expect(await callersUname(), isNot('given\n'));
      final result = await processRun(
        'uname',
        [],
        environment: {'PATH': directoryOf('bin', 'given')},
      );
      expect(result.exitCode, 0);
      expect(result.stdout, 'given\n');
    });

    test('a name the given PATH does not hold is a transport failure, though '
        'the PATH of the caller holds it', () async {
      await callersUname();
      final empty = Directory('${tmp.path}/empty')..createSync();
      final gc = SubprocessGcClient(
        executable: 'uname',
        environment: {'PATH': empty.path},
      );
      await expectLater(
        gc.showBead('b-1'),
        throwsA(
          transport(
            'gc bd show b-1 could not start: No such file or directory',
          ),
        ),
      );
      await expectLater(
        gc.sling(['b-1']),
        throwsA(
          transport('gc sling b-1 could not start: No such file or directory'),
        ),
      );
    });

    test('the first executable file wins, and a relative or empty entry is '
        'read from the working directory', () async {
      Directory('${tmp.path}/nested/uname').createSync(recursive: true);
      final path = [
        '${tmp.path}/nested',
        directoryOf('plain', 'plain', executable: false),
        directoryOf('one', 'first'),
        directoryOf('two', 'second'),
      ].join(':');
      final first = await processRun('uname', [], environment: {'PATH': path});
      expect(first.stdout, 'first\n');

      final bin = directoryOf('bin', 'here');
      final relative = await processRun(
        'uname',
        [],
        workingDirectory: tmp.path,
        environment: {'PATH': 'bin'},
      );
      expect(relative.stdout, 'here\n');
      final empty = await processRun(
        'uname',
        [],
        workingDirectory: bin,
        environment: {'PATH': ''},
      );
      expect(empty.stdout, 'here\n');
    });

    test('a path, or a name with no PATH in the environment, is spawned '
        'unchanged', () async {
      final bin = directoryOf('bin', 'given');
      final empty = Directory('${tmp.path}/empty')..createSync();
      final path = await processRun(
        '$bin/uname',
        [],
        environment: {'PATH': empty.path},
      );
      expect(path.stdout, 'given\n');
      final name = await processRun(
        'uname',
        [],
        environment: {'GC_CITY': '/city'},
      );
      expect(name.stdout, await callersUname());
    });

    test('a runner receives the bare name unchanged, though the given PATH '
        'does not hold it', () async {
      final empty = Directory('${tmp.path}/empty')..createSync();
      final runner = Runner(stdout: '[{"id":"b-1"}]');
      final gc = SubprocessGcClient(
        executable: 'gc',
        environment: {'PATH': empty.path},
        runner: runner.call,
      );
      await gc.showBead('b-1');
      expect(runner.runs, hasLength(1));
      expect(runner.runs.single.executable, 'gc');
      expect(runner.runs.single.environment, {'PATH': empty.path});
    });
  });

  test('updateMetadata refuses an empty map or a bad key and runs nothing', () {
    final runner = Runner();
    final gc = SubprocessGcClient(runner: runner.call);
    for (final metadata in [
      <String, String>{},
      {'': 'v'},
      {'k=v': 'v'},
    ]) {
      expect(() => gc.updateMetadata('b-1', metadata), throwsArgumentError);
    }
    expect(runner.runs, isEmpty);
  });

  test('patchBead refuses a patch gc would misread and runs nothing', () {
    final runner = Runner();
    final gc = SubprocessGcClient(runner: runner.call);
    for (final (metadata, add, remove)
        in <(Map<String, Object?>, Set<String>, Set<String>)>[
          (const {}, const {}, const {}),
          ({'': 'v'}, const {}, const {}),
          ({'k': null}, const {}, const {}),
          ({'k': double.nan}, const {}, const {}),
          ({'k': DateTime(2026)}, const {}, const {}),
          (
            {
              'k': {1: 'v'},
            },
            const {},
            const {},
          ),
          ({'k': 'x' * (patchMetadataLimit)}, const {}, const {}),
          (const {}, {''}, const {}),
          (const {}, {'a,b'}, const {}),
          (const {}, const {}, {'a"b'}),
          (const {}, {'a\nb'}, const {}),
          (const {}, {'same'}, {'same'}),
        ]) {
      expect(
        () => gc.patchBead(
          'b-1',
          metadata: metadata,
          addLabels: add,
          removeLabels: remove,
        ),
        throwsArgumentError,
        reason: '$metadata +$add -$remove',
      );
    }
    expect(() => gc.patchBead('b-1', acceptance: ''), throwsArgumentError);
    expect(runner.runs, isEmpty);
  });

  test('createBead answers the id gc printed, and fails on an answer '
      'without one', () async {
    for (final stdout in ['{"id":"b-9","title":"T"}', '[{"id":"b-9"}]']) {
      final runner = Runner(stdout: stdout);
      expect(
        await SubprocessGcClient(runner: runner.call).createBead(title: 'T'),
        'b-9',
      );
    }
    for (final stdout in ['', '{}', '{"id":""}', 'b-9']) {
      await expectLater(
        SubprocessGcClient(
          runner: Runner(stdout: stdout).call,
        ).createBead(title: 'T'),
        throwsA(isA<GcTransportException>()),
      );
    }
  });

  test('createBead refuses a create gc would misread and runs nothing', () {
    final runner = Runner();
    final gc = SubprocessGcClient(runner: runner.call);
    for (final create in <Future<String> Function()>[
      () => gc.createBead(title: ''),
      () => gc.createBead(title: 'a\nb'),
      () => gc.createBead(title: 'T', type: ''),
      () => gc.createBead(title: 'T', priority: 5),
      () => gc.createBead(title: 'T', priority: -1),
      () => gc.createBead(title: 'T', description: ''),
      () => gc.createBead(title: 'T', acceptance: ''),
      () => gc.createBead(title: 'T', externalRef: ''),
      () => gc.createBead(title: 'T', metadata: {'k': null}),
      () => gc.createBead(title: 'T', labels: {'a,b'}),
      () => gc.createBead(title: 'T', dependsOn: ['']),
      () => gc.createBead(title: 'T', dependsOn: ['a,b']),
      () => gc.createBead(title: 'T', dependsOn: ['a b']),
    ]) {
      expect(create, throwsArgumentError);
    }
    expect(runner.runs, isEmpty);
  });

  test(
    'patchBead passes a nested null and a metadata text at its limit',
    () async {
      final runner = Runner();
      final gc = SubprocessGcClient(runner: runner.call);
      await gc.patchBead(
        'b-1',
        metadata: {
          'k': {'inner': null},
        },
      );
      // {"k":"<pad>"} is 8 bytes of JSON around the pad.
      await gc.patchBead(
        'b-1',
        metadata: {'k': 'x' * (patchMetadataLimit - 8)},
      );
      expect(runner.runs, hasLength(2));
      expect(runner.runs.first.arguments, [
        'bd',
        'update',
        'b-1',
        '--metadata',
        '{"k":{"inner":null}}',
      ]);
    },
  );

  test(
    'closeBead writes a failure reason on one line of 400 characters',
    () async {
      final runner = Runner();
      await SubprocessGcClient(
        runner: runner.call,
      ).closeBead('b-1', Failed(FailureClass.hard, 'a\n${'x' * 500}'));
      expect(
        runner.runs.single.arguments,
        contains('gc.failure_reason=a ${'x' * 398}'),
      );
    },
  );

  group('reads what gc prints', () {
    test('a bead, from the array gc bd show prints or a bare object', () async {
      for (final stdout in [
        '[{"id":"b-1","title":"T","status":"open","issue_type":"task",'
            '"metadata":{"k":"v","n":2,"t":true,"z":null,"l":["a"]}}]',
        '{"id":"b-1","title":"T","status":"open","issue_type":"task",'
            '"metadata":{"k":"v","n":2,"t":true,"z":null,"l":["a"]}}',
      ]) {
        final runner = Runner(stdout: stdout);
        final bead = await SubprocessGcClient(
          runner: runner.call,
        ).showBead('b-1');
        expect(bead.id, 'b-1');
        expect(bead.title, 'T');
        expect(bead.status, 'open');
        expect(bead.issueType, 'task');
        expect(bead.metadata, {'k': 'v', 'n': '2', 't': 'true', 'l': '["a"]'});
      }
    });

    test('a convoy, with its one child', () async {
      final runner = Runner(
        stdout:
            '{"children":[{"id":"w-1","title":"W","status":"open",'
            '"type":"task"}],"convoy":{"id":"c-1"},"ok":true}',
      );
      final convoy = await SubprocessGcClient(
        runner: runner.call,
      ).convoyStatus('c-1');
      expect(convoy.id, 'c-1');
      expect(convoy.children, ['w-1']);
      expect(convoy.soleChild, 'w-1');
    });

    test('a convoy with no children or with several has no sole child', () {
      for (final (stdout, children) in [
        ('{"children":null}', <String>[]),
        ('{}', <String>[]),
        ('{"children":[{"id":"w-1"},{"id":"w-2"}]}', ['w-1', 'w-2']),
      ]) {
        final convoy = Convoy.fromJson('c-1', jsonDecode(stdout))!;
        expect(convoy.children, children);
        expect(convoy.soleChild, isNull);
      }
    });

    test('the beads of a search', () async {
      final search = Runner(stdout: '[{"id":"h-1"},{"id":"h-2"}]');
      final hits = await SubprocessGcClient(
        runner: search.call,
      ).searchBeads('q', limit: 2);
      expect([for (final b in hits) b.id], ['h-1', 'h-2']);
    });
  });

  group('claimHook reads gc answer whatever its exit status', () {
    for (final (name, exitCode, stdout, claim) in [
      (
        'a claimed bead',
        0,
        '{"schema_version":"1","ok":true,"command":"hook","action":"work",'
            '"reason":"claimed","bead_id":"s-1","assignee":"seat-1",'
            '"route":"pool.seat","root_bead_id":"r-1"}',
        const HookWork(
          beadId: 's-1',
          assignee: 'seat-1',
          reason: 'claimed',
          route: 'pool.seat',
          rootBeadId: 'r-1',
        ),
      ),
      (
        'a drain, which gc exits 1 on',
        1,
        drained,
        const HookDrain(reason: 'no_work'),
      ),
      (
        'an acknowledged drain',
        0,
        '{"schema_version":"1","ok":true,"command":"hook","action":"drain",'
            '"reason":"no_work","drain_acknowledged":true}',
        const HookDrain(reason: 'no_work', drainAcknowledged: true),
      ),
    ]) {
      test(name, () async {
        final runner = Runner(exitCode: exitCode, stdout: stdout);
        expect(
          await SubprocessGcClient(runner: runner.call).claimHook(),
          claim,
        );
      });
    }
  });

  group('a failed call', () {
    for (final (name, runner, matcher) in [
      (
        'exit 1 is a refusal, without gc banners',
        Runner(
          exitCode: 1,
          stderr:
              'gc bd: answering from the city store\nIssue b-1 not found\n'
              'Hint: try bd history b-1\n',
        ),
        refusal(
          'gc bd show b-1 exited 1: Issue b-1 not found\n'
          'Hint: try bd history b-1',
          1,
        ),
      ),
      (
        'exit 13 is a refusal',
        Runner(exitCode: 13, stderr: 'guard no longer holds'),
        refusal('gc bd show b-1 exited 13: guard no longer holds', 13),
      ),
      (
        'exit 2 is a refusal',
        Runner(exitCode: 2),
        refusal('gc bd show b-1 exited 2', 2),
      ),
      (
        'exit 4, the unreachable Dolt server, is a transport failure',
        Runner(
          exitCode: 4,
          stderr: 'gc bd: managed Dolt unreachable; bd fell back\n',
        ),
        transport('gc bd show b-1 exited 4', 4),
      ),
      (
        'a stderr naming a transport failure is a transport failure',
        Runner(
          exitCode: 1,
          stderr: 'Error: dial tcp 127.0.0.1:3307: connect: refused',
        ),
        transport(
          'gc bd show b-1 exited 1: '
          'Error: dial tcp 127.0.0.1:3307: connect: refused',
          1,
        ),
      ),
      (
        'the transport markers match in any case',
        Runner(exitCode: 1, stderr: 'Connection Refused'),
        transport('gc bd show b-1 exited 1: Connection Refused', 1),
      ),
      (
        'a signal is a transport failure',
        Runner(exitCode: -15),
        transport('gc bd show b-1 exited -15', -15),
      ),
      (
        'only the last 400 characters of stderr are kept',
        Runner(exitCode: 1, stderr: 'gc bd: banner\nhead ${'x' * 400}'),
        refusal('gc bd show b-1 exited 1: ${'x' * 400}', 1),
      ),
      (
        'output that is not JSON is a transport failure',
        Runner(stdout: 'not json'),
        transport('gc bd show b-1 printed unexpected output: not json', 0),
      ),
      (
        'an empty array is a transport failure',
        Runner(stdout: '[]'),
        transport('gc bd show b-1 printed unexpected output: []', 0),
      ),
      (
        'a bead without an id is a transport failure',
        Runner(stdout: '[{"title":"no id"}]'),
        transport(
          'gc bd show b-1 printed unexpected output: [{"title":"no id"}]',
          0,
        ),
      ),
      (
        'gc that cannot start is a transport failure',
        Runner(
          error: const ProcessException(
            'gc',
            ['bd'],
            'No such file or directory',
            2,
          ),
        ),
        transport('gc bd show b-1 could not start: No such file or directory'),
      ),
    ]) {
      test(name, () {
        expect(
          SubprocessGcClient(runner: runner.call).showBead('b-1'),
          throwsA(matcher),
        );
      });
    }

    test('a gc line that is no banner stays in the message', () {
      final runner = Runner(
        exitCode: 1,
        stderr:
            'gc convoy status: bead not found\n'
            'hint: run "gc doctor" for diagnostics\n',
      );
      expect(
        SubprocessGcClient(runner: runner.call).convoyStatus('c-1'),
        throwsA(
          refusal(
            'gc convoy status c-1 exited 1: gc convoy status: bead not found\n'
            'hint: run "gc doctor" for diagnostics',
            1,
          ),
        ),
      );
    });

    test('a hook failure without an answer is read as any other', () {
      final failed = Runner(
        exitCode: 1,
        stdout:
            '{"schema_version":"1","ok":false,"error":{"code":"command_failed",'
            '"message":"command failed","exit_code":1}}',
        stderr: 'gc hook --claim: assignee not specified\n',
      );
      expect(
        SubprocessGcClient(runner: failed.call).claimHook(),
        throwsA(
          refusal(
            'gc hook exited 1: gc hook --claim: assignee not specified',
            1,
          ),
        ),
      );
      final silent = Runner();
      expect(
        SubprocessGcClient(runner: silent.call).claimHook(),
        throwsA(transport('gc hook printed unexpected output: (empty)', 0)),
      );
    });

    test('a write that fails throws as a read does', () {
      final runner = Runner(exitCode: 1, stderr: 'Error: issue b-1 not found');
      expect(
        SubprocessGcClient(
          runner: runner.call,
        ).updateMetadata('b-1', {'k': 'v'}),
        throwsA(
          refusal('gc bd update b-1 exited 1: Error: issue b-1 not found', 1),
        ),
      );
    });

    test('a failure keeps what gc printed on stderr, banners and all; a '
        'call that exited 0 keeps none', () {
      const said =
          'gc bd: answering from the city store\n'
          'store unreachable: dial tcp\n';
      expect(
        SubprocessGcClient(
          runner: Runner(exitCode: 1, stderr: said).call,
        ).searchBeads('q', limit: 14),
        throwsA(
          isA<GcTransportException>().having((e) => e.stderr, 'stderr', said),
        ),
      );
      expect(
        SubprocessGcClient(
          runner: Runner(stdout: 'not json', stderr: said).call,
        ).showBead('b-1'),
        throwsA(
          isA<GcTransportException>().having((e) => e.stderr, 'stderr', ''),
        ),
      );
    });
  });

  group('listByRoot', () {
    /// The five reads of run r-1, in the order listByRoot makes them.
    final reads = [
      ['bd', 'dep', 'list', 'r-1', '--direction=up', '--json'],
      for (final status in ['open', 'in_progress', 'blocked', 'closed'])
        [
          'ready',
          '--status',
          status,
          '--include-ephemeral',
          '--metadata-field',
          'gc.root_bead_id=r-1',
          '--json',
        ],
    ];

    /// How a message names read [index] of [reads].
    String words(int index) => index == 0 ? 'gc bd dep list r-1' : 'gc ready';

    test('runs one gc bd dep list, then gc ready for each status, and no '
        'gc bd show on an empty union', () async {
      final runner = Scripted();
      await SubprocessGcClient(runner: runner.call).listByRoot('r-1');
      expect([for (final run in runner.runs) run.arguments], reads);
      expect([
        for (final run in runner.runs) run.executable,
      ], everyElement('gc'));
    });

    test('lists every bead that tracks the root, then every bead gc ready '
        'reads, each once and without the root, each as one gc bd show over '
        'them all printed it', () async {
      final runner = Scripted({
        0: (
          0,
          '[{"id":"s-1","status":"closed","closed_at":"2026-12-07T23:52:12Z",'
              '"dependency_type":"tracks",'
              '"metadata":{"gc.root_bead_id":"r-1"}},'
              '{"id":"s-2","status":"deferred","dependency_type":"tracks",'
              '"metadata":{"gc.root_bead_id":"r-1"}},'
              '{"id":"w-1","status":"open","dependency_type":"blocks",'
              '"metadata":{"gc.root_bead_id":"r-1"}},'
              '{"id":"r-1","status":"open","dependency_type":"tracks",'
              '"metadata":{"gc.root_bead_id":"r-1"}}]',
          '',
        ),
        1: (
          0,
          '[{"id":"r-1","status":"open"},{"id":"s-3","status":"open"}]',
          '',
        ),
        // A late step only gc ready --status in_progress reads, and one only
        // gc ready --status blocked reads: neither is a dependents row.
        2: (0, '[{"id":"s-5","status":"in_progress"}]', ''),
        3: (0, '[{"id":"s-6","status":"blocked"}]', ''),
        4: (
          0,
          '[{"id":"s-1","status":"closed","dependencies":[{"issue_id":"s-1",'
              '"depends_on_id":"r-1","type":"tracks"}]},'
              '{"id":"s-4","status":"closed",'
              '"updated_at":"2026-12-07T17:55:27.426582-06:00"}]',
          '',
        ),
        // gc bd show prints the rows in an order of its own.
        5: (
          0,
          '[{"id":"s-4","status":"closed",'
              '"closed_at":"2026-12-07T17:55:27.426582-06:00"},'
              '{"id":"s-6","status":"blocked"},'
              '{"id":"s-5","status":"in_progress"},'
              '{"id":"s-3","status":"open"},'
              '{"id":"s-2","status":"deferred"},'
              '{"id":"s-1","status":"closed",'
              '"closed_at":"2026-12-07T23:52:12Z",'
              '"dependencies":[{"issue_id":"s-1","depends_on_id":"r-1",'
              '"type":"tracks"}]}]',
          '',
        ),
      });
      final beads = await SubprocessGcClient(
        runner: runner.call,
      ).listByRoot('r-1');
      expect(runner.runs, hasLength(6));
      expect(runner.runs[5].arguments, [
        'bd',
        'show',
        's-1',
        's-2',
        's-3',
        's-5',
        's-6',
        's-4',
        '--json',
      ]);
      expect(
        [for (final b in beads) b.id],
        ['s-1', 's-2', 's-3', 's-5', 's-6', 's-4'],
      );
      expect(beads[0].closedAt, '2026-12-07T23:52:12Z');
      expect(
        beads[0].dependencies,
        contains(const BeadDependency(id: 'r-1', type: 'tracks')),
      );
      expect(beads[5].closedAt, '2026-12-07T17:55:27.426582-06:00');
      expect(beads[1].status, 'deferred');
      expect(beads[3].status, 'in_progress');
      expect(beads[4].status, 'blocked');
    });

    test('a bead that tracks the root without naming it in gc.root_bead_id, '
        'such as a convoy, is no step of the run', () async {
      final runner = Scripted({
        0: (
          0,
          '[{"id":"c-1","status":"open","issue_type":"convoy",'
              '"dependency_type":"tracks"},'
              '{"id":"c-2","status":"open","issue_type":"convoy",'
              '"dependency_type":"tracks",'
              '"metadata":{"gc.root_bead_id":"r-2"}},'
              '{"id":"s-1","status":"open","dependency_type":"tracks",'
              '"metadata":{"gc.root_bead_id":"r-1"}}]',
          '',
        ),
        5: (0, '[{"id":"s-1","status":"open"}]', ''),
      });
      final beads = await SubprocessGcClient(
        runner: runner.call,
      ).listByRoot('r-1');
      expect([for (final b in beads) b.id], ['s-1']);
      expect(runner.runs[5].arguments, ['bd', 'show', 's-1', '--json']);
    });

    test('a run whose five answers are all empty arrays or null, or hold '
        'only the root, lists as empty and runs no gc bd show', () async {
      for (final answers in [
        <int, (int, String, String)>{},
        {for (var i = 0; i < 5; i++) i: (0, 'null', '')},
        {0: (0, 'null\n', ''), 2: (0, '{"issues":[]}', ''), 4: (0, '[]', '')},
        {1: (0, '[{"id":"r-1","status":"open"}]', '')},
      ]) {
        final runner = Scripted(answers);
        expect(
          await SubprocessGcClient(runner: runner.call).listByRoot('r-1'),
          isEmpty,
        );
        expect(runner.runs, hasLength(5));
      }
    });

    const envelope =
        '{"schema_version":"1","ok":false,"error":{"code":"command_failed",'
        '"message":"command failed; see stderr for diagnostics",'
        '"exit_code":1}}';
    // What gc 1.5.1 printed on stderr when it refused a gc bd dep list and a
    // gc ready (captured on a split city, 2026-12-07).
    const refusals = [
      'gc bd: gcg-1028 is owned by the infra class binding, and `gc bd dep '
          'list` with more than one id is not served in process; refusing '
          'rather than running it against the work store, which does not hold '
          'the authoritative copy — read each id on its own: '
          '`gc bd dep list <id>`\n',
      'gc ready: unknown --status "deferred" (want one of open, in_progress, '
          'blocked, closed)\n',
    ];
    for (final (failure, answer, matcher)
        in <
          (String, (int, String, String) Function(int), Matcher Function(int))
        >[
          (
            'a non-zero exit',
            (_) => (4, '', 'gc bd: managed Dolt unreachable; bd fell back\n'),
            (i) => transport('${words(i)} exited 4', 4),
          ),
          (
            'a refusal',
            (i) => (1, envelope, refusals[i == 0 ? 0 : 1]),
            (i) => isA<GcRefusal>()
                .having((e) => e.message, 'message', '${words(i)} exited 1')
                .having((e) => e.stderr, 'stderr', refusals[i == 0 ? 0 : 1]),
          ),
          (
            'refusal text on stdout, exiting 0',
            (_) => (0, envelope, ''),
            (i) => transport(
              '${words(i)} printed unexpected output: $envelope',
              0,
            ),
          ),
          (
            'empty stdout',
            (_) => (0, '', ''),
            (i) =>
                transport('${words(i)} printed unexpected output: (empty)', 0),
          ),
          (
            'text that is not JSON',
            (_) => (0, 'no issues found\n', ''),
            (i) => transport(
              '${words(i)} printed unexpected output: no issues found',
              0,
            ),
          ),
          (
            '{}',
            (_) => (0, '{}', ''),
            (i) => transport('${words(i)} printed unexpected output: {}', 0),
          ),
          (
            '{"issues":null}',
            (_) => (0, '{"issues":null}', ''),
            (i) => transport(
              '${words(i)} printed unexpected output: {"issues":null}',
              0,
            ),
          ),
          (
            'a row that is no bead',
            (_) => (0, '[{"title":"no id"}]', ''),
            (i) => transport(
              '${words(i)} printed unexpected output: [{"title":"no id"}]',
              0,
            ),
          ),
        ]) {
      for (var i = 0; i < 5; i++) {
        test('$failure from read ${i + 1} of the five membership reads fails '
            'the list, and no read after it runs', () async {
          final runner = Scripted({i: answer(i)});
          await expectLater(
            SubprocessGcClient(runner: runner.call).listByRoot('r-1'),
            throwsA(matcher(i)),
          );
          expect(runner.runs, hasLength(i + 1));
        });
      }
    }
  });

  group('the sixth read', () {
    const s1Open = '{"id":"s-1","status":"open"}';
    const s1Closed = '{"id":"s-1","status":"closed"}';
    const s2Closed = '{"id":"s-2","status":"closed"}';
    const s2Dated =
        '{"id":"s-2","status":"closed","closed_at":"2026-12-07T23:52:12Z"}';
    const unreachable = 'gc bd: managed Dolt unreachable; bd fell back\n';
    const noIssue = 'Error: no issue found matching s-2\n';

    /// The six runs of run r-1 whose union is s-1 (open, unless
    /// [bothClosed]) and s-2 (closed), the sixth answered with [show].
    Scripted scripted((int, String, String) show, {bool bothClosed = false}) =>
        Scripted({
          1: (0, '[${bothClosed ? s1Closed : s1Open}]', ''),
          4: (0, '[$s2Closed]', ''),
          5: show,
        });

    for (final (name, show, matcher, bothClosed)
        in <(String, (int, String, String), Matcher, bool)>[
          (
            'exiting 4',
            (4, '', unreachable),
            transport('gc bd show s-1 s-2 exited 4', 4),
            false,
          ),
          (
            'exiting 1',
            (1, '', noIssue),
            refusal(
              'gc bd show s-1 s-2 exited 1: Error: no issue found matching s-2',
              1,
            ),
            false,
          ),
          (
            'printing text that is not JSON',
            (0, 'not json', ''),
            transport(
              'gc bd show s-1 s-2 printed unexpected output: not json',
              0,
            ),
            false,
          ),
          (
            'printing nothing',
            (0, '', ''),
            transport(
              'gc bd show s-1 s-2 printed unexpected output: (empty)',
              0,
            ),
            false,
          ),
          (
            'printing null',
            (0, 'null', ''),
            transport('gc bd show s-1 s-2 printed unexpected output: null', 0),
            false,
          ),
          (
            'printing {}',
            (0, '{}', ''),
            transport('gc bd show s-1 s-2 printed unexpected output: {}', 0),
            false,
          ),
          (
            'printing a bare bead object',
            (0, s1Open, ''),
            transport(
              'gc bd show s-1 s-2 printed unexpected output: $s1Open',
              0,
            ),
            false,
          ),
          (
            'printing a row with no id',
            (0, '[$s1Open,{"status":"closed"}]', ''),
            transport(
              'gc bd show s-1 s-2 printed unexpected output: '
              '[$s1Open,{"status":"closed"}]',
              0,
            ),
            false,
          ),
          (
            'printing []',
            (0, '[]', ''),
            transport('gc bd show printed no row for s-1, s-2', 0),
            false,
          ),
          (
            'printing no row for s-1',
            (0, '[$s2Dated]', ''),
            transport('gc bd show printed no row for s-1', 0),
            false,
          ),
          (
            'printing closed s-2 with no closed_at',
            (0, '[$s1Open,$s2Closed]', ''),
            transport('gc bd show printed no closed_at for closed s-2', 0),
            false,
          ),
          (
            'printing closed s-2 with a null closed_at',
            (
              0,
              '[$s1Open,{"id":"s-2","status":"closed","closed_at":null}]',
              '',
            ),
            transport('gc bd show printed no closed_at for closed s-2', 0),
            false,
          ),
          (
            'printing closed s-2 with an empty closed_at',
            (0, '[$s1Open,{"id":"s-2","status":"closed","closed_at":""}]', ''),
            transport('gc bd show printed no closed_at for closed s-2', 0),
            false,
          ),
          (
            'printing closed s-1 and s-2, both undated',
            (0, '[$s2Closed,$s1Closed]', ''),
            transport('gc bd show printed no closed_at for closed s-1, s-2', 0),
            true,
          ),
        ]) {
      test('$name fails the list, naming the beads at fault', () async {
        final runner = scripted(show, bothClosed: bothClosed);
        await expectLater(
          SubprocessGcClient(runner: runner.call).listByRoot('r-1'),
          throwsA(matcher),
        );
        expect(runner.runs, hasLength(6));
        expect(runner.runs[5].arguments, [
          'bd',
          'show',
          's-1',
          's-2',
          '--json',
        ]);
      });
    }

    test('a row for a bead the run does not hold is left out', () async {
      final runner = scripted((
        0,
        '[{"id":"s-9","status":"open"},$s2Dated,$s1Open]',
        '',
      ));
      final beads = await SubprocessGcClient(
        runner: runner.call,
      ).listByRoot('r-1');
      expect([for (final b in beads) b.id], ['s-1', 's-2']);
      expect(beads[1].closedAt, '2026-12-07T23:52:12Z');
    });
  });
}

/// A [GcRefusal] with [message] and [exitCode].
Matcher refusal(String message, int exitCode) => isA<GcRefusal>()
    .having((e) => e.message, 'message', message)
    .having((e) => e.exitCode, 'exitCode', exitCode);

/// A [GcTransportException] with [message] and [exitCode].
Matcher transport(String message, [int? exitCode]) =>
    isA<GcTransportException>()
        .having((e) => e.message, 'message', message)
        .having((e) => e.exitCode, 'exitCode', exitCode);
