import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:orderacoffee/core/errors/failures.dart';
import '../models/cart_line.dart';
import '../models/menu_item.dart';

class CartRepository {
  CartRepository({
    SharedPreferences? prefs,
    Uuid? uuid,
    String? userId,
    FirebaseFirestore? firestore,
  })  : _prefs = prefs,
        _uuid = uuid ?? const Uuid(),
        _userId = _normalizeUserId(userId),
        _firestore = firestore {
    _initCart();
  }

  static const String _legacyStorageKey = 'coughfee_cart_lines';
  static const String _scopedKeyPrefix = 'coughfee_cart_lines_';

  SharedPreferences? _prefs;
  final Uuid _uuid;
  final FirebaseFirestore? _firestore;
  String? _userId;

  final List<CartLine> _lines = [];
  final _cartStreamController = StreamController<List<CartLine>>.broadcast();

  static String? _normalizeUserId(String? userId) {
    final clean = userId?.trim();
    if (clean == null || clean.isEmpty) return null;
    return clean;
  }

  String? get userId => _userId;

  String get _storageKey => _userId != null
      ? '$_scopedKeyPrefix$_userId'
      : _legacyStorageKey;

  FirebaseFirestore? get _resolvedFirestore {
    if (_firestore != null) return _firestore;
    try {
      return FirebaseFirestore.instance;
    } catch (_) {
      return null;
    }
  }

  Stream<List<CartLine>> watchCart() => _cartStreamController.stream;

  List<CartLine> get lines => List.unmodifiable(_lines);

  double get totalPrice => _lines.fold(0.0, (sum, line) => sum + line.lineTotal);

  int get itemCount => _lines.fold(0, (sum, line) => sum + line.qty);

  Future<void> init(SharedPreferences prefs) async {
    _prefs = prefs;
    await _initCart();
  }

  /// Switches the active cart owner and reloads only that user's cart lines.
  Future<void> setUser(String? userId) async {
    final nextUid = _normalizeUserId(userId);
    if (_userId == nextUid) return;
    _userId = nextUid;
    _lines.clear();
    _notify();
    if (nextUid != null) {
      await _initCart();
    }
  }

  Future<void> _initCart() async {
    final activeUid = _userId;
    var loadedFromPrefs = false;

    if (_prefs != null) {
      if (activeUid != null) {
        await _prefs!.remove(_legacyStorageKey);
      }
      final jsonStr = _prefs!.getString(_storageKey);
      if (jsonStr != null && jsonStr.isNotEmpty) {
        try {
          final decoded = jsonDecode(jsonStr) as List<dynamic>;
          _lines.clear();
          for (final item in decoded) {
            _lines.add(CartLine.fromMap(Map<String, dynamic>.from(item as Map)));
          }
          loadedFromPrefs = _lines.isNotEmpty;
          _notify();
        } catch (_) {
          // Corrupted cache - reset
          _lines.clear();
          await _save();
        }
      }
    }

    if (!loadedFromPrefs &&
        activeUid != null &&
        !activeUid.startsWith('preview-')) {
      final fs = _resolvedFirestore;
      if (fs != null) {
        try {
          final doc = await fs.collection('users').doc(activeUid).get();
          final rawCart = doc.data()?['cartLines'];
          if (_userId == activeUid && rawCart is List && rawCart.isNotEmpty) {
            _lines.clear();
            for (final item in rawCart) {
              if (item is Map) {
                _lines.add(CartLine.fromMap(Map<String, dynamic>.from(item)));
              }
            }
            if (_prefs != null) {
              final jsonStr =
                  jsonEncode(_lines.map((l) => l.toMap()).toList());
              await _prefs!.setString(_storageKey, jsonStr);
            }
            _notify();
          }
        } catch (_) {}
      }
    }
  }

  Future<void> _save() async {
    final encoded = _lines.map((l) => l.toMap()).toList();
    if (_prefs != null) {
      await _prefs!.setString(_storageKey, jsonEncode(encoded));
    }
    final activeUid = _userId;
    if (activeUid != null && !activeUid.startsWith('preview-')) {
      final fs = _resolvedFirestore;
      if (fs != null) {
        try {
          await fs.collection('users').doc(activeUid).update({
            'cartLines': encoded,
          });
        } catch (_) {}
      }
    }
    _notify();
  }

  void _notify() {
    if (!_cartStreamController.isClosed) {
      _cartStreamController.add(List.unmodifiable(_lines));
    }
  }

  /// CT1: Add line to cart
  Future<CartLine> addLine(
    MenuItem item,
    CartCustomizations customizations,
    int qty, {
    String note = '',
  }) async {
    if (qty <= 0) {
      throw const ValidationFailure('Quantity must be greater than zero');
    }

    final line = CartLine(
      id: _uuid.v4(),
      itemId: item.id,
      name: item.name,
      basePrice: item.basePrice,
      customizations: customizations,
      qty: qty,
      note: note,
    );

    _lines.add(line);
    await _save();
    return line;
  }

  /// CT2: Change line quantity (removes line if qty <= 0)
  Future<void> setQty(String lineId, int qty) async {
    final index = _lines.indexWhere((l) => l.id == lineId);
    if (index == -1) {
      throw NotFoundFailure('Cart line not found: $lineId');
    }

    if (qty <= 0) {
      _lines.removeAt(index);
    } else {
      _lines[index] = _lines[index].copyWith(qty: qty);
    }
    await _save();
  }

  /// CT3: Edit customizations for an existing line
  Future<void> replaceCustomizations(
    String lineId,
    CartCustomizations newCustomizations,
  ) async {
    final index = _lines.indexWhere((l) => l.id == lineId);
    if (index == -1) {
      throw NotFoundFailure('Cart line not found: $lineId');
    }

    _lines[index] = _lines[index].copyWith(customizations: newCustomizations);
    await _save();
  }

  /// CT4: Update note for a line
  Future<void> setNote(String lineId, String note) async {
    final index = _lines.indexWhere((l) => l.id == lineId);
    if (index == -1) {
      throw NotFoundFailure('Cart line not found: $lineId');
    }

    _lines[index] = _lines[index].copyWith(note: note.trim());
    await _save();
  }

  /// CT5: Remove specific line
  Future<void> removeLine(String lineId) async {
    _lines.removeWhere((l) => l.id == lineId);
    await _save();
  }

  /// CT5: Clear all cart lines
  Future<void> clear() async {
    _lines.clear();
    await _save();
  }

  void dispose() {
    _cartStreamController.close();
  }
}
