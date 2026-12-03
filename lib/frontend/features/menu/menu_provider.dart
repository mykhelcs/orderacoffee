import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:orderacoffee/backend/seed/seed_menu_data.dart';
import 'package:orderacoffee/backend/models/menu_item.dart';
import 'package:orderacoffee/backend/repositories/menu_repository.dart';
import '../auth/auth_provider.dart';

// ─── Production Repository Provider ──────────────────────────────────────────

final menuRepositoryProvider = Provider<MenuRepository>((ref) {
  return MenuRepository();
});

// ─── Menu Stream (Customer Visible Items) ────────────────────────────────────

final menuStreamProvider = StreamProvider<List<MenuItem>>((ref) {
  final repo = ref.watch(menuRepositoryProvider);
  repo.seedIfEmpty();
  return repo.watchMenu().map((items) {
    if (items.isEmpty) {
      return kDefaultMenuItems;
    }
    return items;
  }).handleError((_) => kDefaultMenuItems);
});

// ─── All Menu Stream (Admin Catalog including Hidden Items) ──────────────────

final allMenuStreamProvider = StreamProvider<List<MenuItem>>((ref) {
  final repo = ref.watch(menuRepositoryProvider);
  return repo.watchAllMenu().map((items) {
    if (items.isEmpty) {
      return kDefaultMenuItems;
    }
    return items;
  }).handleError((_) => kDefaultMenuItems);
});

// ─── Filter & Pagination State ───────────────────────────────────────────────

const int kMenuPageSize = 8;

class MenuFilterState {
  const MenuFilterState({
    this.category = 'All',
    this.query = '',
    this.page = 1,
  });

  final String category;
  final String query;
  final int page;

  MenuFilterState copyWith({String? category, String? query, int? page}) {
    return MenuFilterState(
      category: category ?? this.category,
      query: query ?? this.query,
      page: page ?? this.page,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MenuFilterState &&
          runtimeType == other.runtimeType &&
          category == other.category &&
          query == other.query &&
          page == other.page;

  @override
  int get hashCode => Object.hash(category, query, page);
}

class MenuFilterNotifier extends StateNotifier<MenuFilterState> {
  MenuFilterNotifier() : super(const MenuFilterState());

  void setCategory(String cat) =>
      state = state.copyWith(category: cat, page: 1);

  void setQuery(String q) => state = state.copyWith(query: q, page: 1);

  void setPage(int page) =>
      state = state.copyWith(page: page < 1 ? 1 : page);

  void reset() => state = const MenuFilterState();
}

final menuFilterProvider =
    StateNotifierProvider<MenuFilterNotifier, MenuFilterState>(
        (ref) => MenuFilterNotifier());

// ─── Filtered & Paginated Menu ───────────────────────────────────────────────

final filteredMenuProvider = Provider<List<MenuItem>>((ref) {
  final menuAsync = ref.watch(menuStreamProvider);
  final items = menuAsync.when(
    data: (data) => data.isNotEmpty ? data : kDefaultMenuItems,
    loading: () => kDefaultMenuItems,
    error: (_, __) => kDefaultMenuItems,
  );
  final filter = ref.watch(menuFilterProvider);
  final favorites =
      ref.watch(authProvider).profile?.favorites ?? const <String>[];

  return items.where((item) {
    final bool catOk;
    if (filter.category == 'All') {
      catOk = true;
    } else if (filter.category == 'Favorites') {
      catOk = favorites.contains(item.id);
    } else {
      catOk = item.category == filter.category;
    }

    final q = filter.query.toLowerCase();
    final qOk = q.isEmpty ||
        item.name.toLowerCase().contains(q) ||
        item.category.toLowerCase().contains(q) ||
        item.description.toLowerCase().contains(q);
    return catOk && qOk;
  }).toList();
});

class PaginatedMenuPage {
  const PaginatedMenuPage({
    required this.items,
    required this.currentPage,
    required this.totalPages,
    required this.totalItems,
    required this.pageSize,
    required this.startItemIndex,
    required this.endItemIndex,
  });

  final List<MenuItem> items;
  final int currentPage;
  final int totalPages;
  final int totalItems;
  final int pageSize;
  final int startItemIndex;
  final int endItemIndex;
}

/// Deterministically slices [source] into a 1-based page of size [pageSize].
PaginatedMenuPage paginateMenuItems(
  List<MenuItem> source, {
  required int page,
  int pageSize = kMenuPageSize,
}) {
  final safePageSize = pageSize < 1 ? kMenuPageSize : pageSize;
  final totalItems = source.length;
  if (totalItems == 0) {
    return PaginatedMenuPage(
      items: const <MenuItem>[],
      currentPage: 1,
      totalPages: 1,
      totalItems: 0,
      pageSize: safePageSize,
      startItemIndex: 0,
      endItemIndex: 0,
    );
  }

  final totalPages = (totalItems + safePageSize - 1) ~/ safePageSize;
  final currentPage = page.clamp(1, totalPages);
  final startOffset = (currentPage - 1) * safePageSize;
  final endOffset = (startOffset + safePageSize).clamp(0, totalItems);

  return PaginatedMenuPage(
    items: source.sublist(startOffset, endOffset),
    currentPage: currentPage,
    totalPages: totalPages,
    totalItems: totalItems,
    pageSize: safePageSize,
    startItemIndex: startOffset + 1,
    endItemIndex: endOffset,
  );
}

final paginatedMenuProvider = Provider<PaginatedMenuPage>((ref) {
  final filtered = ref.watch(filteredMenuProvider);
  final page = ref.watch(menuFilterProvider.select((f) => f.page));
  return paginateMenuItems(filtered, page: page);
});
