import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orderacoffee/backend/seed/seed_menu_data.dart';
import 'package:orderacoffee/frontend/features/menu/menu_provider.dart';
import 'package:orderacoffee/frontend/features/menu/menu_screen.dart';
import 'package:orderacoffee/frontend/widgets/item_card.dart';

void main() {
  group('Menu Pagination Unit & Widget Tests', () {
    test('paginateMenuItems slices deterministically and clamps out-of-range pages', () {
      final page1 = paginateMenuItems(kDefaultMenuItems, page: 1, pageSize: 8);
      expect(page1.currentPage, 1);
      expect(page1.totalPages, 5); // ceil(37 / 8) = 5
      expect(page1.totalItems, 37);
      expect(page1.items.length, 8);
      expect(page1.startItemIndex, 1);
      expect(page1.endItemIndex, 8);
      expect(page1.items.first.id, kDefaultMenuItems.first.id);

      final lastPage = paginateMenuItems(kDefaultMenuItems, page: 99, pageSize: 8);
      expect(lastPage.currentPage, 5);
      expect(lastPage.items.length, 5); // 37 - 32 = 5
      expect(lastPage.startItemIndex, 33);
      expect(lastPage.endItemIndex, 37);

      final emptyPage = paginateMenuItems(const [], page: 2, pageSize: 8);
      expect(emptyPage.currentPage, 1);
      expect(emptyPage.totalPages, 1);
      expect(emptyPage.totalItems, 0);
      expect(emptyPage.items, isEmpty);
      expect(emptyPage.startItemIndex, 0);
      expect(emptyPage.endItemIndex, 0);
    });

    test('MenuFilterNotifier resets page to 1 when changing category or search query', () {
      final notifier = MenuFilterNotifier();
      notifier.setPage(3);
      expect(notifier.state.page, 3);

      notifier.setCategory('Hot Coffee');
      expect(notifier.state.category, 'Hot Coffee');
      expect(notifier.state.page, 1);

      notifier.setPage(2);
      expect(notifier.state.page, 2);

      notifier.setQuery('latte');
      expect(notifier.state.query, 'latte');
      expect(notifier.state.page, 1);
    });

    testWidgets('MenuScreen renders 8 items per page with numbered pagination controls and no overflow at 360x640', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final overflowErrors = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        if (details.exceptionAsString().contains('RenderFlex overflowed')) {
          overflowErrors.add(details);
        }
        originalOnError?.call(details);
      };
      addTearDown(() => FlutterError.onError = originalOnError);

      final container = ProviderContainer(
        overrides: [
          menuStreamProvider.overrideWith((ref) => Stream.value(kDefaultMenuItems)),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(body: MenuScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Scroll down to Full Menu header on compact 360x640 viewport
      await tester.scrollUntilVisible(
        find.text('Showing 1–8 of 37'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Showing 1–8 of 37'), findsOneWidget);
      expect(container.read(paginatedMenuProvider).items.length, 8);
      expect(find.text(kDefaultMenuItems[0].name), findsWidgets);
      expect(find.text(kDefaultMenuItems[8].name), findsNothing);

      // Scroll down to pagination bar & tap page 2
      final page2Button = find.byKey(const Key('menu_page_2'));
      await tester.scrollUntilVisible(
        page2Button,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(page2Button);
      await tester.pumpAndSettle();

      expect(container.read(menuFilterProvider).page, 2);
      await tester.scrollUntilVisible(
        find.text('Showing 9–16 of 37'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Showing 9–16 of 37'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text(kDefaultMenuItems[8].name),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text(kDefaultMenuItems[8].name), findsOneWidget);
      expect(overflowErrors, isEmpty);
    });

    testWidgets('MenuScreen renders exactly 8 ItemCards on Page 1 and 5 ItemCards on Page 5', (tester) async {
      tester.view.physicalSize = const Size(600, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final container = ProviderContainer(
        overrides: [
          menuStreamProvider.overrideWith((ref) => Stream.value(kDefaultMenuItems)),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(body: MenuScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ItemCard), findsNWidgets(8));

      await tester.tap(find.byKey(const Key('menu_page_5')));
      await tester.pumpAndSettle();
      expect(find.text('Showing 33–37 of 37'), findsOneWidget);
      expect(find.byType(ItemCard), findsNWidgets(5));
    });
  });
}
