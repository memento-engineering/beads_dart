// BdProcessCli's bound: a bd that answered while the caller's event loop was
// held past it wins, and one that never answers is killed. Its calls may
// overlap, and a child holding bd's output does not hold the call.
@TestOn('posix')
library;

import 'dart:io';

import 'package:bdp/bd.dart';
import 'package:test/test.dart';

import '../support/scope.dart';

/// A bd that runs [body] under sh, in a fresh directory.
Future<
  ({BdProcessCli Function(Duration bound, Duration drain) cli, Directory dir})
>
_fake(String body) async {
  final dir = await Directory.systemTemp.createTemp('bd_cli_test');
  addTearDown(() => dir.delete(recursive: true));
  final script = File('${dir.path}/bd');
  await script.writeAsString('#!/bin/sh\n$body\n');
  await Process.run('chmod', ['+x', script.path]);
  return (
    cli: (Duration bound, Duration drain) => BdProcessCli(
      executable: script.path,
      workspace: dir.path,
      actor: 'test',
      bound: bound,
      drainBound: drain,
    ),
    dir: dir,
  );
}

/// Holds the isolate's event loop, as a long synchronous pass would.
void _hold(Duration span) {
  final watch = Stopwatch()..start();
  while (watch.elapsed < span) {}
}

/// Leaves a child behind that holds the outputs [redirect] does not send
/// away, and notes its pid for [_killChildren].
String _child([String redirect = '']) =>
    'sleep 60 $redirect &\necho \$! >> "\$PWD/children"\n';

/// Kills the children of the fake bd in [dir]. Registered after [_fake]'s
/// teardown, so it runs before the directory is deleted.
void _killChildren(Directory dir) => addTearDown(() async {
  final children = File('${dir.path}/children');
  if (!children.existsSync()) return;
  for (final pid in await children.readAsLines()) {
    Process.killPid(int.parse(pid), ProcessSignal.sigkill);
  }
});

/// How long a call is waited for, so that one a child holds fails and does
/// not hang.
const _limit = Duration(seconds: 10);

void main() {
  test('the CLI answers the actor it passes to bd', () {
    final process = BdProcessCli(
      executable: 'bd',
      workspace: '/store',
      actor: 'someone',
    );
    final BdCli cli = process;
    expect(cli.actor, 'someone');
    expect(process.environment['BEADS_ACTOR'], cli.actor);
  });

  test('a bd that answered while the loop was held past the bound and the '
      'drain is read whole', () async {
    // 200 KB: more than the stdout pipe holds, so bd waits on it until the
    // loop reads.
    final fake = await _fake(
      'sleep 0.3\nhead -c 204800 /dev/zero | tr "\\000" a\nexit 0',
    );
    final cli = fake.cli(
      const Duration(seconds: 1),
      const Duration(seconds: 1),
    );
    final call = cli.run(['list']);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    // Longer than the bound and the drain together: the drain is counted
    // from when the loop hears the bound passed, not from the bound.
    _hold(const Duration(seconds: 3));
    final output = await call;
    expect(output.exitCode, 0);
    expect(output.stdout.length, 204800);
  });

  test('a bd that never answers is killed within the bound and the drain, '
      'and fails ran past', () async {
    final fake = await _fake(
      r'echo $$ > "$PWD/pid"'
      '\nexec sleep 30',
    );
    final cli = fake.cli(
      const Duration(milliseconds: 300),
      const Duration(milliseconds: 300),
    );
    final watch = Stopwatch()..start();
    await expectLater(
      cli.run(['list']),
      throwsA(
        isA<BdFailure>().having(
          (failure) => failure.toString(),
          'message',
          contains('ran past'),
        ),
      ),
    );
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    final pid = (await File('${fake.dir.path}/pid').readAsString()).trim();
    final alive = await Process.run('kill', ['-0', pid]);
    expect(alive.exitCode, isNot(0), reason: 'bd $pid outlived its call');
  });

  test('two calls run at the same time', () async {
    // The list ends only once the heartbeat has run, so a runner that queued
    // them would kill the list at its bound.
    final fake = await _fake(
      r'case "$1" in'
      '\n'
      r'heartbeat) : > "$PWD/beat"; printf renewed ;;'
      '\n'
      r'list) while [ ! -e "$PWD/beat" ]; do sleep 0.05; done; printf listed ;;'
      '\n'
      'esac',
    );
    final cli = fake.cli(
      const Duration(seconds: 10),
      const Duration(seconds: 1),
    );
    final list = cli.run(['list']);
    final heartbeat = cli.run(['heartbeat']);
    expect((await list).stdout, 'listed');
    expect((await heartbeat).stdout, 'renewed');
  });

  test('a call that finishes inside its bound is returned as it is', () async {
    final fake = await _fake('printf ok\nprintf err >&2\nexit 3');
    final cli = fake.cli(
      const Duration(seconds: 10),
      const Duration(seconds: 5),
    );
    final watch = Stopwatch()..start();
    final output = await cli.run(['list']);
    expect(output.exitCode, 3);
    expect(output.stdout, 'ok');
    expect(output.stderr, 'err');
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  for (final (name, redirect) in [
    ('stdout', '2>/dev/null'),
    ('stderr', '>/dev/null'),
  ]) {
    test('a bd that exited while a child holds its $name answers within the '
        'drain', () async {
      final fake = await _fake(
        '${_child(redirect)}printf ok\nprintf err >&2\nexit 3',
      );
      _killChildren(fake.dir);
      final cli = fake.cli(
        const Duration(seconds: 20),
        const Duration(milliseconds: 500),
      );
      final watch = Stopwatch()..start();
      final output = await cli.run(['list']).timeout(_limit);
      expect(output.exitCode, 3);
      expect(output.stdout, 'ok');
      expect(output.stderr, 'err');
      // Under the default drain, so the one given ended the wait.
      expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
    });
  }

  test('a bd that exited while a child holds both outputs waits one drain '
      'for the two', () async {
    final fake = await _fake('${_child()}printf ok');
    _killChildren(fake.dir);
    final cli = fake.cli(
      const Duration(seconds: 20),
      const Duration(seconds: 3),
    );
    final watch = Stopwatch()..start();
    final output = await cli.run(['list']).timeout(_limit);
    expect(output.stdout, 'ok');
    // Under twice the drain, which one wait after the other would take.
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('an output cut inside a character at the drain ends before it, and '
      'one that is otherwise not UTF-8 fails', () async {
    Future<BdOutput> printing(
      String bytes, {
      bool held = true,
      Duration drain = const Duration(milliseconds: 500),
    }) async {
      final fake = await _fake("${held ? _child() : ''}printf '$bytes'");
      _killChildren(fake.dir);
      final cli = fake.cli(const Duration(seconds: 20), drain);
      return cli.run(['list']).timeout(_limit);
    }

    final notUtf8 = throwsA(
      isA<BdFailure>().having(
        (failure) => failure.message,
        'message',
        contains('not UTF-8'),
      ),
    );
    expect((await printing(r'ok\342\202')).stdout, 'ok');
    expect((await printing(r'ok\342\202\254')).stdout, 'ok€');
    await expectLater(printing(r'ok\377ok'), notUtf8);
    await expectLater(
      printing(r'ok\342\202', held: false, drain: const Duration(seconds: 5)),
      notUtf8,
    );
  });

  test('a BdFailure says whether bd may have run', () async {
    Future<BdFailure> failure(Future<Object?> call) async {
      try {
        await call.timeout(_limit);
      } on BdFailure catch (failure) {
        return failure;
      }
      return fail('the call did not fail');
    }

    Future<BdProcessCli> printing(String body) async => (await _fake(
      body,
    )).cli(const Duration(seconds: 10), const Duration(seconds: 1));

    final missing = BdProcessCli(
      executable: '/nowhere/bd',
      workspace: Directory.systemTemp.path,
      actor: 'test',
    );
    expect((await failure(missing.run(['list']))).mayHaveRun, isFalse);
    final slow = (await _fake('exec sleep 30')).cli(
      const Duration(milliseconds: 100),
      const Duration(milliseconds: 100),
    );
    final killed = await failure(slow.run(['list']));
    expect(killed.message, contains('was killed'));
    expect(killed.mayHaveRun, isTrue);
    final garbled = await failure(
      (await printing(r"printf 'ok\377ok'")).run(['list']),
    );
    expect(garbled.message, contains('not UTF-8'));
    expect(garbled.mayHaveRun, isTrue);
    final refused = await failure((await printing('exit 1')).json(['list']));
    expect(refused.mayHaveRun, isTrue);
    final unread = await failure((await printing('printf no')).json(['list']));
    expect(unread.message, contains('printed no JSON'));
    expect(unread.mayHaveRun, isTrue);
  });

  test('an authority whose bd left a child holding its output runs its next '
      'call, and closes', () async {
    const bead =
        '[{"id":"t-1","title":"A bead","status":"open","priority":2,'
        '"issue_type":"task","updated_at":"2026-10-26T12:00:00Z",'
        '"dependency_count":0}]';
    final fake = await _fake(
      'case "\$1" in\n'
      'config) printf false ;;\n'
      'list)\n'
      '${_child()}'
      'echo list >> "\$PWD/lists"\n'
      "printf '%s' '$bead' ;;\n"
      'esac',
    );
    _killChildren(fake.dir);
    final authority = await BdScopeAuthority.open(
      bd: fake.cli(
        const Duration(seconds: 20),
        const Duration(milliseconds: 500),
      ),
      scope: scope,
      interval: const Duration(hours: 1),
    ).timeout(_limit);
    expect(authority.resource('${scope}beads/t-1').body, isNotEmpty);
    await authority.refresh().timeout(_limit);
    final lists = await File('${fake.dir.path}/lists').readAsLines();
    expect(lists, hasLength(2));
    await authority.close().timeout(_limit);
  });
}
