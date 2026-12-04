import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:orderacoffee/backend/services/cloudinary_service.dart';
import 'package:orderacoffee/core/errors/failures.dart';
import 'package:orderacoffee/backend/seed/seed_menu_data.dart';
import '../models/menu_item.dart';

class MenuRepository {
  MenuRepository({
    FirebaseFirestore? firestore,
    CloudinaryService? cloudinary,
  })  : _firestore = firestore,
        _cloudinary = cloudinary ?? CloudinaryService();

  final FirebaseFirestore? _firestore;
  final CloudinaryService _cloudinary;

  // In-memory & disk client cache for slow network / offline readiness
  static List<MenuItem> _memoryCache = [];
  static const String _kMenuCacheKey = 'cafego_cached_menu_items';

  /// Preloads cached menu from local disk storage into memory
  static Future<List<MenuItem>> loadFromDiskCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final jsonStr = prefs.getString(_kMenuCacheKey);
      if (jsonStr != null && jsonStr.isNotEmpty) {
        final List decoded = jsonDecode(jsonStr) as List;
        _memoryCache = decoded.map<MenuItem>((m) {
          final itemMap = Map<String, dynamic>.from(m as Map);
          final itemId = itemMap['id'] as String? ?? '';
          return MenuItem.fromMap(itemMap, id: itemId);
        }).toList();
      }
    } catch (_) {}
    return _memoryCache;
  }

  /// Persists menu items to local disk storage
  static Future<void> saveToDiskCache(List<MenuItem> items) async {
    try {
      _memoryCache = items;
      final prefs = await SharedPreferences.getInstance();
      final jsonStr = jsonEncode(items.map((i) => i.toMap()).toList());
      await prefs.setString(_kMenuCacheKey, jsonStr);
    } catch (_) {}
  }

  FirebaseFirestore? get firestore {
    if (_firestore != null) return _firestore;
    try {
      return FirebaseFirestore.instance;
    } catch (_) {
      return null;
    }
  }

  CollectionReference<Map<String, dynamic>>? get _menuCol {
    final fs = firestore;
    if (fs == null) return null;
    return fs.collection('menu');
  }

  /// Seeds initial menu items if the menu collection is empty or missing default items.
  Future<void> seedIfEmpty() async {
    try {
      await syncMenuToFirestore(force: false);
    } catch (e) {
      debugPrint('[Firebase Menu Sync] Initial startup sync: $e');
    }
  }

  /// Explicitly uploads and syncs all 37 classy menu catalog items to Cloud Firestore.
  Future<int> syncMenuToFirestore({bool force = false}) async {
    final col = _menuCol;
    final fs = firestore;
    if (col == null || fs == null) {
      debugPrint('[Firebase Sync] Firestore is not initialized.');
      return 0;
    }

    try {
      if (!force) {
        final existing = await col.limit(1).get();
        if (existing.docs.isNotEmpty) {
          debugPrint('[Firebase Sync] Menu already exists in Firestore (${existing.docs.length}+ items).');
          return existing.docs.length;
        }
      }

      final batch = fs.batch();
      final altCol = fs.collection('menu_items');
      int count = 0;

      for (final item in kDefaultMenuItems) {
        final docRef = col.doc(item.id);
        final data = {
          ...item.toMap(),
          'updatedAt': FieldValue.serverTimestamp(),
        };
        batch.set(docRef, data, SetOptions(merge: true));
        batch.set(altCol.doc(item.id), data, SetOptions(merge: true));
        count++;
      }

      await batch.commit();
      debugPrint(
          '[Firebase Sync] Successfully synced $count menu products to Cloud Firestore (menu & menu_items)!');
      return count;
    } catch (e) {
      debugPrint('[Firebase Sync Error] Failed to sync menu to Firestore: $e');
      rethrow;
    }
  }

  /// M1: List visible menu items (live stream, ordered by category)
  Stream<List<MenuItem>> watchMenu() {
    final col = _menuCol;
    if (col == null) {
      return Stream.value(
        _memoryCache.isNotEmpty
            ? _memoryCache.where((item) => !item.isHidden).toList()
            : const [],
      );
    }
    try {
      return col.snapshots().map((s) {
        final items = s.docs
            .map(MenuItem.fromFirestore)
            .where((item) => !item.isHidden)
            .toList();
        items.sort((a, b) => a.category.compareTo(b.category));
        if (items.isNotEmpty) {
          saveToDiskCache(items);
        }
        return items;
      }).handleError((_) =>
          _memoryCache.where((item) => !item.isHidden).toList());
    } catch (_) {
      return Stream.value(
        _memoryCache.where((item) => !item.isHidden).toList(),
      );
    }
  }

  /// M1-Admin: List all menu items including hidden ones for Admin Catalog management
  Stream<List<MenuItem>> watchAllMenu() {
    final col = _menuCol;
    if (col == null) return Stream.value(const []);
    try {
      return col.snapshots().map((s) {
        final items = s.docs.map(MenuItem.fromFirestore).toList();
        items.sort((a, b) => a.category.compareTo(b.category));
        return items;
      }).handleError((_) => const <MenuItem>[]);
    } catch (_) {
      return Stream.value(const []);
    }
  }

  /// M2: List visible items by category (live stream)
  Stream<List<MenuItem>> watchByCategory(String category) {
    final col = _menuCol;
    if (col == null) return Stream.value(const []);
    try {
      return col.snapshots().map((s) => s.docs
          .map(MenuItem.fromFirestore)
          .where((item) => !item.isHidden && item.category == category)
          .toList()).handleError((_) => const <MenuItem>[]);
    } catch (_) {
      return Stream.value(const []);
    }
  }

  /// M3: Get single menu item by ID (with fallback to client memory/disk cache)
  Future<MenuItem> getItem(String itemId) async {
    final col = _menuCol;
    if (col == null) {
      final cached = _memoryCache.where((i) => i.id == itemId).firstOrNull;
      if (cached != null) return cached;
      throw NotFoundFailure('Menu item not found: $itemId');
    }
    try {
      final doc = await col.doc(itemId).get();
      if (!doc.exists) {
        final cached = _memoryCache.where((i) => i.id == itemId).firstOrNull;
        if (cached != null) return cached;
        throw NotFoundFailure('Menu item not found: $itemId');
      }
      return MenuItem.fromFirestore(doc);
    } catch (e) {
      final cached = _memoryCache.where((i) => i.id == itemId).firstOrNull;
      if (cached != null) return cached;
      if (e is NotFoundFailure) rethrow;
      throw NotFoundFailure('Menu item not found: $itemId');
    }
  }

  /// M4: Search menu items by query string (case-insensitive on name & category)
  Future<List<MenuItem>> searchMenu(String query) async {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];

    final col = _menuCol;
    if (col == null) return const [];

    final snapshot = await col.where('isHidden', isEqualTo: false).get();
    return snapshot.docs
        .map(MenuItem.fromFirestore)
        .where((item) =>
            item.name.toLowerCase().contains(q) ||
            item.category.toLowerCase().contains(q) ||
            item.description.toLowerCase().contains(q))
        .toList();
  }

  /// M5: Create item (Admin)
  Future<String> createItem(MenuItem item) async {
    final col = _menuCol;
    if (col == null) throw const ValidationFailure('Firestore is not initialized');
    try {
      final docRef = await col.add({
        ...item.toMap(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return docRef.id;
    } catch (e) {
      throw ValidationFailure('Failed to create menu item: $e');
    }
  }

  /// M6: Update item patch (Admin)
  Future<void> updateItem(String id, Map<String, dynamic> patch) async {
    final col = _menuCol;
    if (col == null) return;
    try {
      await col.doc(id).update({
        ...patch,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      throw ValidationFailure('Failed to update menu item: $e');
    }
  }

  /// M7: Toggle sold out (isAvailable) (Admin)
  Future<void> toggleSoldOut(String id, bool isAvailable) async {
    final col = _menuCol;
    if (col == null) return;
    try {
      await col.doc(id).update({
        'isAvailable': isAvailable,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      throw ValidationFailure('Failed to toggle sold out: $e');
    }
  }

  /// M8: Hide / unhide item (Admin)
  Future<void> toggleHidden(String id, bool isHidden) async {
    final col = _menuCol;
    if (col == null) return;
    try {
      await col.doc(id).update({
        'isHidden': isHidden,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      throw ValidationFailure('Failed to toggle hidden: $e');
    }
  }

  /// M9: Delete item (Admin)
  Future<void> deleteItem(String id) async {
    final col = _menuCol;
    if (col == null) return;
    try {
      await col.doc(id).delete();
    } catch (e) {
      throw ValidationFailure('Failed to delete menu item: $e');
    }
  }

  /// M10: Upload photo to Cloudinary (or bounded Data URI fallback) and update imageUrl in Firestore (Admin)
  Future<String> uploadPhoto(String id, Uint8List photoBytes, {String mimeType = 'image/jpeg'}) async {
    try {
      final imageUrl = await _cloudinary.uploadOrFallbackDataUri(
        photoBytes,
        filename: '$id.jpg',
        subfolder: 'menu',
        mimeType: mimeType,
      );
      if (firestore != null) {
        try {
          await updateItem(id, {'imageUrl': imageUrl});
        } catch (_) {
          // Item may not exist yet when creating a brand new menu item
        }
      }
      return imageUrl;
    } on AppException {
      rethrow;
    } catch (e) {
      throw ValidationFailure('Failed to upload photo: $e');
    }
  }

  /// M11: Clear imageUrl in Firestore (Admin)
  Future<void> deletePhoto(String id) async {
    try {
      await updateItem(id, {'imageUrl': null});
    } on AppException {
      rethrow;
    } catch (e) {
      throw ValidationFailure('Failed to delete photo: $e');
    }
  }

  /// M12: Update item stock level
  Future<void> updateStock(String id, int newStock) async {
    final col = _menuCol;
    final clamped = newStock < 0 ? 0 : newStock;
    if (col != null) {
      try {
        await col.doc(id).update({
          'stock': clamped,
          'isAvailable': clamped > 0,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } catch (e) {
        debugPrint('[Stock] Firestore stock update error: $e');
      }
    }
    final idx = _memoryCache.indexWhere((i) => i.id == id);
    if (idx != -1) {
      _memoryCache[idx] = _memoryCache[idx].copyWith(
        stock: clamped,
        isAvailable: clamped > 0,
      );
      saveToDiskCache(_memoryCache);
    }
  }

  /// Atomically decrements (on order placement) or restores (on cancel) menu stock.
  Future<void> adjustStockForItems(
    List<({String itemId, String name, int qty})> lines, {
    required bool decrement,
  }) async {
    if (lines.isEmpty) return;

    final qtyByItem = <String, ({String name, int qty})>{};
    for (final line in lines) {
      if (line.itemId.trim().isEmpty || line.qty <= 0) continue;
      final existing = qtyByItem[line.itemId];
      qtyByItem[line.itemId] = (
        name: existing?.name ?? line.name,
        qty: (existing?.qty ?? 0) + line.qty,
      );
    }
    if (qtyByItem.isEmpty) return;

    final fs = firestore;
    final col = _menuCol;
    if (fs != null && col != null) {
      final altCol = fs.collection('menu_items');
      try {
        // Return validation failure message instead of throwing inside the JS-bridged
        // transaction callback, preventing Web "Dart exception thrown from converted Future".
        final validationError = await fs.runTransaction<String?>((tx) async {
          final updates = <String, int>{};
          final altExists = <String, bool>{};

          for (final entry in qtyByItem.entries) {
            final snap = await tx.get(col.doc(entry.key));
            if (!snap.exists) continue;
            final data = snap.data() ?? {};
            final rawStock = data['stock'];
            // Match MenuItem.fromMap default (50) for legacy documents omitting 'stock'.
            final currentStock =
                rawStock == null ? 50 : (rawStock as num).toInt();
            final isAvailable = data['isAvailable'] as bool? ?? true;
            final isHidden = data['isHidden'] as bool? ?? false;

            if (decrement) {
              if (isHidden || !isAvailable || currentStock <= 0) {
                return '${entry.value.name} is sold out.';
              }
              if (currentStock < entry.value.qty) {
                return 'Only $currentStock ${entry.value.name} left in stock.';
              }
              updates[entry.key] = currentStock - entry.value.qty;
            } else {
              updates[entry.key] = currentStock + entry.value.qty;
            }

            final altSnap = await tx.get(altCol.doc(entry.key));
            altExists[entry.key] = altSnap.exists;
          }

          for (final entry in updates.entries) {
            final nextStock = entry.value < 0 ? 0 : entry.value;
            final patch = <String, dynamic>{
              'stock': nextStock,
              'isAvailable': nextStock > 0,
              'updatedAt': FieldValue.serverTimestamp(),
            };
            tx.update(col.doc(entry.key), patch);
            if (altExists[entry.key] == true) {
              tx.update(altCol.doc(entry.key), patch);
            }
          }
          return null;
        });

        if (validationError != null) {
          throw ValidationFailure(validationError);
        }
      } on AppException {
        rethrow;
      } catch (e) {
        final unwrapped = unwrapBoxedError(e);
        if (unwrapped is AppException) throw unwrapped;
        if (unwrapped is FirebaseException) {
          if (unwrapped.code == 'permission-denied') {
            throw PermissionFailure(
              'Database permission denied while updating stock: ${unwrapped.message ?? unwrapped.code}',
            );
          }
          throw ValidationFailure(
            'Failed while updating stock: ${unwrapped.message ?? unwrapped.code}',
          );
        }
        throw ValidationFailure(formatErrorMessage(unwrapped));
      }
    }

    var cacheChanged = false;
    for (final entry in qtyByItem.entries) {
      final idx = _memoryCache.indexWhere((i) => i.id == entry.key);
      if (idx == -1) continue;
      final item = _memoryCache[idx];
      final nextStock = decrement
          ? (item.stock - entry.value.qty).clamp(0, 1 << 30)
          : item.stock + entry.value.qty;
      _memoryCache[idx] = item.copyWith(
        stock: nextStock,
        isAvailable: nextStock > 0,
      );
      cacheChanged = true;
    }
    if (cacheChanged) {
      saveToDiskCache(_memoryCache);
    }
  }
}
