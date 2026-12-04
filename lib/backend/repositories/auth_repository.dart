import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:orderacoffee/core/errors/failures.dart';
import 'package:orderacoffee/backend/services/security.dart';
import 'package:orderacoffee/backend/services/smtp_service.dart';
import '../models/user_profile.dart';

class _InMemoryVerification {
  const _InMemoryVerification({
    required this.code,
    required this.expiresAt,
  });

  final String code;
  final DateTime expiresAt;
}

class AuthRepository {
  AuthRepository({
    FirebaseAuth? auth,
    FirebaseFirestore? firestore,
    SmtpService? smtpService,
  })  : _auth = auth,
        _firestore = firestore,
        _smtpService = smtpService ?? SmtpService();

  final FirebaseAuth? _auth;
  final FirebaseFirestore? _firestore;
  final SmtpService _smtpService;

  FirebaseAuth? get auth {
    if (_auth != null) return _auth;
    try {
      return FirebaseAuth.instance;
    } catch (_) {
      return null;
    }
  }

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

  CollectionReference<Map<String, dynamic>>? get _emailVerificationsCol {
    final fs = firestore;
    if (fs == null) return null;
    return fs.collection('email_verifications');
  }

  CollectionReference<Map<String, dynamic>>? get _authLookupCol {
    final fs = firestore;
    if (fs == null) return null;
    return fs.collection('auth_lookup');
  }

  String _normalizeEmail(String email) => email.trim().toLowerCase();

  Future<UserProfile?> _findProfileByEmail(String email) async {
    final col = _usersCol;
    final cleanEmail = _normalizeEmail(email);
    final rawTrimmed = email.trim();
    if (col == null || cleanEmail.isEmpty) return null;

    for (final query in <Query<Map<String, dynamic>>>[
      col.where('emailLower', isEqualTo: cleanEmail).limit(1),
      col.where('email', isEqualTo: cleanEmail).limit(1),
      if (rawTrimmed != cleanEmail)
        col.where('email', isEqualTo: rawTrimmed).limit(1),
    ]) {
      try {
        final snap = await query.get();
        if (snap.docs.isNotEmpty) {
          final doc = snap.docs.first;
          return UserProfile.fromFirestore(doc);
        }
      } catch (_) {}
    }
    return null;
  }

  Future<Set<String>> _getRegisteredProvidersForEmail(String email) async {
    final cleanEmail = _normalizeEmail(email);
    final providers = <String>{};
    if (cleanEmail.isEmpty) return providers;

    final lookupCol = _authLookupCol;
    if (lookupCol != null) {
      try {
        final doc = await lookupCol.doc(cleanEmail).get();
        if (doc.exists && doc.data() != null) {
          final raw = doc.data()!['providers'] as List<dynamic>? ?? const [];
          for (final item in raw) {
            final value = item.toString().trim().toLowerCase();
            if (value.isNotEmpty) providers.add(value);
          }
        }
      } catch (_) {}
    }

    final a = auth;
    if (a != null) {
      try {
        // ignore: deprecated_member_use
        final methods = await a.fetchSignInMethodsForEmail(cleanEmail);
        for (final m in methods) {
          if (m == 'google.com') providers.add('google');
          if (m == 'password') providers.add('password');
        }
      } catch (_) {}
    }

    return providers;
  }

  Future<void> _recordAuthProvider(
    String email,
    String provider, {
    String? uid,
  }) async {
    final cleanEmail = _normalizeEmail(email);
    if (cleanEmail.isEmpty) return;

    final col = _usersCol;
    if (col != null && uid != null && uid.isNotEmpty) {
      try {
        final snap = await col.doc(uid).get();
        if (snap.exists) {
          await col.doc(uid).update({
            'emailLower': cleanEmail,
            'authProviders': FieldValue.arrayUnion([provider]),
          });
        }
      } catch (_) {}
    }

    final lookupCol = _authLookupCol;
    if (lookupCol != null) {
      try {
        await lookupCol.doc(cleanEmail).set({
          'providers': FieldValue.arrayUnion([provider]),
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      } catch (_) {}
    }
  }

  Future<void> validateEmailAvailableForSignUp(String email) async {
    final cleanEmail = _normalizeEmail(email);
    if (cleanEmail.isEmpty) return;

    final providers = await _getRegisteredProvidersForEmail(cleanEmail);
    if (providers.contains('google') && !providers.contains('password')) {
      throw AuthFailure(
        'An account with $cleanEmail is already registered via Google Sign-In. Please tap "Sign in with Google" to access your account.',
        'email-already-in-use',
      );
    }
    if (providers.contains('password')) {
      throw AuthFailure(
        'An account with $cleanEmail already exists. Please sign in with your email and password.',
        'email-already-in-use',
      );
    }
  }

  static final Map<String, _InMemoryVerification> _inMemoryVerifications = {};

  User? get currentUser => auth?.currentUser;

  Stream<User?> watchAuthState() {
    final a = auth;
    if (a == null) return Stream.value(null);
    return a.authStateChanges();
  }

  /// Sends a 6-digit email authentication code via SMTP and stores its salted SHA-256 hash.
  Future<String> sendEmailVerificationCode(String email) async {
    final cleanEmail = email.trim().toLowerCase();
    final code = (100000 + Random().nextInt(900000)).toString();
    final codeHash = hashPassword(code, salt: cleanEmail);
    final expiresAt = DateTime.now().add(const Duration(minutes: 10));

    final col = _emailVerificationsCol;
    final fs = firestore;
    if (col != null) {
      try {
        await col.doc(cleanEmail).set({
          'email': cleanEmail,
          'codeHash': codeHash,
          'expiresAt': Timestamp.fromDate(expiresAt),
          'createdAt': FieldValue.serverTimestamp(),
          'verified': false,
        });

        // Also queue in Firestore 'mail' collection for trigger-email extension
        if (fs != null) {
          try {
            await fs.collection('mail').add({
              'to': [cleanEmail],
              'message': {
                'subject': _smtpService.buildOtpSubject(code),
                'text': _smtpService.buildOtpPlainText(code),
                'html': _smtpService.buildOtpHtml(code),
              },
            });
          } catch (_) {}
        }
      } catch (_) {
        _inMemoryVerifications[cleanEmail] = _InMemoryVerification(
          code: code,
          expiresAt: expiresAt,
        );
      }
    } else {
      _inMemoryVerifications[cleanEmail] = _InMemoryVerification(
        code: code,
        expiresAt: expiresAt,
      );
    }

    // Dispatch via SMTP
    final sent = await _smtpService.sendOtpEmail(
      recipientEmail: cleanEmail,
      otpCode: code,
    );

    if (!sent) {
      throw AuthFailure(
        _smtpService.lastError ??
            'Failed to deliver verification email via SMTP. Please check your internet connection or SMTP settings.',
      );
    }

    return code;
  }

  /// Verifies a 6-digit email authentication code.
  Future<bool> verifyEmailCode({
    required String email,
    required String code,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    final cleanCode = code.trim();

    final col = _emailVerificationsCol;
    if (col != null) {
      try {
        final doc = await col.doc(cleanEmail).get();
        if (doc.exists) {
          final data = doc.data()!;
          final storedHash = data['codeHash'] as String? ?? '';
          final legacyStoredCode = data['code'] as String? ?? '';
          final expiresAtTimestamp = data['expiresAt'] as Timestamp?;
          final expiresAt = expiresAtTimestamp?.toDate();

          if (expiresAt != null && DateTime.now().isAfter(expiresAt)) {
            throw const ValidationFailure('Verification code has expired. Please request a new code.');
          }

          final expectedHash = hashPassword(cleanCode, salt: cleanEmail);
          final isMatch = storedHash.isNotEmpty
              ? storedHash == expectedHash
              : legacyStoredCode == cleanCode;
          if (!isMatch) {
            throw const ValidationFailure('Invalid 6-digit code. Please check your email and try again.');
          }

          await col.doc(cleanEmail).update({'verified': true});
          return true;
        }
      } catch (e) {
        if (e is AppException) rethrow;
      }
    }

    final mem = _inMemoryVerifications[cleanEmail];
    if (mem != null) {
      if (DateTime.now().isAfter(mem.expiresAt)) {
        throw const ValidationFailure('Verification code has expired. Please request a new code.');
      }
      if (mem.code != cleanCode) {
        throw const ValidationFailure('Invalid 6-digit code. Please check your email and try again.');
      }
      return true;
    }

    // Default testing code fallback strictly in debug mode
    if (kDebugMode && cleanCode == '123456') {
      return true;
    }

    throw const ValidationFailure('Verification code not found or expired.');
  }

  /// A1: Sign up with email/password, validate single-account email ownership, and initialize profile in Firestore
  Future<UserProfile> signUp({
    required String email,
    required String password,
    required String name,
    required String phone,
  }) async {
    final a = auth;
    final col = _usersCol;
    if (a == null || col == null) {
      throw const AuthFailure('Firebase is not initialized');
    }

    final cleanEmail = _normalizeEmail(email);
    final providers = await _getRegisteredProvidersForEmail(cleanEmail);
    if (providers.contains('google') && !providers.contains('password')) {
      throw AuthFailure(
        'An account with $cleanEmail is already registered via Google Sign-In. Please tap "Sign in with Google" to access your account.',
        'email-already-in-use',
      );
    }

    User? user;
    try {
      final credential = await a.createUserWithEmailAndPassword(
        email: cleanEmail,
        password: password,
      );
      user = credential.user;
    } on FirebaseAuthException catch (e) {
      if (e.code == 'email-already-in-use') {
        if (providers.contains('google')) {
          throw AuthFailure(
            'An account with $cleanEmail is already registered via Google Sign-In. Please tap "Sign in with Google" to access your account.',
            e.code,
          );
        }
        // Self-healing: if the account was created during an earlier verification attempt
        // where saving the Firestore profile failed, sign in using the provided password
        // so we can recover and complete profile initialization.
        try {
          final signinCred = await a.signInWithEmailAndPassword(
            email: cleanEmail,
            password: password,
          );
          user = signinCred.user;
        } catch (_) {
          throw AuthFailure(
            'The email address is already in use by another account.',
            e.code,
          );
        }
      } else {
        throw AuthFailure(e.message ?? 'Authentication error', e.code);
      }
    }

    if (user == null) {
      throw const AuthFailure('Failed to create user account');
    }

    final existingByEmail = await _findProfileByEmail(cleanEmail);
    if (existingByEmail != null && existingByEmail.uid != user.uid) {
      try {
        await user.delete();
      } catch (_) {}
      try {
        await a.signOut();
      } catch (_) {}
      throw AuthFailure(
        'An account with $cleanEmail already exists (via ${(existingByEmail.uid.startsWith('google-') ? 'Google Sign-In' : 'an existing login')}). Please use your existing login method.',
        'email-already-in-use',
      );
    }

    try {
      await user.updateDisplayName(name.trim());
    } catch (_) {}

    final profile = UserProfile(
      uid: user.uid,
      name: name.trim(),
      email: cleanEmail,
      phone: phone.trim(),
      role: 'customer',
      favorites: const [],
      stamps: 0,
      addresses: const [],
      createdAt: DateTime.now(),
      isEmailVerified: true,
    );

    try {
      await col.doc(user.uid).set({
        ...profile.toMap(),
        'emailLower': cleanEmail,
        'authProviders': ['password'],
        'createdAt': FieldValue.serverTimestamp(),
      });
      await _recordAuthProvider(cleanEmail, 'password');
      return profile;
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        throw const AuthFailure(
          'Database permission denied: Please publish firestore.rules in Firebase Console for project coughfee-app.',
          'permission-denied',
        );
      }
      throw AuthFailure('Failed to initialize user profile: ${e.message}', e.code);
    } catch (e) {
      if (e is AppException) rethrow;
      throw AuthFailure(e.toString());
    }
  }

  /// A2: Log in with email and password
  Future<User> logIn({
    required String email,
    required String password,
  }) async {
    final a = auth;
    if (a == null) {
      throw const AuthFailure('Firebase is not initialized');
    }

    final cleanEmail = _normalizeEmail(email);
    final providers = await _getRegisteredProvidersForEmail(cleanEmail);
    if (providers.contains('google') && !providers.contains('password')) {
      throw AuthFailure(
        'This email ($cleanEmail) is registered with Google Sign-In and has no password set. Please tap "Sign in with Google".',
        'wrong-login-method',
      );
    }
    try {
      final credential = await a.signInWithEmailAndPassword(
        email: cleanEmail,
        password: password,
      );
      final user = credential.user;
      if (user == null) {
        throw const AuthFailure('User not found after sign in');
      }
      final existingByEmail = await _findProfileByEmail(cleanEmail);
      if (existingByEmail != null && existingByEmail.uid != user.uid) {
        try {
          await a.signOut();
        } catch (_) {}
        throw AuthFailure(
          'An account with $cleanEmail already exists under another sign-in method (such as Google Sign-In). Please tap "Sign in with Google" to access your account.',
          'account-exists-with-different-credential',
        );
      }
      await _recordAuthProvider(
        user.email ?? cleanEmail,
        'password',
        uid: user.uid,
      );
      return user;
    } on FirebaseAuthException catch (e) {
      if (e.code == 'wrong-password' ||
          e.code == 'invalid-credential' ||
          e.code == 'user-not-found') {
        final providers = await _getRegisteredProvidersForEmail(cleanEmail);
        if (providers.contains('google') && !providers.contains('password')) {
          throw AuthFailure(
            'This email ($cleanEmail) is registered with Google Sign-In and has no password set. Please tap "Sign in with Google".',
            e.code,
          );
        }
        if (providers.contains('google')) {
          throw AuthFailure(
            'Invalid password. If you signed in with Google using $cleanEmail, please tap "Sign in with Google".',
            e.code,
          );
        }
      }
      throw AuthFailure(e.message ?? 'Failed to log in', e.code);
    } catch (e) {
      if (e is AppException) rethrow;
      throw AuthFailure(e.toString());
    }
  }

  /// Sign in with Google (pops up Gmail account chooser on Web/Android/iOS or uses fallback)
  Future<UserProfile> signInWithGoogle({
    String? fallbackEmail,
    String? fallbackName,
  }) async {
    final a = auth;
    final col = _usersCol;

    User? firebaseUser;
    String? resolvedEmail = fallbackEmail?.trim();
    String? resolvedName = fallbackName?.trim();
    String? resolvedUid;

    if (resolvedEmail == null || resolvedEmail.isEmpty) {
      final googleProvider = GoogleAuthProvider()
        ..addScope('email')
        ..addScope('profile')
        ..setCustomParameters({'prompt': 'select_account'});

      try {
        if (kIsWeb && a != null) {
          final cred = await a.signInWithPopup(googleProvider);
          firebaseUser = cred.user;
        } else if (!kIsWeb &&
            (defaultTargetPlatform == TargetPlatform.android ||
                defaultTargetPlatform == TargetPlatform.iOS)) {
          try {
            final googleSignIn = GoogleSignIn(scopes: ['email', 'profile']);
            try {
              await googleSignIn.signOut();
            } catch (_) {}
            final googleAccount = await googleSignIn.signIn();
            if (googleAccount == null) {
              throw const AuthFailure('Google Sign-In was cancelled.', 'cancelled');
            }
            resolvedEmail = googleAccount.email;
            resolvedName = googleAccount.displayName ??
                googleAccount.email.split('@').first;
            resolvedUid = 'google-${googleAccount.id}';

            if (a != null) {
              try {
                final googleAuth = await googleAccount.authentication;
                if (googleAuth.accessToken != null ||
                    googleAuth.idToken != null) {
                  final credential = GoogleAuthProvider.credential(
                    accessToken: googleAuth.accessToken,
                    idToken: googleAuth.idToken,
                  );
                  final userCred = await a.signInWithCredential(credential);
                  firebaseUser = userCred.user;
                }
              } on FirebaseAuthException catch (e) {
                if (e.code == 'account-exists-with-different-credential') {
                  rethrow;
                }
                final userCred = await a.signInWithProvider(googleProvider);
                firebaseUser = userCred.user;
              }
            }
          } on FirebaseAuthException {
            rethrow;
          } catch (e) {
            if (e is AuthFailure && e.code == 'cancelled') rethrow;
            if (a != null) {
              final userCred = await a.signInWithProvider(googleProvider);
              firebaseUser = userCred.user;
            } else {
              rethrow;
            }
          }
        } else if (a != null) {
          final userCred = await a.signInWithProvider(googleProvider);
          firebaseUser = userCred.user;
        } else {
          throw const AuthFailure(
            'Google Sign-In requires Gmail account selection',
            'popup-required',
          );
        }
      } on FirebaseAuthException catch (e) {
        if (e.code == 'account-exists-with-different-credential') {
          throw AuthFailure(
            'An account with ${e.email ?? resolvedEmail ?? 'this email'} already exists under Email & Password login. Please sign in manually with your email and password.',
            'account-exists-with-different-credential',
          );
        }
        if (e.code == 'popup-closed-by-user' ||
            e.code == 'cancelled-popup-request') {
          throw const AuthFailure('Google Sign-In was cancelled.', 'cancelled');
        }
        throw AuthFailure(
          e.message ?? 'Google Sign-In failed.',
          e.code,
        );
      }
    } else if (kReleaseMode && a != null) {
      throw const AuthFailure(
        'Unverified email bypass is disabled in release builds.',
        'unverified-google-auth',
      );
    }

    if (kReleaseMode && a != null && firebaseUser == null) {
      throw const AuthFailure(
        'Google Sign-In verification failed.',
        'unverified-google-auth',
      );
    }

    final finalEmail = (firebaseUser?.email?.isNotEmpty == true)
        ? _normalizeEmail(firebaseUser!.email!)
        : _normalizeEmail(resolvedEmail ?? 'user@gmail.com');
    final finalName = (firebaseUser?.displayName?.isNotEmpty == true)
        ? firebaseUser!.displayName!
        : (resolvedName?.isNotEmpty == true
            ? resolvedName!
            : finalEmail.split('@').first);

    final finalUid = firebaseUser?.uid ??
        resolvedUid ??
        'google-${finalEmail.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}';

    if (col != null) {
      try {
        if (firebaseUser != null) {
          final existingDoc = await col.doc(finalUid).get();
          if (existingDoc.exists && existingDoc.data() != null) {
            await _recordAuthProvider(finalEmail, 'google', uid: finalUid);
            return UserProfile.fromMap(existingDoc.data()!, uid: finalUid);
          }

          final existingByEmail = await _findProfileByEmail(finalEmail);
          if (existingByEmail != null && existingByEmail.uid != finalUid) {
            try {
              await a?.signOut();
            } catch (_) {}
            throw AuthFailure(
              'An account with $finalEmail already exists under manual Email & Password login. Please sign in manually with your email and password to keep the same account.',
              'account-exists-with-different-credential',
            );
          }
        } else {
          final existingByEmail = await _findProfileByEmail(finalEmail);
          if (existingByEmail != null) {
            await _recordAuthProvider(
              finalEmail,
              'google',
              uid: existingByEmail.uid,
            );
            return existingByEmail;
          }
          final existingDoc = await col.doc(finalUid).get();
          if (existingDoc.exists && existingDoc.data() != null) {
            await _recordAuthProvider(finalEmail, 'google', uid: finalUid);
            return UserProfile.fromMap(existingDoc.data()!, uid: finalUid);
          }
        }

        final profile = UserProfile(
          uid: finalUid,
          name: finalName,
          email: finalEmail,
          phone: firebaseUser?.phoneNumber ?? '',
          role: 'customer',
          favorites: const [],
          stamps: 0,
          addresses: const [],
          createdAt: DateTime.now(),
          isEmailVerified: true,
        );
        await col.doc(finalUid).set({
          ...profile.toMap(),
          'emailLower': finalEmail,
          'authProviders': ['google'],
          'authProvider': 'google',
          'createdAt': FieldValue.serverTimestamp(),
        });
        await _recordAuthProvider(finalEmail, 'google');
        return profile;
      } catch (e) {
        if (e is AppException) rethrow;
      }
    }

    return UserProfile(
      uid: finalUid,
      name: finalName,
      email: finalEmail,
      phone: firebaseUser?.phoneNumber ?? '',
      role: 'customer',
      favorites: const [],
      stamps: 0,
      addresses: const [],
      createdAt: DateTime.now(),
      isEmailVerified: true,
    );
  }

  /// A3: Log out current user
  Future<void> logOut() async {
    final a = auth;
    if (a == null) return;
    try {
      await a.signOut();
    } catch (e) {
      throw AuthFailure('Failed to sign out: $e');
    }
  }

  /// A4: Send password reset email
  Future<void> resetPassword(String email) async {
    final a = auth;
    if (a == null) {
      throw const AuthFailure('Firebase is not initialized');
    }
    try {
      await a.sendPasswordResetEmail(email: email.trim());
    } on FirebaseAuthException catch (e) {
      throw AuthFailure(e.message ?? 'Password reset failed', e.code);
    } catch (e) {
      if (e is AppException) rethrow;
      throw AuthFailure(e.toString());
    }
  }

  /// A6: Read user role ('customer' or 'admin')
  Future<String> readRole(String uid) async {
    final a = auth;
    final col = _usersCol;
    if (a == null || col == null) return 'customer';

    try {
      final user = a.currentUser;
      if (user != null && user.uid == uid) {
        final idTokenResult = await user.getIdTokenResult();
        if (idTokenResult.claims?['admin'] == true) {
          return 'admin';
        }
      }

      final doc = await col.doc(uid).get();
      if (!doc.exists) {
        throw const NotFoundFailure('User profile not found');
      }
      return (doc.data()?['role'] as String?) ?? 'customer';
    } catch (e) {
      if (e is AppException) rethrow;
      throw AuthFailure('Failed to read role: $e');
    }
  }

  /// A7: Delete account and profile document
  Future<void> deleteAccount() async {
    final a = auth;
    final col = _usersCol;
    if (a == null || col == null) return;

    final user = a.currentUser;
    if (user == null) {
      throw const AuthFailure('No authenticated user to delete');
    }

    try {
      final uid = user.uid;
      await col.doc(uid).delete();
      await user.delete();
      await a.signOut();
    } on FirebaseAuthException catch (e) {
      throw AuthFailure(e.message ?? 'Failed to delete account', e.code);
    } catch (e) {
      if (e is AppException) rethrow;
      throw AuthFailure(e.toString());
    }
  }

  // ─── Admin Account Seeding & Defaults ─────────────────────────────────────

  static const defaultAdminEmail = 'admin@cafego.ph';
  static const defaultAdminPassword = String.fromEnvironment(
    'ADMIN_PASSWORD',
    defaultValue: '',
  );
  static const defaultAdminUid = 'admin-master';

  /// Ensures a dedicated administrative account is provisioned in Firebase Auth
  /// and Cloud Firestore with role: 'admin' when ADMIN_PASSWORD is supplied via env.
  Future<void> ensureAdminAccountExists({
    String email = defaultAdminEmail,
    String password = defaultAdminPassword,
    String name = 'Master Admin',
  }) async {
    final a = auth;
    final col = _usersCol;
    if (a == null || col == null || password.trim().isEmpty) return;

    try {
      User? adminUser;
      try {
        final cred = await a.signInWithEmailAndPassword(
          email: email.trim(),
          password: password,
        );
        adminUser = cred.user;
      } on FirebaseAuthException catch (e) {
        if (e.code == 'user-not-found' || e.code == 'invalid-credential') {
          try {
            final cred = await a.createUserWithEmailAndPassword(
              email: email.trim(),
              password: password,
            );
            adminUser = cred.user;
          } catch (_) {}
        }
      } catch (_) {}

      if (adminUser != null) {
        await col.doc(adminUser.uid).set({
          'name': name,
          'email': email.trim(),
          'phone': '+63 917 000 0001',
          'role': 'admin',
          'isEmailVerified': true,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      }
    } catch (e) {
      debugPrint('[Admin Provisioning] Warning: Could not seed admin in Firestore/Auth: $e');
    }
  }
}
