import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:genesis_foundation/genesis_foundation.dart' show effect;

import '../authority.dart';
import '../authority_scope.dart';
import '../identity.dart';
import '../json_text.dart';
import '../local.dart';
import '../operations.dart';
import '../problem.dart';
import '../types.dart';
import 'bd_claims.dart';
import 'bd_cli.dart';
import 'bd_rows.dart';
import 'bd_writes.dart';

/// One bd store, read and written through bd's own CLI and JSON, served as a
/// BDP Scope (Transactional subset): in process as a `LocalScope`, and over
/// HTTP through `authorityHandler`.
///
/// **Reads.** Every Resource, page, incident-link view, snapshot, Event
/// Source and changefeed page is served from what the last whole read of the
/// store, and each narrow read of named beads since, held. A whole read is
/// one `bd list` (and one control query when it lists nothing), taken whole
/// or not at all. A narrow read is the same `bd list` with one `--id=` that
/// names every bead asked for; it puts those beads in the place of the ones
/// served and looks at no other. It is projected under what the last whole
/// read evidenced, since the rows of a few beads cannot say whether bd
/// carries a field they leave out, and a whole read is taken in its place
/// whenever it cannot say everything the whole one would: an id bd cannot be
/// asked for; a store last read as unavailable; an answer that does not hold
/// exactly the beads asked for; a row that holds a field nothing evidenced,
/// or that drops the last value that evidenced one; a dependency on a bead
/// neither served nor answered; a bead not served yet that a served bead
/// already depends on; and a bd or a row that fails it. [refreshBeads] takes
/// one. The read is held in a private in-memory [ScopeAuthority], the
/// projection, so pages, cursors, positions, checkpoints and the changefeed
/// are that authority's. A read that changes something is written into it as
/// one batch, which is one change group dated by the instant the read
/// returned. The store is polled
/// every [interval] after each poll ends, in one of two modes chosen at
/// [open]. When the store's events journal is off, each poll is a whole
/// read. When it is on, each poll reads the journal past the last record
/// seen, and a whole read is taken only when the journal shows a record
/// past it, when its answer cannot be trusted (the call fails, a seq does
/// not rise, or the record last seen no longer reads back with its `ts`),
/// whereupon the journal's head is taken again first, or when no whole read
/// has begun for [safetyInterval]; before that safety read the setting is
/// read again, and a journal turned off drops the authority to polling with
/// whole reads. The journal only signals a change: a poll that sees one
/// reads the store whole, and a narrow read moves neither the safety
/// interval nor the journal's position. While the last read could
/// not be taken whole, those reads answer `temporarily-unavailable` naming
/// why, until the next whole read; discovery, the Operation Directory, the
/// Type inventory, Type Descriptors and receipts are still served.
///
/// **Writes.** A batch holds one operation, as the discovery's transaction
/// limits advertise; a larger one is refused before admission as
/// `limit-exceeded`, binding no key. `create-bead` and
/// `update-bead-properties` are served; every other operation is refused as
/// `forbidden` before admission. Among them are the guarded text update,
/// which sets description, design and acceptance together at an expected
/// revision; a create blocked by beads the store serves, its blockers riding
/// the one `bd create` as `--deps`; a gate's create, a `create-bead` whose
/// `issue_type` is `gate`, run as `bd gate create` and found again by its
/// key, never made twice;
/// a gate's resolve, an update closing a gate, run as `bd gate resolve`;
/// and the claim of a bead for the CLI's own actor, [BdCli.actor], and the
/// release of that claim, each alone in its patch and each bd's one atomic
/// call, `bd update --claim` and `bd unclaim --if-assignee=<actor>`, where
/// any other change of both fields is an update and then a status call. bd
/// refuses a claim of a bead another holds, and a release of one, and either
/// beside another change is refused before any call.
/// Before an update the written bead is read by a narrow read, and the
/// operation's expected revision checked against it; before a create, and
/// before an update that adds a `provides:` label, the store is read whole,
/// since each looks for another bead. The operation then runs as the bd calls
/// `bd_writes.dart` plans for it, and is confirmed by narrow reads of the
/// beads it wrote (a gate's create: the gate and the bead it blocks) taken
/// after it, every [confirmInterval] until the store holds every field the
/// write authored or [within] elapses. Reads and writes share one queue, so
/// no poll runs between a write's read before it and its read-back. A create
/// that carries an id and that bd refuses takes one whole read, and answers
/// the bead another writer made under that id and its external ref.
///
/// A write call that was killed, or whose answer could not be read, is
/// answered by what the store holds, since bd may have committed. An update
/// makes none of its later calls and is judged by its read-back. A create is
/// looked for by its external ref, and a gate's create by its `await_id`, with
/// one whole read, and a merge is judged by the create's read-back. What the
/// store does not show fails, and the same key runs again, a retried update
/// writing only what the store does not hold of what its first run planned.
///
/// **Leases.** A claim carries a lease its holder must move forward. Two
/// methods beside the Scope's own serve a host in the same process:
/// [renewClaim] is `bd heartbeat`, for the claim of the CLI's own actor, and
/// [reclaimLapsed] is `bd reclaim`, for the lapsed claims of the holders its
/// caller names. Neither is a BDP operation, because a lease is no property
/// of a bead and no read serves it. A renewal changes nothing served. A
/// take-back opens each bead it takes back and takes its assignee off,
/// outside the Scope's mutations and with no receipt. The release patch gives
/// back only the actor's own claim; [reclaimLapsed] alone gives back
/// another's, and only once bd finds its lease lapsed. A take-back shares the
/// queue of the reads and writes, because it changes beads, and its caller
/// says in `startWithin` how long it may wait there: one whose turn comes
/// later takes nothing back. A renewal runs its
/// `bd heartbeat` beside that queue, at most four at once, so neither waits
/// for the other; only the whole read that judges a refused one is queued.
final class BdScopeAuthority
    with AuthorityLocalScope
    implements AuthorityScope {
  BdScopeAuthority._(
    this._bd,
    this._projection,
    this._clock, {
    required this.interval,
    required this.confirmInterval,
    required this.within,
    required this.receiptRetention,
    required this.changeBound,
  });

  /// Opens the store [bd] runs over as the Scope [scope]: reads whether its
  /// events journal is on, takes the journal's head when it is, takes the
  /// first whole read, and then polls every [interval] after each poll ends,
  /// until [close]. Every bd call the authority makes is the `config get
  /// events-journal` read of that setting, an `events tail` read of the
  /// journal, a whole read's list, its control query when the list is
  /// empty, a narrow read's list of the beads it names, a write's calls, the one `heartbeat` of a [renewClaim], or the
  /// one `reclaim` of a [reclaimLapsed]; it never runs `bd version`.
  ///
  /// A first read that cannot be taken leaves the Scope unavailable until a
  /// later one is. Throws an [ArgumentError] when [scope] is not a canonical
  /// Scope URL. [clock] dates the change groups and receipts. [snapshotLifetime]
  /// is how long a snapshot's handle is kept, as discovery advertises it.
  /// [confirmInterval], [interval] when not given, is how long the reads that
  /// confirm a write wait between them, so a store read seldom still confirms
  /// a write promptly.
  @effect
  static Future<BdScopeAuthority> open({
    required BdCli bd,
    required String scope,
    Duration interval = const Duration(seconds: 2),
    Duration? confirmInterval,
    Duration within = const Duration(seconds: 10),
    Duration receiptRetention = const Duration(days: 7),
    Duration snapshotLifetime = const Duration(minutes: 5),
    int changes = 65536,
    DateTime Function()? clock,
  }) async {
    if (changes < 1) {
      throw ArgumentError.value(changes, 'changes', 'is not positive');
    }
    final readClock = _ReadClock(clock ?? DateTime.now);
    final projection = ScopeAuthority.memory(
      scope: scope,
      clock: readClock.call,
      receiptRetention: receiptRetention,
      snapshotLifetime: snapshotLifetime,
      maximumPageItems: changes,
      maximumOperations: changes,
    );
    projection.installType({
      'id': '${scope}types/bead',
      'name': 'bd bead',
      'description': 'A bead of the bd store; its issue type is a property.',
      'describes': 'bead',
      'conformsTo': <String>[],
    });
    final authority = BdScopeAuthority._(
      bd,
      projection,
      readClock,
      interval: interval,
      confirmInterval: confirmInterval ?? interval,
      within: within,
      receiptRetention: receiptRetention,
      changeBound: changes,
    );
    await authority._serial(() async {
      if (await authority._journalOn()) {
        authority._journal = true;
        await authority._baseline();
      }
      await authority._readWhole();
    });
    authority._schedule();
    return authority;
  }

  final BdCli _bd;
  final ScopeAuthority _projection;
  final _ReadClock _clock;

  /// How long after each poll ends the next begins: a whole read of the
  /// store when polling, a read of its events journal when following it.
  final Duration interval;

  /// How many [interval]s may pass in journal mode before a whole read is
  /// taken though the journal shows no change.
  static const safetyFactor = 30;

  /// The longest a whole read waits in journal mode: [interval] times
  /// [safetyFactor].
  Duration get safetyInterval => interval * safetyFactor;

  /// Whether the authority follows the store's events journal, reading the
  /// store whole only when it signals a change; false when it polls with
  /// whole reads.
  bool get followsJournal => _journal;

  /// How long the reads that confirm a write wait between them.
  final Duration confirmInterval;

  /// How long the reads after a write wait for bd to serve it.
  final Duration within;

  /// How long a receipt's detail, and a failed receipt at all, is retained.
  final Duration receiptRetention;

  /// The most beads and links one read may change.
  final int changeBound;

  /// The page size discovery advertises by default.
  static const defaultPageItems = 50;

  /// The largest page discovery advertises; a larger `limit` is clamped.
  static const maximumPageItems = 200;

  /// The operations one transaction carries.
  static const maximumOperations = 1;

  /// The operations this authority serves; every other one is refused as
  /// `forbidden` before admission.
  static const servedOperations = {
    OperationKind.createBead,
    OperationKind.updateBeadProperties,
  };

  static final _keyPattern = RegExp(r'^[A-Za-z0-9_-]{1,256}$');

  /// The bead Type every bead is served under.
  String get beadType => '${address.scope}types/bead';

  /// The Link Type a bd dependency of [dependencyType] is served under.
  String linkType(String dependencyType) =>
      '${address.scope}types/dependency/${Uri.encodeComponent(dependencyType)}';

  /// Why the last read could not be taken whole, or null when it was.
  String? _unavailable = 'the first whole read of bd has not been taken';

  bool _closed = false;
  Timer? _timer;

  /// Whether the authority follows the store's events journal.
  bool _journal = false;

  /// The last journal seq seen, 0 when the journal held none at the
  /// baseline, and null when no baseline holds.
  int? _seq;

  /// The `ts` of the journal record at [_seq], null when [_seq] is 0.
  String? _anchor;

  /// When the last whole read began, on the authority's clock.
  DateTime? _lastWhole;
  Future<void> _tail = Future.value();

  /// How many `bd heartbeat` calls run at once: enough that a station's many
  /// claims are renewed well inside a minute, and few enough that a store's
  /// server does not meet one process for each claim at the same moment.
  static const _renewalsAtOnce = 4;

  /// How many of the [_renewalsAtOnce] places are taken.
  int _renewing = 0;

  /// The renewals waiting for a place, first asked first.
  final Queue<Completer<void>> _awaitingPlace = Queue();

  /// The end of each renewal asked for and not yet answered; none throws.
  final Set<Future<void>> _renewals = {};

  /// The properties of each served bead, by bd id.
  Map<String, JsonMap> _served = {};

  /// The bd ids whose rows, as last read, hold a value of each field bd omits
  /// when empty, by the field as [bdEvidence] names it. The last whole read's
  /// evidence is every field with a holder.
  Map<String, Set<String>> _holders = {};

  /// Each served Link's Type, source and target, by its id.
  Map<String, _Link> _servedLinks = {};

  /// The served Link id of each dependency, by the id its first generation
  /// takes.
  Map<String, String> _linkIds = {};

  /// bd ids that left a read: a Scope never reuses an identity.
  final Set<String> _withheld = {};

  /// How many generations of each dependency's Link have been served, by
  /// the id its first generation takes.
  final Map<String, int> _generations = {};

  final Set<String> _linkTypes = {};
  int _reads = 0;
  int _transactions = 0;
  final Map<String, _Retained> _byToken = {};
  final Map<String, _Retained> _byKey = {};

  @override
  ScopeAddress get address => _projection.address;

  @override
  AuthorityTypeRegistry get typeRegistry => _projection.typeRegistry;

  @override
  String get epoch => _projection.epoch;

  /// Takes a whole read of the store now, after every read and write already
  /// queued, and answers once it is applied or refused.
  @effect
  Future<void> refresh() => _serial(_readWhole);

  /// Reads the beads [ids], bd ids, alone, after every read and write already
  /// queued, and answers once the read is applied or refused: one narrow `bd
  /// list` that names them all, whose beads take the place of the ones served
  /// as one change group, or a whole read in its place when the narrow one
  /// cannot say everything the whole one would. It moves neither the time of
  /// the last whole read, by which the safety interval runs, nor the
  /// journal's position. No ids take no read.
  @effect
  Future<void> refreshBeads(Iterable<String> ids) {
    final asked = ids.toSet();
    return _serial(() => _readBeads(asked));
  }

  /// Moves the lease of the actor's claim of the bead [id], a bd id, forward:
  /// one `bd heartbeat` as [BdCli.actor], and for nobody else.
  ///
  /// It answers [BdClaimRenewed] when bd did, and nothing a read serves has
  /// changed, so no whole read is taken. When bd refuses, the store is read
  /// whole once, with no retry, and that read tells what the refusal means;
  /// bd's text never does. It is [BdClaimLost], with bd's own text, when the
  /// read shows no such bead, or shows it not `in_progress` or assigned to
  /// anybody but the actor. It is [BdClaimRenewalFailed] when the read still
  /// shows the actor holding the bead `in_progress`, and when the read cannot
  /// be taken, since a store that cannot be read does not show that the claim
  /// is lost. A bd that did not run is [BdClaimRenewalFailed] too, with no
  /// read after it, and an authority that is closed or runs bd as no named
  /// actor answers it with no call.
  ///
  /// The read's assignee is compared with [BdCli.actor] as exact text, where
  /// bd takes two spellings that differ only in their separators (`.`, `_`
  /// and `-`) for one actor. bd renews a claim stored under another such
  /// spelling, but when it refuses to, for whatever reason, the answer is
  /// [BdClaimLost] though the actor still holds the bead. So a caller claims
  /// and renews under one spelling.
  ///
  /// The `bd heartbeat` runs beside the queue of the reads and writes, so it
  /// waits for none of them and none waits for it. At most four run at once;
  /// a further one starts when an earlier one ends, in the order they were
  /// asked for. The whole read after a refusal, and the judgment over it, take
  /// their turn in the queue. A renewal asked for beside the claim it renews
  /// may run before that claim and be refused, so a caller awaits its claim
  /// first, and renews well inside the lease. An [id] holding NUL is refused
  /// by the CLI with an [ArgumentError] before anything runs.
  @effect
  Future<BdClaimRenewal> renewClaim(String id) {
    final renewal = _renew(id);
    final ended = _settled(renewal);
    _renewals.add(ended);
    unawaited(ended.whenComplete(() => _renewals.remove(ended)));
    return renewal;
  }

  /// Runs one renewal: its `bd heartbeat` in one of the [_renewalsAtOnce]
  /// places, and the judgment of a refused one in the queue.
  @effect
  Future<BdClaimRenewal> _renew(String id) async {
    if (_renewing < _renewalsAtOnce) {
      _renewing++;
    } else {
      final place = Completer<void>();
      _awaitingPlace.add(place);
      await place.future;
    }
    final BdOutput output;
    try {
      if (_noLeaseCall case final why?) return BdClaimRenewalFailed(why);
      output = await _bd.run(bdHeartbeatArguments(id));
    } on BdFailure catch (failure) {
      return BdClaimRenewalFailed(failure.message);
    } finally {
      // A place given up goes straight to the first renewal waiting for one,
      // so a renewal asked for meanwhile cannot take it.
      if (_awaitingPlace.isEmpty) {
        _renewing--;
      } else {
        _awaitingPlace.removeFirst().complete();
      }
    }
    if (output.exitCode == 0) return const BdClaimRenewed();
    return _serial(() => _judgeRefused(id, bdExplain(output)));
  }

  /// Takes the one whole read that tells what bd's [refusal] to renew the
  /// claim of [id] means, and answers it.
  @effect
  Future<BdClaimRenewal> _judgeRefused(String id, String refusal) async {
    if (await _readAfterCall() case final why?) {
      return BdClaimRenewalFailed(
        '$refusal; and the store could not be read after it: $why',
      );
    }
    final bead = _served[id];
    final held =
        bead?['status'] == 'in_progress' && bead?['assignee'] == _bd.actor;
    return held ? BdClaimRenewalFailed(refusal) : BdClaimLost(refusal);
  }

  /// Takes back every claim of [holders] whose lease lapsed at least [grace]
  /// ago: one `bd reclaim`, which alone judges the lapse. The claims are
  /// those of the actors the caller names, and need not be [BdCli.actor]'s.
  ///
  /// bd opens each bead it takes back and takes its assignee off, in its one
  /// call and by no mutation of the Scope, so the change leaves no receipt.
  /// The answer is [BdReclaimed] with each claim, and with none when bd found
  /// none, whereupon no read is taken. When any was taken back, the store is
  /// read whole once before the answer, so the authority already serves the
  /// beads as the store then holds them. When that read cannot be taken, the
  /// answer still carries every claim, its [BdReclaimed.unread] says why, and
  /// the authority's reads answer `temporarily-unavailable` until its next
  /// whole read.
  ///
  /// It is [BdReclaimFailed], with no read after it, when bd cannot run or is
  /// killed, refuses, or prints an answer that cannot be read. That does not
  /// say that nothing was taken back: the next whole read serves whatever bd
  /// did, and a repeated call takes back only what is still held and lapsed.
  /// An authority that is closed or runs bd as no named actor answers it with
  /// no call.
  ///
  /// [startWithin] is the longest the call may wait for its turn, from when it
  /// is asked for, on the authority's clock: how long the caller's own reasons
  /// to take the claims back stay good. One whose turn comes later is
  /// [BdReclaimFailed] too, and takes nothing back: it runs neither bd nor a
  /// read. One that waited exactly [startWithin] still runs. It bounds the wait
  /// and not the run.
  ///
  /// The [grace] is passed in whole seconds, rounded up. Throws an
  /// [ArgumentError] before any call when it or [startWithin] is negative,
  /// when [holders] is empty, and when a holder is blank or holds a comma, a
  /// double quote, a line break or NUL: bd could then take back claims of
  /// holders nobody named. Unlike the heartbeat of a [renewClaim], it waits for
  /// whatever is queued before it, because it changes beads.
  @effect
  Future<BdReclaim> reclaimLapsed({
    required Duration grace,
    required Set<String> holders,
    required Duration startWithin,
  }) async {
    final arguments = bdReclaimArguments(grace: grace, holders: holders);
    if (startWithin.isNegative) {
      throw ArgumentError.value(startWithin, 'startWithin', 'is negative');
    }
    final asked = _clock.now();
    return _serial(() async {
      if (_noLeaseCall case final why?) return BdReclaimFailed(why);
      final waited = _clock.now().difference(asked);
      if (waited > startWithin) {
        return BdReclaimFailed(
          'the take-back waited $waited for its turn, longer than the '
          '$startWithin it was allowed, and bd was not run',
        );
      }
      final List<BdLapsedClaim> claims;
      try {
        claims = bdReclaimedOf(await _bd.json(arguments));
      } on BdFailure catch (failure) {
        return BdReclaimFailed(failure.message);
      } on FormatException catch (unreadable) {
        return BdReclaimFailed(unreadable.message);
      }
      if (claims.isEmpty) return BdReclaimed(claims);
      return BdReclaimed(claims, unread: await _readAfterCall());
    });
  }

  /// Why no lease call can be made, or null when one can.
  String? get _noLeaseCall => _closed
      ? 'the authority is closed'
      : _bd.actor.isEmpty
      ? 'the authority runs bd as no named actor'
      : null;

  /// Takes one whole read; answers why it could not be taken, or null.
  @effect
  Future<String?> _readAfterCall() async {
    await _readWhole();
    return _closed ? 'the authority is closed' : _unavailable;
  }

  /// Stops reading the store, waits for the renewals and the read or write in
  /// flight, then ends every live [watch] stream and drops the projection. A
  /// renewal still waiting to start answers [BdClaimRenewalFailed] and runs
  /// nothing.
  @override
  @effect
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    await Future.wait(_renewals);
    await _serial(() async {});
    _projection.close();
  }

  // Polling.

  @effect
  void _schedule() {
    if (_closed) return;
    _timer = Timer(interval, _poll);
  }

  @effect
  void _poll() => unawaited(_pollThenSchedule());

  @effect
  Future<void> _pollThenSchedule() async {
    await _serial(_tick);
    _schedule();
  }

  /// One poll: a whole read when polling, and in journal mode a whole read
  /// only when the journal shows a record past [_seq], cannot be trusted, or
  /// no whole read has begun for [safetyInterval].
  @effect
  Future<void> _tick() async {
    if (_closed) return;
    if (!_journal) return _readWhole();
    final seq = _seq;
    if (seq == null) return _rebaseline();
    final (:records, floor: _) = await _journalTail(seq > 0 ? seq - 1 : 0);
    if (records == null) return _rebaseline();
    if (seq > 0) {
      final first = records.firstOrNull;
      if (first == null || first.seq != seq || first.ts != _anchor) {
        return _rebaseline();
      }
    }
    final fresh = seq > 0 ? records.skip(1) : records;
    if (fresh.isNotEmpty) {
      _seq = fresh.last.seq;
      _anchor = fresh.last.ts;
      return _readWhole();
    }
    if (_lastWhole case final last?
        when _clock.now().difference(last) < safetyInterval) {
      return;
    }
    if (!await _journalOn()) {
      _journal = false;
      _seq = null;
      _anchor = null;
    }
    return _readWhole();
  }

  /// Takes a fresh baseline of the journal, then a whole read.
  @effect
  Future<void> _rebaseline() async {
    await _baseline();
    await _readWhole();
  }

  /// Whether `bd config get events-journal` answers that the store's events
  /// journal is on; false when the call fails.
  @effect
  Future<bool> _journalOn() async {
    final BdOutput output;
    try {
      output = await _bd.run(const [
        'config',
        'get',
        'events-journal',
        '--json',
      ]);
    } on BdFailure {
      return false;
    }
    return output.exitCode == 0 && _on(output.stdout);
  }

  /// Whether [printed] says true: as the JSON boolean or text true, an
  /// object whose `value` is either, or the plain text true.
  static bool _on(String printed) {
    final Object? json;
    try {
      json = jsonDecode(printed);
    } on FormatException {
      return printed.trim() == 'true';
    }
    return switch (json) {
      true || 'true' || {'value': true || 'true'} => true,
      _ => false,
    };
  }

  /// Sets [_seq] and [_anchor] from the journal's head: its last record, or
  /// seq 0 and no anchor when it holds none. A head below a truncated
  /// journal's retained window is read from that window's floor. Any other
  /// failure leaves no baseline.
  @effect
  Future<void> _baseline() async {
    _seq = null;
    _anchor = null;
    var answer = await _journalTail(0);
    if (answer case (records: null, :final floor?)) {
      answer = await _journalTail(floor - 1);
    }
    final records = answer.records;
    if (records == null) return;
    _seq = records.lastOrNull?.seq ?? 0;
    _anchor = records.lastOrNull?.ts;
  }

  /// What `bd events tail --since=[since]` answered: its records, in seq
  /// order, or null with the floor of the retained window when bd refused
  /// [since] as below it. Records are null, and the floor too, when the
  /// call fails otherwise, a line is not a record with an integer `seq` and
  /// a text `ts`, or the seqs do not strictly rise.
  @effect
  Future<({List<_Record>? records, int? floor})> _journalTail(int since) async {
    const untrusted = (records: null, floor: null);
    final BdOutput output;
    try {
      output = await _bd.run(['events', 'tail', '--since=$since', '--json']);
    } on BdFailure {
      return untrusted;
    }
    if (output.exitCode != 0) {
      final Object? refusal;
      try {
        refusal = jsonDecode(output.stdout);
      } on FormatException {
        return untrusted;
      }
      return switch (refusal) {
        {'code': 'events_journal_truncated', 'floor': final int floor}
            when floor > 0 =>
          (records: null, floor: floor),
        _ => untrusted,
      };
    }
    final records = <_Record>[];
    for (final line in const LineSplitter().convert(output.stdout)) {
      if (line.trim().isEmpty) continue;
      final Object? json;
      try {
        json = jsonDecode(line);
      } on FormatException {
        return untrusted;
      }
      if (json case {
        'seq': final int seq,
        'ts': final String ts,
      } when records.isEmpty || seq > records.last.seq) {
        records.add((seq: seq, ts: ts));
      } else {
        return untrusted;
      }
    }
    return (records: records, floor: null);
  }

  /// Runs [task] after every task queued before it. Every bd call but the
  /// `bd heartbeat` of a renewal is made inside a task and awaited before the
  /// next, since the [BdCli] keeps no order of its own.
  @effect
  Future<T> _serial<T>(Future<T> Function() task) {
    final call = _after(_tail, task);
    _tail = _settled(call);
    return call;
  }

  @effect
  static Future<T> _after<T>(
    Future<void> previous,
    Future<T> Function() task,
  ) async {
    await previous;
    return task();
  }

  static Future<void> _settled(Future<Object?> call) async {
    try {
      await call;
    } on Object {
      return;
    }
  }

  // Reading the store.

  @effect
  Future<void> _readWhole() async {
    if (_closed) return;
    _lastWhole = _clock.now();
    final refusal = await _take();
    if (_closed) return;
    _unavailable = refusal;
  }

  /// Takes one whole read and applies it; answers why it could not be
  /// taken, or null.
  @effect
  Future<String?> _take() async {
    final Object? listed;
    try {
      listed = await _bd.json(bdListArguments);
    } on BdFailure catch (failure) {
      return 'bd list failed: ${failure.message}';
    }
    final returned = _clock.now();
    if (listed is! List<Object?>) return 'bd list answered no list';
    if (listed.isEmpty) {
      final Object? control;
      try {
        control = await _bd.json(bdControlArguments);
      } on BdFailure catch (failure) {
        return 'bd list read nothing, and the control query failed: '
            '${failure.message}';
      }
      if (control is! Map<String, Object?> || control.isEmpty) {
        return 'bd list read nothing, and the control query found no rows';
      }
    }
    final BdRead read;
    try {
      read = projectBdRows(listed);
    } on FormatException catch (refusal) {
      return refusal.message;
    }
    final refusal = _apply(read, returned);
    if (refusal == null) {
      _holders = {};
      _hold(listed);
    }
    return refusal;
  }

  /// Puts the beads of [ids] as bd holds them now in the place of the ones
  /// served, by one narrow read, or by a whole read when the narrow one
  /// cannot say everything the whole one would. No ids take no read, since an
  /// empty `--id=` filters nothing.
  @effect
  Future<void> _readBeads(Set<String> ids) async {
    if (_closed || ids.isEmpty) return;
    if (!await _takeNamed(ids)) await _readWhole();
  }

  /// Takes one narrow read of [ids] and applies it; false, with nothing
  /// applied, when it cannot say everything a whole read would.
  @effect
  Future<bool> _takeNamed(Set<String> ids) async {
    // What can be known before the call is decided before it.
    if (_unavailable != null) return false;
    // bd splits its text on commas, an empty one filters nothing, and the CLI
    // refuses NUL.
    if (ids.any(
      (id) => id.isEmpty || id.contains(',') || id.contains('\u0000'),
    )) {
      return false;
    }
    // A whole read moves the target of a link to a bead that has appeared.
    if (ids.any((id) => !_served.containsKey(id) && _awaited(id))) {
      return false;
    }
    final Object? listed;
    try {
      listed = await _bd.json(bdListArgumentsOf(ids));
    } on BdFailure {
      return false;
    }
    final returned = _clock.now();
    if (listed is! List<Object?> || !_answers(listed, ids)) return false;
    final evidence = {
      for (final MapEntry(key: field, value: holders) in _holders.entries)
        if (holders.isNotEmpty) field,
    };
    final carried = bdEvidence(listed);
    if (!evidence.containsAll(carried)) return false;
    // No row still holds the field, and no bead left unread held it.
    if (evidence
        .difference(carried)
        .any((field) => ids.containsAll(_holders[field]!))) {
      return false;
    }
    final BdRead read;
    try {
      read = projectBdRows(listed, evidence: evidence);
    } on FormatException {
      return false;
    }
    if (read.dependencies.any(
      (dependency) =>
          !read.beads.containsKey(dependency.target) &&
          !_served.containsKey(dependency.target),
    )) {
      return false;
    }
    if (_apply(read, returned, asked: ids) != null) return false;
    for (final holders in _holders.values) {
      holders.removeAll(ids);
    }
    _hold(listed);
    return true;
  }

  /// Whether [rows] are exactly the beads [ids], each once.
  static bool _answers(List<Object?> rows, Set<String> ids) {
    final answered = <String>{};
    for (final row in rows) {
      if (row is! Map<String, Object?>) return false;
      final id = row['id'];
      if (id is! String || !ids.contains(id) || !answered.add(id)) {
        return false;
      }
    }
    return answered.length == ids.length;
  }

  /// Whether a served Link targets the bead [id] as one no read serves.
  bool _awaited(String id) {
    final target = _unservedUrl(id);
    return _servedLinks.values.any((link) => link.target == target);
  }

  /// Adds each bead of [rows] to the holders of what its row evidences.
  @effect
  void _hold(List<Object?> rows) {
    for (final row in rows.cast<Map<String, Object?>>()) {
      for (final field in bdEvidence([row])) {
        (_holders[field] ??= {}).add(row['id']! as String);
      }
    }
  }

  /// Writes [read] into the projection as one batch dated [returned];
  /// answers why it could not be, or null.
  ///
  /// [read] is the whole store's, unless [asked] names the beads it is of:
  /// then only those beads and the links they hold are compared, written and
  /// replaced, and no bead is deleted.
  @effect
  String? _apply(BdRead read, DateTime returned, {Set<String>? asked}) {
    final beads = {
      for (final MapEntry(:key, :value) in read.beads.entries)
        if (!_withheld.contains(key)) key: value,
    };
    for (final id in beads.keys) {
      if (ScopeAddress.idPathProblem(_segment(id)) case final problem?) {
        return 'bd id $id cannot be a Bead identity: $problem';
      }
    }
    final wanted = <String, _Link>{};
    for (final dependency in read.dependencies) {
      if (!beads.containsKey(dependency.holder)) continue;
      final base = _linkBase(dependency);
      if (ScopeAddress.idPathProblem(address.localId(base).substring(6))
          case final problem?) {
        return 'a dependency of ${dependency.holder} cannot be a Link '
            'identity: $problem';
      }
      wanted[base] = (
        type: linkType(dependency.type),
        source: _beadUrl(dependency.holder),
        target:
            beads.containsKey(dependency.target) ||
                (asked != null && _served.containsKey(dependency.target))
            ? _beadUrl(dependency.target)
            : _unservedUrl(dependency.target),
      );
    }
    // The links served before, of the beads this read is of. A named bead's
    // are found from the dependencies served on it, never by a pass over
    // every link.
    final earlier = asked == null ? _linkIds : _linksOf(asked);
    final operations = <JsonMap>[];
    final linkIds = <String, String>{};
    final generations = <String, int>{};
    for (final MapEntry(key: base, value: id) in earlier.entries) {
      if (wanted[base] == _servedLinks[id]) {
        linkIds[base] = id;
      } else {
        operations.add({'operation': 'deleteLink', 'link': id});
      }
    }
    final gone = [
      if (asked == null)
        for (final id in _served.keys)
          if (!beads.containsKey(id)) id,
    ];
    for (final id in gone) {
      operations.add({'operation': 'deleteBead', 'bead': _beadUrl(id)});
    }
    for (final MapEntry(key: id, value: properties) in beads.entries) {
      final served = _served[id];
      if (served == null) {
        operations.add({
          'operation': 'createBead',
          'id': _beadUrl(id),
          'type': beadType,
          'properties': properties,
        });
      } else if (!jsonEquals(served, properties)) {
        operations.add({
          'operation': 'updateBeadProperties',
          'bead': _beadUrl(id),
          'change': [
            {'op': 'replace', 'path': '', 'value': properties},
          ],
        });
      }
    }
    for (final MapEntry(key: base, value: link) in wanted.entries) {
      if (linkIds.containsKey(base)) continue;
      final generation = (_generations[base] ?? 0) + 1;
      final id = generation == 1 ? base : '$base/$generation';
      generations[base] = generation;
      linkIds[base] = id;
      operations.add({
        'operation': 'createLink',
        'id': id,
        'type': link.type,
        'source': link.source,
        'target': link.target,
        'properties': <String, Object?>{},
      });
    }
    if (operations.length > changeBound) {
      return 'the read changes ${operations.length} beads and links, past '
          'the bound of $changeBound';
    }
    final types = {for (final link in wanted.values) link.type};
    for (final type in types.difference(_linkTypes)) {
      final name = Uri.decodeComponent(type.split('/').last);
      try {
        _projection.installType({
          'id': type,
          'name': 'bd dependency $name',
          'description': 'A bd dependency of type $name.',
          'describes': 'link',
          'conformsTo': <String>[],
          'source': {
            'conformsTo': [beadType],
            'external': 'none',
          },
          'target': {
            'conformsTo': [beadType],
          },
        });
      } on ArgumentError catch (refusal) {
        return 'the Link Type of bd dependency $name cannot be installed: '
            '${refusal.message}';
      }
      _linkTypes.add(type);
    }
    if (operations.isNotEmpty) {
      final AuthorityReceipt receipt;
      try {
        receipt = _clock.at(
          returned,
          () => _projection.mutate('batch', {
            'operations': operations,
          }, idempotencyKey: 'read-${++_reads}'),
        );
      } on AuthorityProblem catch (problem) {
        return 'the read could not be applied: ${problem.title}';
      }
      if (receipt.status != 'completed') {
        final problem = receipt.problem;
        return 'the read could not be applied: ${problem?['title']}'
            '${problem?['detail'] == null ? '' : ': ${problem!['detail']}'}';
      }
    }
    _generations.addAll(generations);
    final links = {
      for (final MapEntry(key: base, value: id) in linkIds.entries)
        id: wanted[base]!,
    };
    if (asked == null) {
      _withheld.addAll(gone);
      _served = beads;
      _linkIds = linkIds;
      _servedLinks = links;
    } else {
      for (final MapEntry(key: base, value: id) in earlier.entries) {
        _linkIds.remove(base);
        _servedLinks.remove(id);
      }
      _served.addAll(beads);
      _linkIds.addAll(linkIds);
      _servedLinks.addAll(links);
    }
    return null;
  }

  /// The served Link ids of the dependencies served on the beads [ids], by
  /// the id the first generation of each takes.
  Map<String, String> _linksOf(Set<String> ids) {
    final links = <String, String>{};
    for (final holder in ids) {
      final served = _served[holder]?['dependencies'];
      if (served is! List<Object?>) continue;
      for (final dependency in served.cast<JsonMap>()) {
        final base = _linkBase((
          holder: holder,
          type: dependency['type']! as String,
          target: dependency['depends_on_id']! as String,
        ));
        if (_linkIds[base] case final id?) links[base] = id;
      }
    }
    return links;
  }

  static String _segment(String id) => Uri.encodeComponent(id);

  /// The characters a target is percent-encoded twice for: the separators and
  /// control characters no identity may encode, and `%`.
  static final _encodedTwice = RegExp(r'[/\\%\x00-\x1F\x7F]');

  /// [target] as the one segment that names it in a Link's identity:
  /// percent-encoded once, or twice when it holds one of [_encodedTwice].
  /// Only a segment encoded twice holds `%25`, so no two targets share one.
  static String _targetSegment(String target) {
    final once = _segment(target);
    return target.contains(_encodedTwice) ? _segment(once) : once;
  }

  String _beadUrl(String id) => '${address.beads}${_segment(id)}';

  /// What a Link targets the bead [id] by while no read serves it.
  static String _unservedUrl(String id) => 'urn:bd:${_segment(id)}';

  String _linkBase(BdDependency dependency) =>
      '${address.links}${_segment(dependency.holder)}/'
      '${_segment(dependency.type)}/${_targetSegment(dependency.target)}';

  /// The bd id of the served bead at [url], or null.
  String? _bdIdOf(String url) {
    final id = _idSpelledBy(url);
    return id != null && _served.containsKey(id) ? id : null;
  }

  /// The bd id [url] spells as a Bead URL of this Scope, served or not, or
  /// null.
  String? _idSpelledBy(String url) {
    if (!url.startsWith(address.beads)) return null;
    final String id;
    try {
      id = Uri.decodeComponent(url.substring(address.beads.length));
    } on ArgumentError {
      return null;
    } on FormatException {
      return null;
    }
    return _beadUrl(id) == url ? id : null;
  }

  // Reads.

  /// [read], unless the last read could not be taken whole.
  T _whole<T>(T Function() read) {
    if (_unavailable case final why?) {
      throw AuthorityProblem(
        'temporarily-unavailable',
        title: 'The bd store could not be read whole',
        detail: why,
      );
    }
    return read();
  }

  static int? _clamp(int? limit) =>
      limit != null && limit > maximumPageItems ? maximumPageItems : limit;

  @override
  AuthorityRead observe() => _projection.observe();

  /// The projection's Transactional discovery document, advertising one
  /// operation per transaction and pages of [defaultPageItems] by default
  /// and [maximumPageItems] at most.
  @override
  AuthorityRead discoveryDocument() {
    final read = _projection.discoveryDocument();
    final body = jsonCopy(read.body)! as JsonMap;
    final limits = body['limits']! as JsonMap;
    limits['page'] = {
      'defaultItems': defaultPageItems,
      'maximumItems': maximumPageItems,
    };
    limits['transaction'] = {'operations': maximumOperations};
    return AuthorityRead(body, epoch: read.epoch, position: read.position);
  }

  @override
  AuthorityRead operationDirectory() => _projection.operationDirectory();

  @override
  AuthorityRead typeInventory({int? limit, String? cursor}) =>
      _projection.typeInventory(limit: _clamp(limit), cursor: cursor);

  @override
  AuthorityRead typeDescriptor(String id) => _projection.typeDescriptor(id);

  @override
  AuthorityRead resource(String reference) =>
      _whole(() => _projection.resource(reference));

  @override
  AuthorityRead collection(
    AuthorityResourceKind kind, {
    String? type,
    String? conformsTo,
    String? source,
    String? target,
    String? endpoint,
    int? limit,
    String? cursor,
  }) => _whole(
    () => _projection.collection(
      kind,
      type: type,
      conformsTo: conformsTo,
      source: source,
      target: target,
      endpoint: endpoint,
      limit: _clamp(limit),
      cursor: cursor,
    ),
  );

  @override
  AuthorityRead incidentLinkPage(
    String reference, {
    String direction = 'both',
    int? limit,
    String? cursor,
  }) => _whole(
    () => _projection.incidentLinkPage(
      reference,
      direction: direction,
      limit: _clamp(limit),
      cursor: cursor,
    ),
  );

  @override
  AuthorityRead changePage({
    String? after,
    bool startNow = false,
    int? limit,
  }) => _whole(
    () => _projection.changePage(
      after: after,
      startNow: startNow,
      limit: _clamp(limit),
    ),
  );

  /// The projection's changefeed: every group after [after], then each
  /// whole read's group as it is applied. A stream stays open while a read
  /// cannot be taken, and delivers the next whole read's group.
  @override
  @effect
  Stream<JsonMap> watch({String? after}) => _projection.watch(after: after);

  @override
  @effect
  AuthorityRead snapshotDocument() => _whole(_projection.snapshotDocument);

  @override
  AuthorityRead snapshotHandle(String token) =>
      _whole(() => _projection.snapshotHandle(token));

  @override
  AuthorityRead events({String? resource, String? after, int? limit}) => _whole(
    () => _projection.events(
      resource: resource,
      after: after,
      limit: _clamp(limit),
    ),
  );

  @override
  void requireMinimum({
    String? epoch,
    String? view,
    required String position,
    required AuthorityRead observed,
  }) => _projection.requireMinimum(
    epoch: epoch,
    view: view,
    position: position,
    observed: observed,
  );

  /// This authority's receipt at [token] for [principal]; another
  /// principal's, an unknown or a forgotten one is `resource-not-found`.
  @override
  AuthorityRead receipt(
    String token, {
    String principal = authorityAnonymousPrincipal,
  }) {
    final observed = _projection.observe();
    final retained = _byToken[token];
    final body = retained == null || retained.principal != principal
        ? null
        : _project(retained, _clock.now());
    if (body == null) {
      throw AuthorityProblem('resource-not-found', title: bdNoResourceTitle);
    }
    return AuthorityRead(
      body,
      epoch: observed.epoch,
      position: observed.position,
    );
  }

  /// The receipt as served at [now]: its detail until it expires, then the
  /// compact `expired` form for a completed receipt and nothing for a failed
  /// one.
  JsonMap? _project(_Retained retained, DateTime now) {
    final receipt = retained.receipt;
    if (!now.isAfter(retained.expiresAt)) return receipt;
    if (retained.status == 'failed') return null;
    return {
      for (final key in [
        'id', 'status', 'idempotencyKey', 'scopeEpoch', 'authorizationView', //
        'transaction', 'requiredPosition', 'effectPosition',
      ])
        if (receipt.containsKey(key)) key: receipt[key],
      'detail': 'expired',
      'allocated': [
        for (final entry in (receipt['results']! as List).cast<JsonMap>())
          if (entry['outcome'] == 'created')
            {
              'operationIndex': entry['operationIndex'],
              'operationName': ?entry['operationName'],
              'id': (entry['resource']! as JsonMap)['id'],
              'type': (entry['resource']! as JsonMap)['type'],
            },
      ],
    };
  }

  // Mutations.

  /// Submits [body] to the operation [target] as one Mutation Transaction
  /// of one operation, written through bd.
  ///
  /// Decides, in order: the key's spelling (`malformed-request`); an
  /// unserved target or operation (`forbidden`); the request's parse; the
  /// receipt retained under the principal and key (`idempotency-conflict`
  /// for another request, the receipt for the same one, but for a failure
  /// that runs again: a create whose merge failed or that printed no id, a bd
  /// that could not be started, a metadata file of an update that could not
  /// be written, and a write bd gave no usable answer to that the store does
  /// not show); more than one operation
  /// (`limit-exceeded`, binding no key); then, in the queue, a read before
  /// the write, of the bead for an update and of the whole store for a create
  /// or an update that adds a `provides:` label (`temporarily-unavailable`
  /// when it cannot be taken, binding no key), the write, and its
  /// confirmation.
  @override
  @effect
  Future<AuthorityReceipt> mutate(
    String target,
    Object? body, {
    required String idempotencyKey,
    String principal = authorityAnonymousPrincipal,
    Map<String, String> inadmissibleNumbers = const {},
    bool admitNew = true,
  }) async {
    if (!_keyPattern.hasMatch(idempotencyKey)) {
      throw AuthorityProblem('malformed-request', title: bdKeyTitle);
    }
    if (ScopeAuthority.unservedTargets.containsValue(target)) {
      throw _unserved(null);
    }
    final List<Operation> operations;
    if (target == 'batch') {
      operations = parseBatch(body, address);
    } else {
      final kind = OperationKind.byTarget(target);
      if (kind == null) {
        throw AuthorityProblem('resource-not-found', title: bdTargetTitle);
      }
      if (!servedOperations.contains(kind)) throw _unserved(null);
      operations = [parseSingleton(kind, body, address)];
    }
    for (final operation in operations) {
      if (!servedOperations.contains(operation.kind)) {
        throw _unserved(
          target == 'batch' ? '${operation.pointer}/operation' : null,
        );
      }
    }
    final fingerprint = semanticFingerprint(
      operations,
      inadmissibleNumbers: inadmissibleNumbers,
    );
    return _serial(
      () => _admit(
        operations,
        fingerprint: fingerprint,
        key: idempotencyKey,
        principal: principal,
        inadmissible: inadmissibleNumbers,
        admitNew: admitNew,
      ),
    );
  }

  @effect
  Future<AuthorityReceipt> _admit(
    List<Operation> operations, {
    required String fingerprint,
    required String key,
    required String principal,
    required Map<String, String> inadmissible,
    required bool admitNew,
  }) async {
    final now = _clock.now();
    final bound = '$principal\n$key';
    JsonMap? first;
    if (_byKey[bound] case final retained?) {
      if (retained.status == 'failed' && now.isAfter(retained.expiresAt)) {
        _byKey.remove(bound);
        _byToken.remove(retained.token);
      } else if (retained.fingerprint != fingerprint) {
        throw AuthorityProblem(
          'idempotency-conflict',
          title: bdKeyBoundTitle,
          instance: retained.receipt['id']! as String,
        );
      } else if (!retained.runsAgain) {
        return AuthorityReceipt(
          _project(retained, now)!,
          position: _projection.observe().position,
        );
      } else {
        first = retained.first;
      }
    }
    if (operations.length > maximumOperations) {
      throw AuthorityProblem(
        'limit-exceeded',
        title: bdTooManyTitle,
        detail: 'this authority writes one operation per transaction',
        limit: 'transaction.operations',
      );
    }
    if (!admitNew) throw const AuthorityNotAdmitted();
    if (_readAlone(operations.single) case final id?) {
      await _readBeads({id});
    } else {
      await _readWhole();
    }
    if (_unavailable case final why?) {
      throw AuthorityProblem(
        'temporarily-unavailable',
        title: bdUnreadTitle,
        detail: why,
      );
    }
    final operation = operations.single;
    final number = ++_transactions;
    final token = '$epoch-b$number';
    final before = _projection.observe().position;
    final core = <String, Object?>{
      'id': '${address.receipts}$token',
      'status': 'completed',
      'detail': 'available',
      'idempotencyKey': key,
      'scopeEpoch': epoch,
      'authorizationView': authorityViewToken,
      'transaction': 'b$number',
      'requiredPosition': before,
    };
    final expiresAt = now.add(receiptRetention);
    JsonMap receipt;
    var runsAgain = false;
    JsonMap? planned;
    try {
      final (outcome, id) = await _write(operation, key, inadmissible, first);
      final after = _projection.observe().position;
      if (after != before) {
        core['requiredPosition'] = after;
        core['effectPosition'] = after;
      }
      receipt = {
        ...core,
        'results': [
          {
            'operationIndex': operation.index,
            'operationName': ?operation.name,
            'outcome': outcome,
            'resource': _projection.resource(_beadUrl(id)).body,
          },
        ],
        'next': null,
        'expiresAt': instant(expiresAt),
      };
    } on _Failed catch (failure) {
      runsAgain = failure.runsAgain;
      planned = failure.first;
      receipt = {
        ...core,
        'status': 'failed',
        'problem': failure.problem.toJson(
          operationIndex: operation.index,
          operationName: operation.name,
        ),
        'expiresAt': instant(expiresAt),
      };
    }
    final retained = _Retained(
      token: token,
      principal: principal,
      fingerprint: fingerprint,
      status: receipt['status']! as String,
      expiresAt: expiresAt,
      receipt: receipt,
      runsAgain: runsAgain,
      first: planned,
    );
    _byToken[token] = retained;
    _byKey[bound] = retained;
    return AuthorityReceipt(receipt, position: _projection.observe().position);
  }

  /// The bd id of the one bead a write of [operation] is preceded by a read
  /// of, or null when the whole store is read: for a create, which looks for a
  /// bead already made under its key, and for an update that adds a
  /// `provides:` label, which looks for another bead holding the export label.
  /// The bead need not be served, so one another actor has just made is found.
  String? _readAlone(Operation operation) => switch (operation) {
    UpdateProperties(subject: CanonicalRef(:final url), :final change)
        when !bdAddsProvides(change) =>
      _idSpelledBy(url),
    _ => null,
  };

  /// Writes [operation] through bd and confirms it; answers its outcome and
  /// the bd id of its bead, or throws [_Failed]. [first] is the properties an
  /// earlier run of this update under its key was planned over, or null.
  @effect
  Future<(String, String)> _write(
    Operation operation,
    String key,
    Map<String, String> inadmissible,
    JsonMap? first,
  ) async {
    final prefix = operation.pointer;
    final offending = [
      for (final pointer in inadmissible.keys)
        if (pointer == prefix || pointer.startsWith('$prefix/')) pointer,
    ];
    if (offending.isNotEmpty) {
      throw _Failed(
        AuthorityProblem(
          'validation-failed',
          title: bdNumberTitle,
          pointer: offending.first,
          diagnostics: [
            for (final pointer in offending)
              {
                'message':
                    'number at $pointer does not round-trip through binary64',
              },
          ],
        ),
      );
    }
    return switch (operation) {
      final UpdateProperties update => (
        'updated',
        await _update(update, first),
      ),
      final CreateBead create => ('created', await _create(create, key)),
      _ => throw _Failed(_unserved(null)),
    };
  }

  /// Writes the update [operation], planned over [first] when it is a retry.
  /// A failure that may run again carries the properties the first run was
  /// planned over.
  @effect
  Future<String> _update(UpdateProperties operation, JsonMap? first) async {
    final id = switch (operation.subject) {
      CanonicalRef(:final url) => _bdIdOf(url),
      _ => null,
    };
    if (id == null) {
      throw _Failed(
        AuthorityProblem(
          'resource-not-found',
          title: bdNoResourceTitle,
          pointer: '${operation.pointer}/bead',
        ),
      );
    }
    final record = _projection.resource(_beadUrl(id)).body;
    if (operation.expectedRevision case final expected?
        when expected != record['revision']) {
      throw _Failed(
        AuthorityProblem(
          'revision-mismatch',
          title: bdMovedTitle,
          pointer: '${operation.pointer}/expectedRevision',
        ),
      );
    }
    final properties = record['properties']! as JsonMap;
    final BdUpdatePlan plan;
    try {
      plan = planBdUpdate(
        operation,
        id,
        properties,
        actor: _bd.actor,
        served: _served,
        first: first,
      );
    } on BdWriteRefused catch (refusal) {
      throw _Failed(refusal.problem);
    }
    try {
      await _writeUpdate(operation, id, plan, retried: first != null);
    } on _Failed catch (failure) {
      if (!failure.runsAgain) rethrow;
      throw _Failed(
        failure.problem,
        runsAgain: true,
        first: first ?? properties,
      );
    }
    return id;
  }

  /// Makes the calls of [plan], the update [operation] of the bead [id], and
  /// confirms them. The first call bd gives no usable answer to is the last
  /// one made, and the read-back then says what the update is.
  @effect
  Future<void> _writeUpdate(
    UpdateProperties operation,
    String id,
    BdUpdatePlan plan, {
    required bool retried,
  }) async {
    try {
      for (final call in plan.calls) {
        if (call.contains(bdMetadataFileArgument)) {
          await _withMetadataFile(
            plan.metadata!,
            (argument) => _call([
              for (final each in call)
                each == bdMetadataFileArgument ? argument : each,
            ], operation),
            (why) => _Failed(
              AuthorityProblem(
                'revision-mismatch',
                title: bdUnrunTitle,
                detail: why,
              ),
              runsAgain: true,
            ),
          );
        } else {
          await _call(call, operation);
        }
      }
    } on _Unanswered catch (lost) {
      final (:still, :unread) = await _readBack(id, {id}, _one(plan.differing));
      if (still.isEmpty) return;
      final shown = unread == null
          ? 'reads of bd for $within after the write of $id still differ in '
                '${still.join(', ')}'
          : 'the store could not be read after the write of $id: $unread';
      throw _unanswered('${lost.why}; $shown', instance: _beadUrl(id));
    }
    // A retry that found everything held has no call, and is still confirmed.
    if (retried || plan.calls.isNotEmpty) {
      await _confirm(id, {id}, _one(plan.differing));
    }
  }

  /// A write bd gave no usable answer to that the store does not show.
  static _Failed _unanswered(String detail, {String? instance}) => _Failed(
    AuthorityProblem(
      'revision-mismatch',
      title: bdUnansweredTitle,
      detail: detail,
      instance: instance,
    ),
    runsAgain: true,
  );

  /// Writes [text] to a file of its own, in a new directory under the system
  /// temporary directory that only this process's user can read, and runs
  /// [body] with [bdMetadataFileArgument] completed by the file's absolute
  /// path; deletes the directory once [body] returns or throws.
  ///
  /// A file that cannot be written fails the write before bd runs, with the
  /// failure [unwritten] makes of why. A directory that cannot be deleted
  /// is left, so the receipt carries bd's own outcome.
  @effect
  static Future<T> _withMetadataFile<T>(
    String text,
    Future<T> Function(String argument) body,
    _Failed Function(String why) unwritten,
  ) async {
    Directory? directory;
    try {
      final File file;
      try {
        directory = await Directory.systemTemp.createTemp('bdp-bd-metadata-');
        file = File('${directory.path}${Platform.pathSeparator}metadata.json');
        await file.writeAsString(text, flush: true);
      } on FileSystemException catch (error) {
        throw unwritten('the metadata file could not be written: $error');
      }
      return await body('$bdMetadataFileArgument${file.absolute.path}');
    } finally {
      try {
        await directory?.delete(recursive: true);
      } on FileSystemException {
        // The write's receipt says what bd did, not what the cleanup did.
      }
    }
  }

  @effect
  Future<String> _create(CreateBead operation, String key) async {
    if (operation.type != beadType) {
      throw _Failed(
        typeRegistry[operation.type] == null
            ? AuthorityProblem(
                'type-not-installed',
                title: bdTypeTitle,
                pointer: '${operation.pointer}/type',
              )
            : AuthorityProblem(
                'validation-failed',
                title: bdLinkTypeTitle,
                pointer: '${operation.pointer}/type',
                diagnostics: [
                  {'message': '${operation.type} describes links'},
                ],
              ),
      );
    }
    if (operation.properties['issue_type'] == 'gate') {
      return _createGate(operation);
    }
    final BdCreatePlan plan;
    try {
      plan = planBdCreate(
        operation,
        key,
        beads: address.beads,
        served: _served,
      );
    } on BdWriteRefused catch (refusal) {
      throw _Failed(refusal.problem);
    }
    final String id;
    if (_underRef(operation, plan.ref) case final found?) {
      id = found;
    } else {
      final asked = plan.id;
      if (asked != null) _refuseTaken(operation, asked, plan.ref);
      BdOutput? output;
      String? lost;
      try {
        output = await _ran(plan.create);
      } on _Unanswered catch (unanswered) {
        lost = unanswered.why;
      }
      if (output == null) {
        id = await _lookFor(
          () => _underRef(operation, plan.ref),
          lost: lost!,
          call: 'create',
          bead: 'bead',
          under: 'external ref ${plan.ref}',
        );
      } else {
        if (output.exitCode != 0) {
          final refusal = _refusal(output, operation);
          if (asked == null) throw refusal;
          return _madeByAnother(operation, plan, asked, refusal);
        }
        final created = _createdId(output);
        if (created == null) {
          throw _Failed(
            AuthorityProblem(
              'revision-mismatch',
              title: bdNoIdTitle,
              detail:
                  'bd create under external ref ${plan.ref} printed no id; '
                  'a retry under the same key finds the bead by that ref',
            ),
            runsAgain: true,
          );
        }
        id = created;
      }
    }
    final served = _served[id];
    final merge = <String, Object?>{
      for (final MapEntry(key: entry, :value) in plan.metadata.entries)
        if (served == null ||
            plan.differing(served).contains('metadata.$entry'))
          entry: value,
    };
    if (merge.isNotEmpty) {
      String? lost;
      final output = await _withMetadataFile(jsonEncode(merge), (
        argument,
      ) async {
        try {
          return await _bd.run(['update', argument, '--json', '--', id]);
        } on BdFailure catch (failure) {
          if (!failure.mayHaveRun) {
            throw _mergeFailed(id, plan.ref, failure.message);
          }
          lost = failure.message;
          return null;
        }
      }, (why) => _mergeFailed(id, plan.ref, why));
      if (output == null) {
        await _judgeMerge(id, plan, lost!);
        return id;
      }
      if (output.exitCode != 0) {
        throw _mergeFailed(id, plan.ref, bdExplain(output));
      }
    }
    await _confirm(id, {id}, _one(plan.differing));
    return id;
  }

  /// Judges the create of [id] whose merge bd gave no usable answer to, for
  /// [lost], by the create's read-back. The create is known to stand, so a
  /// store that does not show the merged metadata, or cannot be read, fails
  /// it as stood; one that differs in other fields alone fails it as any
  /// read-back does.
  @effect
  Future<void> _judgeMerge(String id, BdCreatePlan plan, String lost) async {
    final (:still, :unread) = await _readBack(id, {id}, _one(plan.differing));
    if (still.isEmpty) return;
    if (unread != null) {
      throw _mergeFailed(
        id,
        plan.ref,
        '$lost; the store could not be read after it: $unread',
      );
    }
    final unmerged = still.any(
      (field) => field.startsWith('metadata.') || field == _theBead,
    );
    if (unmerged) {
      throw _mergeFailed(
        id,
        plan.ref,
        '$lost; reads of bd for $within after it still differ in '
        '${still.join(', ')}',
      );
    }
    throw _unconfirmed(id, still);
  }

  /// The one served bead under the external ref [ref], or null when none is;
  /// fails [operation] when more than one is.
  String? _underRef(CreateBead operation, String ref) => _onlyOne(
    operation,
    [
      for (final MapEntry(key: id, value: properties) in _served.entries)
        if (properties['external_ref'] == ref) id,
    ],
    title: bdRefTakenTitle,
    under: 'external ref $ref',
  );

  /// The one served gate under the `await_id` [key], or null when none is;
  /// fails [operation] when more than one is.
  String? _underKey(CreateBead operation, String key) => _onlyOne(
    operation,
    [
      for (final MapEntry(key: id, value: properties) in _served.entries)
        if (properties['issue_type'] == 'gate' && properties['await_id'] == key)
          id,
    ],
    title: bdGateTakenTitle,
    under: 'await_id $key',
  );

  static String? _onlyOne(
    CreateBead operation,
    List<String> found, {
    required String title,
    required String under,
  }) {
    if (found.length > 1) {
      throw _Failed(
        AuthorityProblem(
          'identity-taken',
          title: title,
          detail: 'bd holds ${found.join(', ')} under $under',
          pointer: '${operation.pointer}/properties',
        ),
      );
    }
    return found.firstOrNull;
  }

  /// What follows a [call] that bd gave no usable answer to, for [lost]: one
  /// whole read, and in it the [find] of the [bead] it would have made
  /// [under] its ref or key. Fails, to run again, when there is none or no
  /// read.
  @effect
  Future<String> _lookFor(
    String? Function() find, {
    required String lost,
    required String call,
    required String bead,
    required String under,
  }) async {
    final why = await _readAfterCall();
    if (why == null) {
      if (find() case final made?) return made;
    }
    throw _unanswered(
      why == null
          ? '$lost; the read after it serves no $bead under $under'
          : '$lost; the store could not be read after the $call under $under: '
                '$why',
    );
  }

  /// Fails [operation] when the create under [ref] may not ask bd for [id]:
  /// its bead has left a read, or a read serves it, which the look-up by
  /// [ref] found to be under another external ref.
  @effect
  void _refuseTaken(CreateBead operation, String id, String ref) {
    if (_withheld.contains(id)) {
      throw _Failed(
        AuthorityProblem(
          'identity-taken',
          title: bdIdLeftTitle,
          detail:
              'the bead of id $id has left the store, and a Scope never '
              'reuses an identity',
          pointer: '${operation.pointer}/id',
        ),
      );
    }
    if (_served[id] case final bead?) throw _idTaken(operation, id, bead, ref);
  }

  /// What a create under [ref] fails with when [bead], held under [id], is
  /// not under that ref.
  static _Failed _idTaken(
    CreateBead operation,
    String id,
    JsonMap bead,
    String ref,
  ) {
    final held = switch (bead['external_ref']) {
      final String other when other.isNotEmpty => 'external ref $other',
      _ => 'no external ref',
    };
    return _Failed(
      AuthorityProblem(
        'identity-taken',
        title: bdIdTakenTitle,
        detail:
            'bd holds $id under $held, and the create of $id is under '
            'external ref $ref',
        pointer: '${operation.pointer}/id',
      ),
    );
  }

  /// What follows bd's [refusal] of the create of [id]: one whole read, never
  /// bd's words, says whether another writer made that bead under the
  /// create's external ref since the read before it.
  ///
  /// Answers [id] when it did, writing nothing to the bead and comparing
  /// nothing but the blockers the create named. Throws [refusal] when the
  /// read cannot be taken or serves no bead of [id].
  @effect
  Future<String> _madeByAnother(
    CreateBead operation,
    BdCreatePlan plan,
    String id,
    _Failed refusal,
  ) async {
    if (await _readAfterCall() != null) throw refusal;
    final bead = _served[id];
    if (bead == null) throw refusal;
    if (bead['external_ref'] != plan.ref) {
      throw _idTaken(operation, id, bead, plan.ref);
    }
    final missing = plan.unblocked(bead);
    if (missing.isNotEmpty) {
      throw _Failed(
        AuthorityProblem(
          'revision-mismatch',
          title: bdUnconfirmedTitle,
          detail:
              'another writer made $id under external ref ${plan.ref}, and it '
              'does not hold ${missing.join(', ')}',
          instance: _beadUrl(id),
        ),
      );
    }
    return id;
  }

  /// Creates the gate [operation] asks for, or finds the one bd already
  /// holds under its key, whatever its status; answers its bd id.
  @effect
  Future<String> _createGate(CreateBead operation) async {
    final BdGateCreatePlan plan;
    try {
      plan = planBdGateCreate(operation);
    } on BdWriteRefused catch (refusal) {
      throw _Failed(refusal.problem);
    }
    final found = _underKey(operation, plan.key);
    if (!_served.containsKey(plan.blocks)) {
      throw _Failed(
        AuthorityProblem(
          'resource-not-found',
          title: bdNoResourceTitle,
          detail: 'bd serves no bead ${plan.blocks} for the gate to block',
          pointer: '${operation.pointer}/properties/blocks',
        ),
      );
    }
    final String id;
    if (found != null) {
      id = found;
    } else {
      BdOutput? output;
      String? lost;
      try {
        output = await _call(plan.create, operation);
      } on _Unanswered catch (unanswered) {
        lost = unanswered.why;
      }
      if (output == null) {
        id = await _lookFor(
          () => _underKey(operation, plan.key),
          lost: lost!,
          call: 'gate create',
          bead: 'gate',
          under: 'await_id ${plan.key}',
        );
      } else {
        final created = _createdId(output);
        if (created == null) {
          throw _Failed(
            AuthorityProblem(
              'revision-mismatch',
              title: bdNoIdTitle,
              detail:
                  'bd gate create under await_id ${plan.key} printed no id; a '
                  'retry under the same key finds the gate by that key',
            ),
            runsAgain: true,
          );
        }
        id = created;
      }
    }
    await _confirm(id, {id, plan.blocks}, plan.differing);
    return id;
  }

  _Failed _mergeFailed(String id, String ref, String why) => _Failed(
    AuthorityProblem(
      'revision-mismatch',
      title: bdStoodTitle,
      detail:
          'the create of $id under external ref $ref stood and the merge of '
          'its metadata did not: $why',
      instance: _beadUrl(id),
    ),
    runsAgain: true,
  );

  static String? _createdId(BdOutput output) {
    final Object? json;
    try {
      json = jsonDecode(output.stdout);
    } on FormatException {
      return null;
    }
    return switch (json) {
      {'id': final String id} when id.isNotEmpty => id,
      [{'id': final String id}] when id.isNotEmpty => id,
      _ => null,
    };
  }

  /// Runs [call], failing [operation] with bd's own explanation when bd
  /// refuses it.
  @effect
  Future<BdOutput> _call(List<String> call, Operation operation) async {
    final output = await _ran(call);
    if (output.exitCode != 0) throw _refusal(output, operation);
    return output;
  }

  /// What bd printed for [call], whatever it exited with. Fails, to run
  /// again, when bd could not be started, and throws [_Unanswered] when bd may
  /// have run and gave no usable answer.
  @effect
  Future<BdOutput> _ran(List<String> call) async {
    try {
      return await _bd.run(call);
    } on BdFailure catch (failure) {
      if (failure.mayHaveRun) throw _Unanswered(failure.message);
      throw _Failed(
        AuthorityProblem(
          'revision-mismatch',
          title: bdUnrunTitle,
          detail: failure.message,
        ),
        runsAgain: true,
      );
    }
  }

  /// What [operation] fails with when bd refused its call, printing [output].
  static _Failed _refusal(BdOutput output, Operation operation) {
    final explained = bdExplain(output);
    return _Failed(
      AuthorityProblem(
        'validation-failed',
        title: bdRejectedTitle,
        detail: explained,
        pointer: operation.pointer.isEmpty ? null : operation.pointer,
        diagnostics: [
          {'message': explained},
        ],
      ),
    );
  }

  /// What differs when the bead itself is not served.
  static const _theBead = 'the bead itself';

  /// [differing] over the bead it confirms alone.
  static BdServedDiffering _one(BdDiffering differing) =>
      (id, served) => switch (served[id]) {
        null => const [_theBead],
        final bead => differing(bead),
      };

  /// [_readBack], failing the write of the bead [id] as unconfirmed when a
  /// field still differs.
  @effect
  Future<void> _confirm(
    String id,
    Set<String> reads,
    BdServedDiffering differing,
  ) async {
    final (:still, unread: _) = await _readBack(id, reads, differing);
    if (still.isNotEmpty) throw _unconfirmed(id, still);
  }

  _Failed _unconfirmed(String id, List<String> still) => _Failed(
    AuthorityProblem(
      'revision-mismatch',
      title: bdUnconfirmedTitle,
      detail:
          'reads of bd for $within after the write of $id still '
          'differ in ${still.join(', ')}',
      instance: _beadUrl(id),
    ),
  );

  /// Reads the beads [reads] every [confirmInterval] until the store holds
  /// every field [differing] checks of the write of the bead [id], or [within]
  /// elapses. Answers the fields that still differ, empty once the store holds
  /// them all, and why the last read could not be taken, or null when it was.
  @effect
  Future<({List<String> still, String? unread})> _readBack(
    String id,
    Set<String> reads,
    BdServedDiffering differing,
  ) async {
    final elapsed = Stopwatch()..start();
    while (true) {
      await _readBeads(reads);
      final still = _unavailable == null
          ? differing(id, _served)
          : const [_theBead];
      if (still.isEmpty) return (still: still, unread: null);
      if (elapsed.elapsed >= within || _closed) {
        return (
          still: still,
          unread: _closed ? 'the authority is closed' : _unavailable,
        );
      }
      await Future<void>.delayed(confirmInterval);
    }
  }

  static AuthorityProblem _unserved(String? pointer) => AuthorityProblem(
    'forbidden',
    title: bdUnservedTitle,
    detail: 'a bd store is written by create-bead and update-bead-properties',
    pointer: pointer,
  );
}

/// One served Link's Type, source and target.
typedef _Link = ({String type, String source, String target});

/// One record of bd's events journal: its position and its timestamp.
typedef _Record = ({int seq, String ts});

/// An admitted operation that failed: its receipt carries [problem].
/// [runsAgain] marks a failure a retry under the same key runs again, and
/// [first] holds, for such a failure of an update, the bead's properties its
/// first run was planned over.
final class _Failed implements Exception {
  const _Failed(this.problem, {this.runsAgain = false, this.first});

  final AuthorityProblem problem;
  final bool runsAgain;
  final JsonMap? first;
}

/// A write call that may have run and gave no usable answer, [why] the
/// `BdFailure`'s message. Every write catches it and asks the store.
final class _Unanswered implements Exception {
  const _Unanswered(this.why);

  final String why;
}

/// A receipt bound to its principal and key, with, for a failed update that
/// runs again, the properties its first run was planned over.
final class _Retained {
  const _Retained({
    required this.token,
    required this.principal,
    required this.fingerprint,
    required this.status,
    required this.expiresAt,
    required this.receipt,
    required this.runsAgain,
    required this.first,
  });

  final String token;
  final String principal;
  final String fingerprint;
  final String status;
  final DateTime expiresAt;
  final JsonMap receipt;
  final bool runsAgain;
  final JsonMap? first;
}

/// The projection's clock: the instant a read returned while that read is
/// applied, and the time otherwise.
final class _ReadClock {
  _ReadClock(this._now);

  final DateTime Function() _now;
  DateTime? _pinned;

  DateTime now() => _now().toUtc();

  DateTime call() => _pinned ?? _now();

  /// Runs [apply] with the clock answering [instant].
  T at<T>(DateTime instant, T Function() apply) {
    _pinned = instant;
    try {
      return apply();
    } finally {
      _pinned = null;
    }
  }
}
