// The bd authority over a real bd store whose events journal is on: it
// follows the journal, a quiet store is never listed, and a human's create
// reaches the changefeed through the journal. Skipped, naming why, where no
// bd runs or the store's version stamp does not name it.
@Timeout(Duration(minutes: 3))
library;

import 'package:bdp/bd.dart';
import 'package:bdp/src/authority/bd/bd_rows.dart' show bdListArgumentsOf;
import 'package:test/test.dart';

import '../support/real_bd.dart';
import '../support/scope.dart';

typedef _Opened = ({BdScopeAuthority authority, RecordingCli bd});

void main() {
  late StampedStore? store;
  late String? absence;

  setUpAll(() async {
    (store, absence) = await StampedStore.create();
    if (store case final on?) {
      await human(on, ['config', 'set', 'events-journal', 'true']);
    }
  });

  tearDownAll(() async => store?.delete());

  /// An authority over the store, polling every [interval] on a clock that
  /// never moves, so no safety read runs; null with the test skipped naming
  /// why.
  Future<_Opened?> open({
    Duration interval = const Duration(milliseconds: 100),
    Duration? confirmInterval,
  }) async {
    final cli = await stampedCli(store, absence);
    if (cli == null) return null;
    final bd = RecordingCli(cli);
    final authority = await BdScopeAuthority.open(
      bd: bd,
      scope: scope,
      interval: interval,
      confirmInterval: confirmInterval,
      clock: TestClock().call,
    );
    addTearDown(authority.close);
    return (authority: authority, bd: bd);
  }

  int count(RecordingCli bd, String verb, {int from = 0}) =>
      bd.calls.skip(from).where((call) => call.first == verb).length;

  /// Waits, at most ten seconds, until [bd] has run [n] more `bd events
  /// tail` calls.
  Future<void> ticks(RecordingCli bd, int n) async {
    final target = count(bd, 'events') + n;
    final waited = Stopwatch()..start();
    while (count(bd, 'events') < target) {
      if (waited.elapsed > const Duration(seconds: 10)) {
        fail('waited ten seconds for $n journal ticks');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('a narrow read confirms an update and a close, of a closed bead and a '
      'gate too, and answers two beads', () async {
    if (await stampedCli(store, absence) == null) return;
    Future<String> gateOver(String work) async {
      final made = await human(store!, [
        'gate',
        'create',
        '--blocks=$work',
        '--await-id=$work-gate',
        '--reason=wait',
        '--json',
      ]);
      return (made! as Json)['id']! as String;
    }

    // A closed bead with a reason and a gate with an await id, so both fields
    // are evidenced whatever the other tests left.
    final closed = await humanCreate(store!, 'already closed');
    await human(store!, ['close', '--reason=before', '--json', '--', closed]);
    final gate = await gateOver(await humanCreate(store!, 'blocked'));
    final work = await humanCreate(store!, 'the work');
    final o = await open(
      interval: const Duration(hours: 1),
      confirmInterval: const Duration(milliseconds: 100),
    );
    if (o == null) return;
    String url(String id) => '${scope}beads/${Uri.encodeComponent(id)}';
    var writes = 0;
    Future<void> update(String id, List<Json> change, List<String> call) async {
      final from = o.bd.calls.length;
      final receipt = await o.authority.mutate('update-bead-properties', {
        'bead': url(id),
        'change': change,
      }, idempotencyKey: 'narrow-${writes++}');
      expect(receipt.status, 'completed', reason: '${receipt.json}');
      final narrow = bdListArgumentsOf([id]);
      expect(o.bd.calls.sublist(from), [narrow, call, narrow]);
    }

    List<String> priority(String id) => [
      'update',
      '--priority=1',
      '--json',
      '--',
      id,
    ];
    const raise = <Json>[
      {'op': 'replace', 'path': '/priority', 'value': 1},
    ];
    const close = <Json>[
      {'op': 'replace', 'path': '/status', 'value': 'closed'},
      {'op': 'add', 'path': '/close_reason', 'value': 'finished'},
    ];
    await update(work, raise, priority(work));
    await update(work, close, [
      'close',
      '--reason=finished',
      '--json',
      '--',
      work,
    ]);
    await update(closed, raise, priority(closed));
    await update(gate, [close.first], ['gate', 'resolve', '--', gate]);

    await human(store!, ['update', '--priority=3', '--json', '--', work]);
    await human(store!, ['update', '--priority=4', '--json', '--', closed]);
    final from = o.bd.calls.length;
    await o.authority.refreshBeads([work, closed]);
    expect(o.bd.calls.sublist(from), [
      bdListArgumentsOf([work, closed]),
    ]);
    expect((await o.authority.readBead(url(work))).properties['priority'], 3);
    expect((await o.authority.readBead(url(closed))).properties['priority'], 4);
  });

  test('opens following the journal', () async {
    final o = await open();
    if (o == null) return;
    expect(o.authority.followsJournal, isTrue);
    expect(o.bd.calls.first, ['config', 'get', 'events-journal', '--json']);
  });

  test('a quiet run of ticks makes no bd list', () async {
    final o = await open();
    if (o == null) return;
    final opened = o.bd.calls.length;
    await ticks(o.bd, 5);
    expect(count(o.bd, 'list', from: opened), 0);
  });

  test("a human's bd create reaches the changefeed through the journal, by "
      'exactly one bd list', () async {
    final o = await open();
    if (o == null) return;
    await ticks(o.bd, 1);
    final mark =
        o.authority.changePage(startNow: true).body['after']! as String;
    final before = o.bd.calls.length;
    final id = await humanCreate(store!, 'through the journal');
    final url = '${scope}beads/${Uri.encodeComponent(id)}';
    await o.authority
        .watch(after: mark)
        .firstWhere(
          (group) => (group['events']! as List<Object?>).cast<Json>().any(
            (event) => event['type'] == 'created' && event['subject'] == url,
          ),
        )
        .timeout(const Duration(seconds: 5));
    await ticks(o.bd, 3);
    expect(count(o.bd, 'list', from: before), 1);
  });
}
