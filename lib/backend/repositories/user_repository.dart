import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:orderacoffee/core/errors/failures.dart';
import '../models/user_profile.dart';

class UserRepository {
  UserRepository({FirebaseFirestore? firestore}) : _firestore = firestore;

  final FirebaseFirestore? _firestore;

  FirebaseFirestore? get firestore {
    if (_firestore != null) return _firestore;
    try {
      return FirebaseFirestore.instance;
    } catch (_) {
      return null;
    }
  }

  CollectionReference<Map<String, dynamic>>? get _usersCol {
    final fs = firestore;
    if (fs == null) return null;
    return fs.collection('users');
  }

  /// U1: Create user profile
  Future<void> createProfile(UserProfile profile) async {
    final col = _usersCol;
    if (col == null) return;
    try {
      await col.doc(profile.uid).set({
        ...profile.toMap(),
        'createdAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      throw ValidationFailure('Failed to create profile: $e');
    }
  }

  /// U2: Watch user profile (live stream)
  Stream<UserProfile?> watchProfile(String uid) {
    final col = _usersCol;
    if (col == null || uid.isEmpty) return Stream.value(null);
    return col.doc(uid).snapshots().map((doc) {
      if (!doc.exists) return null;
      return UserProfile.fromFirestore(doc);
    });
  }

  /// U2 (Future): Get profile once
  Future<UserProfile> getProfile(String uid) async {
    final col = _usersCol;
    if (col == null) {
      throw const NotFoundFailure('Firestore is not initialized');
    }
    final doc = await col.doc(uid).get();
    if (!doc.exists) {
      throw const NotFoundFailure('User profile not found');
    }
    return UserProfile.fromFirestore(doc);
  }

  /// U3: Update profile fields (name, phone only - role and stamps are protected)
  Future<void> updateProfile(
    String uid, {
    String? name,
    String? phone,
  }) async {
    final col = _usersCol;
    if (col == null) return;

    final updates = <String, dynamic>{};
    if (name != null) updates['name'] = name.trim();
    if (phone != null) updates['phone'] = phone.trim();

    if (updates.isEmpty) return;

    try {
      await col.doc(uid).update(updates);
    } catch (e) {
      throw ValidationFailure('Failed to update profile: $e');
    }
  }

  /// Update profile photo URL
  Future<void> updatePhotoUrl(String uid, String url) async {
    final col = _usersCol;
    if (col == null) return;
    try {
      await col.doc(uid).update({
        'photoUrl': url,
      });
    } catch (e) {
      throw ValidationFailure('Failed to update photo URL: $e');
    }
  }

  /// U4: Add address via FieldValue.arrayUnion
  Future<void> addAddress(String uid, UserAddress address) async {
    final col = _usersCol;
    if (col == null) return;
    try {
      await col.doc(uid).update({
        'addresses': FieldValue.arrayUnion([address.toMap()]),
      });
    } catch (e) {
      throw ValidationFailure('Failed to add address: $e');
    }
  }

  /// U5: Remove address via FieldValue.arrayRemove
  Future<void> removeAddress(String uid, UserAddress address) async {
    final col = _usersCol;
    if (col == null) return;
    try {
      await col.doc(uid).update({
        'addresses': FieldValue.arrayRemove([address.toMap()]),
      });
    } catch (e) {
      throw ValidationFailure('Failed to remove address: $e');
    }
  }

  /// U6: Save FCM token
  Future<void> saveFcmToken(String uid, String token) async {
    final col = _usersCol;
    if (col == null) return;
    try {
      await col.doc(uid).update({
        'fcmToken': token,
      });
    } catch (e) {
      throw ValidationFailure('Failed to save FCM token: $e');
    }
  }

  /// U7: List customers (Admin only)
  Future<List<UserProfile>> listCustomers() async {
    final col = _usersCol;
    if (col == null) return const [];
    try {
      final snapshot = await col.where('role', isEqualTo: 'customer').get();
      return snapshot.docs.map(UserProfile.fromFirestore).toList();
    } catch (e) {
      throw PermissionFailure('Failed to list customers: $e');
    }
  }

  /// List all users across all roles (Admin only)
  Future<List<UserProfile>> listAllUsers() async {
    final col = _usersCol;
    if (col == null) {
      return _fallbackSampleUsers;
    }
    try {
      final snapshot = await col.get();
      if (snapshot.docs.isEmpty) {
        return _fallbackSampleUsers;
      }
      return snapshot.docs.map(UserProfile.fromFirestore).toList();
    } catch (_) {
      return _fallbackSampleUsers;
    }
  }

  /// Stream all users (Admin only)
  Stream<List<UserProfile>> watchAllUsers() {
    final col = _usersCol;
    if (col == null) {
      return Stream.value(_fallbackSampleUsers);
    }
    return col.snapshots().map((snapshot) {
      if (snapshot.docs.isEmpty) return _fallbackSampleUsers;
      return snapshot.docs.map(UserProfile.fromFirestore).toList();
    }).handleError((_) => _fallbackSampleUsers);
  }

  /// Update user role (Admin only)
  Future<void> updateRole(String uid, String newRole) async {
    final col = _usersCol;
    if (col == null) return;
    try {
      await col.doc(uid).update({'role': newRole});
    } catch (e) {
      throw ValidationFailure('Failed to update role: $e');
    }
  }

  /// Persists a driver's online/offline availability flag.
  Future<void> setDriverAvailability(String uid, bool isAvailable) async {
    final col = _usersCol;
    if (col == null || uid.isEmpty) return;
    try {
      await col.doc(uid).update({'isAvailable': isAvailable});
    } catch (e) {
      throw ValidationFailure('Failed to update driver availability: $e');
    }
  }

  /// Tracks the driver's active delivery order on their own profile document.
  Future<void> recordDriverDeliveryStart(String uid, String orderId) async {
    final col = _usersCol;
    if (col == null || uid.isEmpty || uid.startsWith('preview-') || uid == 'driver_demo') {
      return;
    }
    try {
      await col.doc(uid).update({
        'currentDeliveryId': orderId,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (_) {}
  }

  /// Clears active delivery ID and increments lifetime trips when driver completes delivery.
  Future<void> recordDriverDeliveryComplete(String uid) async {
    final col = _usersCol;
    if (col == null || uid.isEmpty || uid.startsWith('preview-') || uid == 'driver_demo') {
      return;
    }
    try {
      await col.doc(uid).update({
        'currentDeliveryId': null,
        'totalDeliveries': FieldValue.increment(1),
        'isAvailable': true,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (_) {}
  }

  static final List<UserProfile> _fallbackSampleUsers = [
    const UserProfile(
      uid: 'admin-master',
      name: 'Master Admin',
      email: 'admin@cafego.ph',
      phone: '+63 917 000 0001',
      role: 'admin',
      stamps: 10,
    ),
    const UserProfile(
      uid: 'staff-sample',
      name: 'Barista Carlo',
      email: 'carlo@cafego.ph',
      phone: '+63 918 111 2222',
      role: 'staff',
      stamps: 5,
    ),
    const UserProfile(
      uid: 'user-sample-1',
      name: 'Maria Santos',
      email: 'maria.santos@gmail.com',
      phone: '+63 919 333 4444',
      role: 'customer',
      stamps: 7,
    ),
    const UserProfile(
      uid: 'user-sample-2',
      name: 'Juan dela Cruz',
      email: 'juan.delacruz@yahoo.com',
      phone: '+63 912 345 6789',
      role: 'customer',
      stamps: 3,
    ),
  ];
}
