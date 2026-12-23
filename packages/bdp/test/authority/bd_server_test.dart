// The server program's work, run in process over a real bd store: it binds
// the port it is given, serves the Scope root and its discovery, and says
// what it runs over. Skipped, naming why, where no bd runs or the store's
// version stamp does not name it.
@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:bdp/bd.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import '../support/real_bd.dart';

void main() {
  late StampedStore? store;
  late String? absence;
  late StampedStore? journaled;

  setUpAll(() async {
    (store, absence) = await StampedStore.create();
    (journaled, _) = await StampedStore.create();
    if (journaled case final on?) {
      await human(on, ['config', 'set', 'events-journal', 'true']);
    }
  });

  tearDownAll(() async {
    await store?.delete();
    await journaled?.delete();
  });

  test('the program builds with dart build cli, prints its usage for '
      '--help, and exits 64 with it on an unknown flag', () async {
    final out = await Directory.systemTemp.createTemp('serve-bd-');
    addTearDown(() => out.delete(recursive: true));
    final package = File.fromUri(
      Isolate.resolvePackageUriSync(Uri.parse('package:bdp/bd.dart'))!,
    ).parent.parent;
    // Built from the package, as the README's command runs: Dart 3.14 refuses
    // the older compile command for a package whose dependencies carry build
    // hooks, as sqlite3 does.
    final built = await Process.run(Platform.resolvedExecutable, [
      'build',
      'cli',
      '--target=bin/serve_bd.dart',
      '--output=${out.path}',
    ], workingDirectory: package.path);
    expect(built.exitCode, 0, reason: '${built.stdout}${built.stderr}');
    // Run in place, so that it finds bundle/lib beside it.
    final binary = '${out.path}/bundle/bin/serve_bd';
    final help = await Process.run(binary, ['--help']);
    expect(help.exitCode, 0);
    expect(
      (help.stdout as String).split('\n').first,
      startsWith('Usage: serve_bd --store=<directory>'),
    );
    final wrong = await Process.run(binary, ['--nope']);
    expect(wrong.exitCode, 64);
    expect(wrong.stderr as String, contains('Usage: serve_bd'));
  });

  test('serves the store at the port it binds, and says the bd version, the '
      'polling interval and the service description, in order', () async {
    if (await stampedCli(store, absence) == null) return;
    final said = <String>[];
    final server = await serveBdStore(
      store: store!.directory.path,
      interval: const Duration(milliseconds: 250),
      actor: 'bdp-test',
      say: said.add,
    );
    addTearDown(server.close);
    final root = Uri.parse(server.url);
    expect(root.host, '127.0.0.1');
    expect(root.port, isNot(0));
    expect(said, [
      'bd: ${store!.version}',
      'polling every 250 ms',
      'service description: ${server.url}bdp.json',
    ]);
    expect(server.bdVersion, store!.version);
    expect(server.interval, const Duration(milliseconds: 250));
    expect(server.followsJournal, isFalse);
    final landing = await http.get(root);
    expect(landing.statusCode, 204);
    expect(landing.headers['link'], contains('rel="service-desc"'));
    final discovery = await http.get(root.resolve('bdp.json'));
    expect(discovery.statusCode, 200);
    final limits =
        (jsonDecode(discovery.body) as Map<String, Object?>)['limits']!
            as Map<String, Object?>;
    expect(limits['transaction'], {'operations': 1});
  });

  test('over a store whose events journal is on, says it reads the journal '
      'every interval and the store whole at least every thirty', () async {
    if (await stampedCli(journaled, absence) == null) return;
    final said = <String>[];
    final server = await serveBdStore(
      store: journaled!.directory.path,
      interval: const Duration(milliseconds: 250),
      actor: 'bdp-test',
      say: said.add,
    );
    addTearDown(server.close);
    expect(server.followsJournal, isTrue);
    expect(said, [
      'bd: ${journaled!.version}',
      'reading the events journal every 250 ms, and the store whole at '
          'least every 7500 ms',
      'service description: ${server.url}bdp.json',
    ]);
  });
}
