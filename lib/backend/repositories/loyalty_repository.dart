import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:uuid/uuid.dart';
import 'package:orderacoffee/core/errors/failures.dart';

class LoyaltyRepository {
  LoyaltyRepository({FirebaseFirestore? firestore, Uuid? uuid})
      : _firestore = firestore,
        _uuid = uuid ?? const Uuid();

  final FirebaseFirestore? _firestore;
  final Uuid _uuid;

  FirebaseFirestore get firestore => _firestore ?? FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _usersCol =>
      firestore.collection('users');

  /// L1: Earn stamp (increments stamps count by 1)
  Future<void> earnStamp(String uid) async {
    try {
      await _usersCol.doc(uid).update({
        'stamps': FieldValue.increment(1),
      });
    } catch (e) {
      throw ValidationFailure('Failed to earn stamp: $e');
    }
  }

  /// Retracts earned stamp(s) when a credited order is cancelled, clamped to >= 0.
  Future<void> retractStamp(String uid, {int count = 1}) async {
    if (count <= 0 || uid.isEmpty) return;
    final userRef = _usersCol.doc(uid);
    try {
      await firestore.runTransaction<void>((transaction) async {
        final snapshot = await transaction.get(userRef);
        if (!snapshot.exists) return;
        final current = (snapshot.data()?['stamps'] as num?)?.toInt() ?? 0;
        final next = (current - count).clamp(0, 1 << 30);
        transaction.update(userRef, {'stamps': next});
      });
    } catch (e) {
      throw ValidationFailure('Failed to retract stamp: $e');
    }
  }

  /// Refunds previously deducted stamps if checkout fails after redemption.
  Future<void> refundStamps(String uid, {int count = 8}) async {
    if (count <= 0) return;
    try {
      await _usersCol.doc(uid).update({
        'stamps': FieldValue.increment(count),
      });
    } catch (e) {
      throw ValidationFailure('Failed to refund stamps: $e');
    }
  }

  /// L2: Redeem stamps for free drink (atomic: requires >= 8 stamps, deducts 8, returns reward code)
  Future<String> redeemStamps(String uid) async {
    final userRef = _usersCol.doc(uid);

    try {
      final outcome =
          await firestore.runTransaction<({String? code, AppException? error})>(
        (transaction) async {
          final snapshot = await transaction.get(userRef);
          if (!snapshot.exists) {
            return (
              code: null,
              error: const NotFoundFailure('User profile not found'),
            );
          }

          final currentStamps =
              (snapshot.data()?['stamps'] as num?)?.toInt() ?? 0;
          if (currentStamps < 8) {
            return (
              code: null,
              error: ValidationFailure(
                'Insufficient stamps for reward. Current: $currentStamps, required: 8',
              ),
            );
          }

          transaction.update(userRef, {
            'stamps': currentStamps - 8,
          });

          final rewardCode =
              'REWARD-${_uuid.v4().substring(0, 8).toUpperCase()}';
          return (code: rewardCode, error: null);
        },
      );

      if (outcome.error != null) {
        throw outcome.error!;
      }
      return outcome.code!;
    } on AppException {
      rethrow;
    } catch (e) {
      final unwrapped = unwrapBoxedError(e);
      if (unwrapped is AppException) throw unwrapped;
      throw ValidationFailure(formatErrorMessage(unwrapped));
    }
  }

  /// L3: Watch user's stamp count (live stream)
  Stream<int> watchStamps(String uid) {
    return _usersCol.doc(uid).snapshots().map((doc) {
      if (!doc.exists) return 0;
      return (doc.data()?['stamps'] as num?)?.toInt() ?? 0;
    });
  }
}
