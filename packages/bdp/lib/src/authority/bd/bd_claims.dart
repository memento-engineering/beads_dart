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

/// bd did not run, refused, or printed an answer that cannot be read.
///
/// It does not say that nothing was taken back: a bd killed as it ran may
/// have done its work. The authority's next whole read serves whatever bd
/// did, and a repeated call takes back only what is still held and lapsed.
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
