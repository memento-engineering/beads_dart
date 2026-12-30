// BdProcessCli's bound: a bd that answered while the caller's event loop was
// held past it wins, and one that never answers is killed. Its calls may
// overlap.
@TestOn('posix')
library;

import 'dart:io';

import 'package:bdp/bd.dart';
import 'package:test/test.dart';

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
}
