import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:genesis_foundation/genesis_foundation.dart' show effect;
import 'package:meta/meta.dart';

/// The bd CLI as the bd authority runs it: one call, its argv, what it
/// printed.
abstract interface class BdCli {
  /// Who bd records its writes as: the only actor the bd authority claims a
  /// bead for, whose claim its `renewClaim` renews and whose claim its
  /// release patch gives back. The claims its `reclaimLapsed` takes back are
  /// those of the holders its caller names.
  String get actor;

  /// Runs `bd` with [arguments] and answers what it printed, whatever it
  /// exited with. The bd authority may call it while an earlier call still
  /// runs.
  @effect
  Future<BdOutput> run(List<String> arguments);
}

/// What a bd call printed: its [exitCode], [stdout] and [stderr].
@immutable
final class BdOutput {
  /// Output of a call that exited [exitCode].
  const BdOutput({required this.exitCode, this.stdout = '', this.stderr = ''});

  /// The exit code.
  final int exitCode;

  /// Everything printed on stdout.
  final String stdout;

  /// Everything printed on stderr.
  final String stderr;
}

/// A bd call that failed: bd's own [message], as [bdExplain] reads it.
final class BdFailure implements Exception {
  /// `bd [verb]` failed with [message]; [mayHaveRun] says whether the call
  /// may have written.
  const BdFailure(this.verb, this.message, {required this.mayHaveRun});

  /// The bd command that failed: its arguments before the first flag.
  final String verb;

  /// What bd said.
  final String message;

  /// False only when bd could not be started, so the call wrote nothing. True
  /// for every other failure, a killed call and an answer that could not be
  /// read among them: bd may have committed.
  final bool mayHaveRun;

  @override
  String toString() => 'bd $verb failed: $message';
}

/// Why the bd call that printed [output] failed: the JSON error envelope on
/// stdout first, then one on stderr, then stderr's text, then stdout's,
/// so a failure is never unexplained because one stream was empty.
///
/// An envelope is the whole text, or the first line of it, that is a JSON
/// object with a non-empty `error`; each `failed[].error` it lists is
/// joined after it.
String bdExplain(BdOutput output) =>
    _envelope(output.stdout) ??
    _envelope(output.stderr) ??
    _text(output.stderr) ??
    _text(output.stdout) ??
    'bd exited ${output.exitCode} and printed nothing';

String? _text(String text) => text.trim().isEmpty ? null : text.trim();

String? _envelope(String text) {
  for (final candidate in [text, ...const LineSplitter().convert(text)]) {
    final trimmed = candidate.trim();
    if (!trimmed.startsWith('{')) continue;
    final Object? json;
    try {
      json = jsonDecode(trimmed);
    } on FormatException {
      continue;
    }
    if (json case {'error': final String error} when error.isNotEmpty) {
      final failed = switch (json['failed']) {
        final List<Object?> failed => [
          for (final entry in failed)
            if (entry case {'error': final String detail}) detail,
        ],
        _ => const <String>[],
      };
      return [error, ...failed].join(': ');
    }
  }
  return null;
}

/// The bd command of [arguments]: its words before the first flag.
String bdVerbOf(List<String> arguments) =>
    arguments.takeWhile((argument) => !argument.startsWith('-')).join(' ');

/// Decoding what bd printed, over any [BdCli].
extension BdCalls on BdCli {
  /// Runs `bd` with [arguments] and decodes the JSON it printed on stdout.
  ///
  /// Throws a [BdFailure] when bd exits non-zero, explained by [bdExplain],
  /// or prints no JSON.
  @effect
  Future<Object?> json(List<String> arguments) async {
    final output = await run(arguments);
    final verb = bdVerbOf(arguments);
    if (output.exitCode != 0) {
      throw BdFailure(verb, bdExplain(output), mayHaveRun: true);
    }
    try {
      return jsonDecode(output.stdout);
    } on FormatException catch (error) {
      throw BdFailure(
        verb,
        'printed no JSON: ${error.message}',
        mayHaveRun: true,
      );
    }
  }

  /// The version bd reports: its `bd version` line, trimmed.
  @effect
  Future<String> version() async {
    final output = await run(const ['version']);
    if (output.exitCode != 0) {
      throw BdFailure('version', bdExplain(output), mayHaveRun: true);
    }
    final line = output.stdout.trim();
    if (line.isEmpty) {
      throw const BdFailure('version', 'printed nothing', mayHaveRun: true);
    }
    return line;
  }
}

/// The bd CLI over one store: [executable] run in [workspace], whose store
/// is `.beads` beneath it, writing as [actor].
///
/// Every call passes its arguments as argv, never through a shell, refuses
/// one holding NUL before anything runs, runs with only [environmentAllowlist]
/// of the parent's environment plus the store, the actor and bd's
/// non-interactive mode, and is killed when it runs past [bound] and then
/// [drainBound]. A call starts at once and may overlap others, so a caller that
/// needs an order awaits each call before it makes the next.
final class BdProcessCli implements BdCli {
  /// The CLI at [executable] over the store in [workspace].
  BdProcessCli({
    required this.executable,
    required this.workspace,
    required this.actor,
    this.bound = const Duration(seconds: 60),
    this.drainBound = const Duration(seconds: 5),
  });

  /// The parent's environment variables a call keeps; every other one is
  /// dropped, every `BEADS_*` one among them.
  static const environmentAllowlist = [
    'PATH',
    'HOME',
    'USER',
    'LOGNAME',
    'LANG',
    'LC_ALL',
    'TMPDIR',
  ];

  /// The bd executable: a path, or a name the parent's `PATH` resolves.
  final String executable;

  /// The directory whose `.beads` is the store.
  final String workspace;

  /// Who bd records the writes as.
  @override
  final String actor;

  /// How long one call may run before it is drained.
  ///
  /// It bounds bd's own run. The wait for bd's output
  /// once bd has exited is bounded by [drainBound].
  final Duration bound;

  /// How long a call that ran past [bound] is still read for before it is
  /// killed.
  ///
  /// The bound can pass while the caller's event loop was held: bd had
  /// answered by then, and waits on the full stdout pipe or has exited,
  /// but the loop has heard neither. So at the bound bd's output is still
  /// read, and bd exiting within [drainBound] wins: its answer is returned
  /// whole. A bd still running after it is killed, so bd's exit is waited
  /// for at most [bound] and [drainBound] together.
  ///
  /// It also bounds the wait for bd's output
  /// once bd has exited: a child bd left behind may hold stdout or stderr
  /// open. After [drainBound] the call stops reading and answers with what it
  /// has read and bd's own exit code, a character cut at that point left out.
  /// The child is not signalled, and finds the output closed if it writes to
  /// it later.
  ///
  /// That wait is by the clock alone, which cannot tell a child holding an
  /// output from a held event loop. A loop held past [drainBound] after it
  /// heard the exit, with bytes still unread, can have an answer cut though no
  /// child holds it.
  final Duration drainBound;

  /// The environment every call runs with.
  Map<String, String> get environment {
    final parent = Platform.environment;
    return {
      for (final key in environmentAllowlist) key: ?parent[key],
      'BEADS_DIR': '$workspace${Platform.pathSeparator}.beads',
      'BEADS_ACTOR': actor,
      'BD_NON_INTERACTIVE': '1',
      'NO_COLOR': '1',
    };
  }

  /// Runs `bd` with [arguments] at once, whatever other calls are running: it
  /// may overlap them, and a caller that needs an order awaits each call.
  ///
  /// A bd that has exited is answered, whatever a child of it still holds:
  /// the wait for its output
  /// once bd has exited is bounded by [drainBound].
  ///
  /// Throws an [ArgumentError] when an argument holds NUL, before anything
  /// runs, and a [BdFailure] when bd cannot be started or is still running
  /// once [bound] and then [drainBound] have passed.
  @override
  @effect
  Future<BdOutput> run(List<String> arguments) {
    for (final argument in arguments) {
      if (argument.contains('\u0000')) {
        throw ArgumentError.value(
          bdVerbOf(arguments),
          'arguments',
          'an argument of bd ${bdVerbOf(arguments)} holds NUL',
        );
      }
    }
    return _call(arguments);
  }

  @effect
  Future<BdOutput> _call(List<String> arguments) async {
    final verb = bdVerbOf(arguments);
    final Process process;
    try {
      process = await Process.start(
        executable,
        arguments,
        workingDirectory: workspace,
        environment: environment,
        includeParentEnvironment: false,
      );
    } on Object catch (error) {
      throw BdFailure(verb, 'could not start: $error', mayHaveRun: false);
    }
    unawaited(process.stdin.close());
    final stdout = _Output(process.stdout);
    final stderr = _Output(process.stderr);
    final int exitCode;
    try {
      exitCode = await process.exitCode.timeout(
        bound,
        // stdout and stderr are still read meanwhile, so a bd that waits on
        // a full pipe finishes writing and exits.
        onTimeout: () => process.exitCode.timeout(drainBound),
      );
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      await process.exitCode;
      throw BdFailure(
        verb,
        'ran past $bound and a drain of $drainBound, and was killed',
        mayHaveRun: true,
      );
    }
    // A child bd left behind may hold either output open for as long as it
    // lives, so their ends are waited for no longer than the drain.
    await Future.wait([
      stdout.ended,
      stderr.ended,
    ]).timeout(drainBound, onTimeout: () => const []);
    stdout.stop();
    stderr.stop();
    try {
      return BdOutput(
        exitCode: exitCode,
        stdout: stdout.text,
        stderr: stderr.text,
      );
    } on FormatException catch (error) {
      throw BdFailure(
        verb,
        'printed text that is not UTF-8: ${error.message}',
        mayHaveRun: true,
      );
    }
  }
}

/// One output of a bd call, read from the moment it is made.
final class _Output {
  _Output(Stream<List<int>> stream) {
    _listening = stream.listen(
      _bytes.addAll,
      // What was read before a failure is kept: the exit code and the other
      // output then explain it.
      onError: (Object _) => _end(),
      onDone: _end,
      cancelOnError: true,
    );
  }

  final _bytes = <int>[];
  final _ended = Completer<void>();
  late final StreamSubscription<List<int>> _listening;
  var _cut = false;

  /// Completes, never with an error, once the output has ended or failed.
  Future<void> get ended => _ended.future;

  void _end() {
    if (!_ended.isCompleted) _ended.complete();
  }

  /// Stops reading an output that has not ended, which cuts it here.
  void stop() {
    if (_ended.isCompleted) return;
    _cut = true;
    unawaited(_listening.cancel());
  }

  /// What was read, decoded; a character [stop] cut through is left out.
  ///
  /// Throws a [FormatException] when it is not UTF-8 otherwise.
  String get text {
    if (!_cut) return utf8.decode(_bytes);
    final text = StringBuffer();
    // Never closed: closing is what refuses an unfinished last character.
    utf8.decoder
        .startChunkedConversion(StringConversionSink.fromStringSink(text))
        .add(_bytes);
    return text.toString();
  }
}
