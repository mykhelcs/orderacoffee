import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'package:orderacoffee/backend/models/cart_line.dart';
import 'package:orderacoffee/backend/models/menu_item.dart';
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';

// ─── CartState ────────────────────────────────────────────────────────────────

class CartState {
  const CartState({this.lines = const []});

  final List<CartLine> lines;

  double get total => lines.fold(0.0, (sum, l) => sum + l.lineTotal);
  int get itemCount => lines.fold(0, (sum, l) => sum + l.qty);

  CartState copyWith({List<CartLine>? lines}) {
    return CartState(lines: lines ?? this.lines);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CartState &&
          runtimeType == other.runtimeType &&
          lines == other.lines;

  @override
  int get hashCode => lines.hashCode;
}

// ─── CartNotifier ─────────────────────────────────────────────────────────────

class CartNotifier extends StateNotifier<CartState> {
  CartNotifier({
    String? userId,
    FirebaseFirestore? firestore,
  })  : _activeUserId = _normalizeUid(userId),
        _firestore = firestore,
        super(const CartState()) {
    if (_activeUserId != null) {
      unawaited(_restoreForUser(_activeUserId!));
    }
  }

  static const String _legacyStorageKey = 'coughfee_cart_lines';
  static const String _scopedKeyPrefix = 'coughfee_cart_lines_';
  final _uuid = const Uuid();
  final FirebaseFirestore? _firestore;
  String? _activeUserId;

  String? get activeUserId => _activeUserId;

  static String? _normalizeUid(String? uid) {
    final clean = uid?.trim();
    if (clean == null || clean.isEmpty) return null;
    return clean;
  }

  static String _storageKeyForUser(String uid) => '$_scopedKeyPrefix$uid';

  FirebaseFirestore? get _resolvedFirestore {
    if (_firestore != null) return _firestore;
    try {
      return FirebaseFirestore.instance;
    } catch (_) {
      return null;
    }
  }

  /// Links the cart to [uid]. Clears any in-memory cart items from the
  /// previous session immediately before restoring [uid]'s own cart.
  Future<void> setUser(String? uid) async {
    final nextUid = _normalizeUid(uid);
    if (_activeUserId == nextUid) return;
    _activeUserId = nextUid;
    state = const CartState();
    if (nextUid != null) {
      await _restoreForUser(nextUid);
    }
  }

  Future<void> _restoreForUser(String uid) async {
    var restoredFromPrefs = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      // Remove legacy unscoped cart cache so previous users' items cannot leak
      // into newly created or switched accounts.
      if (prefs.containsKey(_legacyStorageKey)) {
        await prefs.remove(_legacyStorageKey);
      }

      final raw = prefs.getString(_storageKeyForUser(uid));
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as List<dynamic>;
        final restored = decoded
            .map((e) => CartLine.fromMap(Map<String, dynamic>.from(e as Map)))
            .toList();
        if (restored.isNotEmpty &&
            mounted &&
            _activeUserId == uid &&
            state.lines.isEmpty) {
          state = state.copyWith(lines: restored);
          restoredFromPrefs = true;
        }
      }
    } catch (_) {
      // Safe no-op in environments where SharedPreferences is not initialized
    }

    if (!restoredFromPrefs && !uid.startsWith('preview-')) {
      final fs = _resolvedFirestore;
      if (fs != null) {
        try {
          final doc = await fs.collection('users').doc(uid).get();
          final rawCart = doc.data()?['cartLines'];
          if (rawCart is List &&
              rawCart.isNotEmpty &&
              mounted &&
              _activeUserId == uid &&
              state.lines.isEmpty) {
            final restored = rawCart
                .whereType<Map>()
                .map((e) => CartLine.fromMap(Map<String, dynamic>.from(e)))
                .toList();
            if (restored.isNotEmpty) {
              state = state.copyWith(lines: restored);
              try {
                final prefs = await SharedPreferences.getInstance();
                await prefs.setString(
                  _storageKeyForUser(uid),
                  jsonEncode(restored.map((l) => l.toMap()).toList()),
                );
              } catch (_) {}
            }
          }
        } catch (_) {}
      }
    }
  }

  Future<void> _persistForActiveUser() async {
    final uid = _activeUserId;
    if (uid == null) return;
    final encoded = state.lines.map((l) => l.toMap()).toList();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_storageKeyForUser(uid), jsonEncode(encoded));
    } catch (_) {}

    if (!uid.startsWith('preview-')) {
      final fs = _resolvedFirestore;
      if (fs != null) {
        try {
          await fs.collection('users').doc(uid).update({
            'cartLines': encoded,
          });
        } catch (_) {}
      }
    }
  }

  // ─── Add ──────────────────────────────────────────────────────────────────

  void addLine(
    MenuItem item,
    CartCustomizations customizations,
    int qty, {
    String note = '',
  }) {
    if (qty <= 0) return;
    final cleanNote = note.trim();
    final existingIdx = state.lines.indexWhere(
      (l) =>
          l.itemId == item.id &&
          l.customizations == customizations &&
          l.note == cleanNote,
    );

    if (existingIdx != -1) {
      final existing = state.lines[existingIdx];
      final updatedLines = List<CartLine>.from(state.lines);
      updatedLines[existingIdx] = existing.copyWith(qty: existing.qty + qty);
      state = state.copyWith(lines: updatedLines);
    } else {
      final line = CartLine(
        id: _uuid.v4(),
        itemId: item.id,
        name: item.name,
        basePrice: item.basePrice,
        customizations: customizations,
        qty: qty,
        note: cleanNote,
      );
      state = state.copyWith(lines: [...state.lines, line]);
    }
    unawaited(_persistForActiveUser());
  }

  // ─── Remove ───────────────────────────────────────────────────────────────

  void removeLine(String lineId) {
    state = state.copyWith(
      lines: state.lines.where((l) => l.id != lineId).toList(),
    );
    unawaited(_persistForActiveUser());
  }

  // ─── Update qty ───────────────────────────────────────────────────────────

  void updateQty(String lineId, int qty) {
    if (qty <= 0) {
      removeLine(lineId);
      return;
    }
    state = state.copyWith(
      lines: state.lines
          .map((l) => l.id == lineId ? l.copyWith(qty: qty) : l)
          .toList(),
    );
    unawaited(_persistForActiveUser());
  }

  // ─── Update customizations ────────────────────────────────────────────────

  void updateCustomizations(String lineId, CartCustomizations customizations) {
    state = state.copyWith(
      lines: state.lines
          .map((l) =>
              l.id == lineId ? l.copyWith(customizations: customizations) : l)
          .toList(),
    );
    unawaited(_persistForActiveUser());
  }

  // ─── Update note ──────────────────────────────────────────────────────────

  void updateNote(String lineId, String note) {
    state = state.copyWith(
      lines: state.lines
          .map((l) => l.id == lineId ? l.copyWith(note: note.trim()) : l)
          .toList(),
    );
    unawaited(_persistForActiveUser());
  }

  // ─── Clear ────────────────────────────────────────────────────────────────

  void clear() {
    state = const CartState();
    unawaited(_persistForActiveUser());
  }
}

// ─── Provider ─────────────────────────────────────────────────────────────────

final cartProvider = StateNotifierProvider<CartNotifier, CartState>((ref) {
  final initialUid = ref.read(authProvider).profile?.uid;
  final notifier = CartNotifier(userId: initialUid);
  ref.listen<String?>(
    authProvider.select((s) => s.profile?.uid),
    (previousUid, nextUid) {
      if (previousUid != nextUid) {
        unawaited(notifier.setUser(nextUid));
      }
    },
  );
  return notifier;
});
