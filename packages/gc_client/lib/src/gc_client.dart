import 'exceptions.dart';
import 'model.dart';

/// A Gas City store and its mail, behind one seam: every store read, store
/// write and mail a deterministic seat makes goes through one of these
/// members.
///
/// A member completes with its answer, or fails with a
/// [GcTransportException] when the store could not be reached or answered
/// with something unreadable (transient: the same call may succeed later),
/// or with a [GcRefusal] when the store answered and refused (hard: the same
/// call will be refused again). The one exception is [sling], which
/// completes with gc's exit status whatever gc did, since gc has already told
/// the caller.
abstract interface class GcClient {
  /// The bead [id].
  Future<Bead> showBead(String id);

  /// Sets each key of [metadata] on bead [id] to its value, in the order of
  /// [metadata].
  ///
  /// Throws an [ArgumentError], before anything is written, when [metadata]
  /// is empty or one of its keys is empty or holds a `=`.
  Future<void> updateMetadata(String id, Map<String, String> metadata);

  /// Patches bead [id] in one `gc bd update`: merges [metadata] into its
  /// metadata one top-level key at a time, keeping every key [metadata] does
  /// not name and holding an object or a list as that object, sets its
  /// acceptance criteria to [acceptance] when that is not null, adds
  /// [addLabels] and removes [removeLabels].
  ///
  /// A value may be any JSON value but null. Throws an [ArgumentError],
  /// before anything is written, when the patch changes nothing,
  /// [acceptance] is empty, a key is
  /// empty, a value is null or not JSON, the metadata's JSON text is too
  /// large to pass to gc, a label is empty or holds a comma, a double quote
  /// or a line break, or one label is both added and removed.
  Future<void> patchBead(
    String id, {
    Map<String, Object?> metadata = const {},
    Set<String> addLabels = const {},
    Set<String> removeLabels = const {},
    String? acceptance,
  });

  /// Creates a bead in one `gc bd create` and completes with its id: [title],
  /// [type] and [priority], with [description], [acceptance], [metadata]
  /// (any JSON value but null, an object held as itself), [labels] and
  /// [externalRef] when given, and a `blocks` dependency on each bead of
  /// [dependsOn], so the new bead waits on each of them.
  ///
  /// Throws an [ArgumentError], before anything is written, when [title] or
  /// [type] is empty or [title] is not one line, [priority] is not 0 to 4, a
  /// text is given empty, the metadata or a label breaks a rule [patchBead]
  /// holds, or an id of [dependsOn] is empty or holds a comma or space.
  Future<String> createBead({
    required String title,
    String type = 'task',
    int priority = 2,
    String? description,
    String? acceptance,
    Map<String, Object?> metadata = const {},
    Set<String> labels = const {},
    String? externalRef,
    List<String> dependsOn = const [],
  });

  /// Appends [text] to the notes of bead [id].
  Future<void> appendNotes(String id, String text);

  /// Closes bead [id] with [outcome]: it sets `gc.outcome`, and for a
  /// [Failed] outcome `gc.failure_class` and `gc.failure_reason`, the reason
  /// on one line (each newline a space) of at most 400 characters.
  Future<void> closeBead(String id, Outcome outcome);

  /// Hands claimed bead [id] back: restores its [status] and clears its
  /// assignee, overriding the live claim.
  Future<void> release(String id, {required String status});

  /// The convoy [convoyId] and its children.
  Future<Convoy> convoyStatus(String convoyId);

  /// Mails [subject] and [body] to [to].
  Future<void> mail(String to, String subject, String body);

  /// Claims one routed work item for the calling session, or reports that
  /// there is none. With [drainAck], a drain is acknowledged as well.
  Future<HookClaim> claimHook({bool drainAck = false});

  /// Every bead, open or closed, whose `gc.root_bead_id` is [rootId]: the
  /// steps of one workflow, without the root itself, read the same way
  /// whether the city keeps its run beads in one store or in two.
  ///
  /// A bead in a loop's second or later iteration tracks its iteration's
  /// scope bead rather than the root, so only `gc ready` reaches it, and
  /// such a bead can be missed: a deferred one always, since `gc ready`
  /// cannot select deferred, and a blocked one on a city that keeps run
  /// beads in one store, where gc 1.5.1's `gc ready --status blocked` lists
  /// none. The reads run one after another, so such a bead that moves back
  /// between two of them, as a [release] to open or a reopen does, can be in
  /// none of them.
  ///
  /// Each listed bead is its `gc bd show` row, whichever read reached it:
  /// it carries the `started_at`, `closed_at`, labels, notes and dependency
  /// rows gc prints for it.
  ///
  /// A read that fails, or answers with anything but its rows, fails the
  /// call: the list is never empty because a read went unanswered. The call
  /// also fails when `gc bd show` fails, prints no row for a bead the run
  /// holds, or prints a closed bead without its `closed_at`, naming those
  /// beads, so a bead is never listed undated.
  Future<List<Bead>> listByRoot(String rootId);

  /// At most [limit] beads that match [query].
  Future<List<Bead>> searchBeads(String query, {required int limit});

  /// Runs `gc sling` with [args] and completes with gc's exit status: gc
  /// reads the caller's stdin and writes to the caller's stdout and stderr,
  /// as the shell's `exec` hands them over, so the caller sees what gc
  /// slung, or why it did not, as gc prints it.
  ///
  /// Fails with a [GcTransportException] only when gc cannot start.
  Future<int> sling(List<String> args);
}
