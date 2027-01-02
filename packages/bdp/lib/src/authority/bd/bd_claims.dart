/// What the bd authority asks and answers about the leases of claims.
///
/// A claim in bd carries a lease its holder must move forward. The lease is
/// the store's own bookkeeping: it is no property of a bead and no read
/// serves it, so what is asked about it is no BDP operation, and its answers
/// are the types here.
library;

import 'package:meta/meta.dart';

/// What `BdScopeAuthority.renewClaim` answers: [BdClaimRenewed],
/// [BdClaimLost] or [BdClaimRenewalFailed].
@immutable
sealed class BdClaimRenewal {
  const BdClaimRenewal();
}

/// bd moved the lease of the actor's claim forward. Nothing a read serves
/// has changed.
final class BdClaimRenewed extends BdClaimRenewal {
  /// The claim stands.
  const BdClaimRenewed();
}

/// bd refused the renewal, and the store read whole after it shows that the
/// actor does not hold the bead in progress, or no such bead.
final class BdClaimLost extends BdClaimRenewal {
  /// The claim is gone; bd refused its renewal with [message].
  const BdClaimLost(this.message);

  /// bd's own text.
  final String message;
}

/// The claim was not renewed, and nothing shows that it is lost: bd did not
/// run, bd refused while the store still shows the actor holding the bead,
/// or the store could not be read after the refusal.
final class BdClaimRenewalFailed extends BdClaimRenewal {
  /// The renewal failed because of [message].
  const BdClaimRenewalFailed(this.message);

  /// Why.
  final String message;
}

/// One claim bd took back: the `id` of its bead, now open and assigned to
/// nobody, and the `previousOwner` who held it.
typedef BdLapsedClaim = ({String id, String previousOwner});

/// What `BdScopeAuthority.reclaimLapsed` answers: [BdReclaimed] or
/// [BdReclaimFailed].
@immutable
sealed class BdReclaim {
  const BdReclaim();
}

/// bd took back [claims], which is empty when it found none to take back.
final class BdReclaimed extends BdReclaim {
  /// bd took back [claims]; [unread] says why the store could not be read
  /// after it.
  const BdReclaimed(this.claims, {this.unread});

  /// Every claim bd took back.
  final List<BdLapsedClaim> claims;

  /// Why the whole read after the take-back could not be taken, and null
  /// unless it could not. The [claims] are gone from the store all the same.
  final String? unread;
}

/// bd did not run, refused, or printed an answer that cannot be read. A call
/// that waited for its turn longer than its `startWithin` does not run bd, and
/// took nothing back.
///
/// Otherwise it does not say that nothing was taken back: a bd killed as it
/// ran may have done its work. The authority's next whole read serves
/// whatever bd did, and a repeated call takes back only what is still held and
/// lapsed.
final class BdReclaimFailed extends BdReclaim {
  /// The take-back failed because of [message].
  const BdReclaimFailed(this.message);

  /// Why.
  final String message;
}

/// The call that renews the claim of the bead [id]: `bd heartbeat`, the id
/// after `--`, so one that begins with a dash is never read as a flag.
List<String> bdHeartbeatArguments(String id) => [
  'heartbeat',
  '--json',
  '--',
  id,
];

/// What a holder's name may not hold: bd reads its `--assignee` flag as a
/// row of comma-separated values, and no argument holds NUL.
final _unreadableHolder = RegExp(r'[,"\r\n\u0000]');

/// The call that takes back every claim of [holders] whose lease lapsed at
/// least [grace] ago: `bd reclaim`, the grace in whole seconds, rounded up so
/// that no claim is taken back sooner than asked, and one `--assignee` for
/// each holder.
///
/// Throws an [ArgumentError] for a negative [grace], for no [holders], for a
/// blank one and for one holding a comma, a double quote, a line break or
/// NUL. `--any-replica` is never among the arguments: it lifts bd's guard on
/// a lease another replica granted, whose holder may well be alive there.
List<String> bdReclaimArguments({
  required Duration grace,
  required Set<String> holders,
}) {
  if (grace.isNegative) {
    throw ArgumentError.value(grace, 'grace', 'is negative');
  }
  if (holders.isEmpty) {
    throw ArgumentError.value(
      holders,
      'holders',
      "names nobody, and bd would take back everybody's claims",
    );
  }
  for (final holder in holders) {
    if (holder.trim().isEmpty || holder.contains(_unreadableHolder)) {
      throw ArgumentError.value(
        holder,
        'holders',
        'is blank or holds a comma, a double quote, a line break or NUL: bd '
            'would read it as another name or as several, or take back '
            "everybody's claims",
      );
    }
  }
  final seconds =
      (grace.inMicroseconds + Duration.microsecondsPerSecond - 1) ~/
      Duration.microsecondsPerSecond;
  return [
    'reclaim',
    '--older-than=${seconds}s',
    for (final holder in holders) '--assignee=$holder',
    '--json',
  ];
}

/// The claims bd took back, from the JSON `bd reclaim --json` [printed],
/// already decoded; none when its `reclaimed` is null or empty.
///
/// Throws a [FormatException] saying what is wrong when [printed] is no
/// object, has no `reclaimed`, or has one that is neither null nor a list of
/// entries that each hold a text `id` and a text `previous_owner`.
List<BdLapsedClaim> bdReclaimedOf(Object? printed) {
  if (printed is! Map<String, Object?>) {
    throw const FormatException('bd reclaim printed no JSON object');
  }
  if (!printed.containsKey('reclaimed')) {
    throw const FormatException('bd reclaim printed no reclaimed');
  }
  final reclaimed = printed['reclaimed'];
  if (reclaimed == null) return const [];
  if (reclaimed is! List<Object?>) {
    throw const FormatException(
      'bd reclaim printed a reclaimed that is no list',
    );
  }
  return List.unmodifiable([
    for (final entry in reclaimed)
      if (entry case {
        'id': final String id,
        'previous_owner': final String previousOwner,
      })
        (id: id, previousOwner: previousOwner)
      else
        throw const FormatException(
          'bd reclaim printed a reclaimed entry without a text id and a text '
          'previous_owner',
        ),
  ]);
}
