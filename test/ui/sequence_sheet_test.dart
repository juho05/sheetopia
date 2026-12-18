/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/ui/score/chrome/sequence_sheet.dart';

void main() {
  const itemCount = 40;
  const currentIndex = 30;

  late ValueNotifier<int> shownIndex;

  Future<List<int>> openSheet(
    WidgetTester tester, {
    int count = itemCount,
    int current = currentIndex,
    double width = 800,
  }) async {
    tester.view.physicalSize = Size(width, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    shownIndex = ValueNotifier(current);
    addTearDown(shownIndex.dispose);
    final selected = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => SequenceSheet.show(
                  context,
                  changes: shownIndex,
                  title: () => "Setlist",
                  items: () => [
                    for (var i = 0; i < count; i++)
                      SequenceSheetItem(
                        score: null,
                        title: "Item $i",
                        playable: true,
                      ),
                  ],
                  currentIndex: () => shownIndex.value,
                  onSelect: selected.add,
                ),
                child: const Text("open"),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text("open"));
    await tester.pumpAndSettle();
    return selected;
  }

  Finder item(Object index) => find.text("Item $index").hitTestable();

  bool isGrid(WidgetTester tester) =>
      find.byType(SliverGrid).evaluate().isNotEmpty;

  testWidgets("starts collapsed as a row centered on the current item", (
    tester,
  ) async {
    await openSheet(tester);
    expect(isGrid(tester), isFalse);
    expect(item(currentIndex), findsOneWidget);
    expect(find.byIcon(Symbols.keyboard_arrow_up), findsOneWidget);
  });

  testWidgets("the highlight follows the current item", (tester) async {
    await openSheet(tester, current: 0);
    bool highlighted(int index) => tester
        .widget<SequenceSheetTile>(
          find.ancestor(
            of: item(index),
            matching: find.byType(SequenceSheetTile),
          ),
        )
        .current;
    expect(highlighted(0), isTrue);

    shownIndex.value = 1;
    await tester.pumpAndSettle();

    expect(highlighted(0), isFalse);
    expect(highlighted(1), isTrue);
  });

  testWidgets("sheet shrinks to its entries within the width limits", (
    tester,
  ) async {
    final sheet = find
        .descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(Material),
        )
        .first;
    double sheetWidth() => tester.getSize(sheet).width;
    Future<void> close() async {
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
    }

    await openSheet(tester, count: 1, current: 0, width: 1400);
    expect(sheetWidth(), 32 + SequenceSheet.minimumWidthEntries * 132 - 12);
    await close();

    await openSheet(tester, count: 5, current: 0, width: 1400);
    expect(sheetWidth(), 680);
    await tester.tap(find.byIcon(Symbols.keyboard_arrow_up));
    await tester.pumpAndSettle();
    final lastTile = find.ancestor(
      of: item(4),
      matching: find.byType(SequenceSheetTile),
    );
    expect(tester.getTopRight(lastTile).dx, tester.getTopRight(sheet).dx - 16);
    await close();

    await openSheet(tester, count: 40, current: 0, width: 1400);
    expect(sheetWidth(), SequenceSheet.maximumWidth);
    final eighth = tester.getRect(
      find.ancestor(
        of: find.text("Item 7"),
        matching: find.byType(SequenceSheetTile),
      ),
    );
    final visible = (tester.getTopRight(sheet).dx - eighth.left) / eighth.width;
    expect(visible, inInclusiveRange(1 / 3, 1 / 2));
  });

  testWidgets("row stays at the start while the current item is visible", (
    tester,
  ) async {
    await openSheet(tester, current: 2);
    final first = find.ancestor(
      of: item(0),
      matching: find.byType(SequenceSheetTile),
    );
    expect(
      tester.getTopLeft(first).dx,
      tester.getTopLeft(find.text("Setlist")).dx,
    );
  });

  testWidgets("the row is never remounted while switching modes", (
    tester,
  ) async {
    await openSheet(tester, current: 2);
    final row = find.byWidgetPredicate(
      (widget) =>
          widget is Scrollable && widget.axisDirection == AxisDirection.right,
      skipOffstage: false,
    );
    final state = tester.state(row);

    final gesture = await tester.startGesture(
      tester.getCenter(find.text("Setlist")),
    );
    await gesture.moveBy(const Offset(0, -20));
    await gesture.moveBy(const Offset(0, -50));
    await tester.pump();
    expect(tester.state(row), same(state));

    await gesture.moveBy(const Offset(0, -500));
    await tester.pump();
    expect(tester.state(row), same(state));
    await gesture.up();
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Symbols.keyboard_arrow_down));
    await tester.pumpAndSettle();
    expect(isGrid(tester), isFalse);
    expect(tester.state(row), same(state));
  });

  testWidgets("button expands to a grid showing the current item", (
    tester,
  ) async {
    final selected = await openSheet(tester);
    final collapsedTop = tester.getTopLeft(find.text("Setlist")).dy;

    await tester.tap(find.byIcon(Symbols.keyboard_arrow_up));
    await tester.pumpAndSettle();

    expect(isGrid(tester), isTrue);
    expect(tester.getTopLeft(find.text("Setlist")).dy, lessThan(collapsedTop));
    expect(find.byIcon(Symbols.keyboard_arrow_down), findsOneWidget);
    final current = item(currentIndex);
    expect(current, findsOneWidget);
    expect(tester.getBottomLeft(current).dy, lessThan(1200));

    await tester.tap(current);
    await tester.pumpAndSettle();
    expect(selected, [currentIndex]);
  });

  testWidgets("tiles keep their size and gap in both modes", (tester) async {
    await openSheet(tester);
    Rect tile(int index) => tester.getRect(
      find.ancestor(of: item(index), matching: find.byType(SequenceSheetTile)),
    );
    final rowGap = tile(currentIndex + 1).left - tile(currentIndex).right;
    final rowWidth = tile(currentIndex).width;

    await tester.tap(find.byIcon(Symbols.keyboard_arrow_up));
    await tester.pumpAndSettle();
    expect(tile(currentIndex).top, tile(currentIndex + 1).top);
    expect(tile(currentIndex + 1).left - tile(currentIndex).right, rowGap);
    expect(tile(currentIndex).width, rowWidth);
  });

  testWidgets("a short sequence does not move when expanding", (tester) async {
    await openSheet(tester, count: 3, current: 1);
    Rect tile(int index) => tester.getRect(
      find.ancestor(of: item(index), matching: find.byType(SequenceSheetTile)),
    );
    List<Offset> positions() {
      final title = tester.getTopLeft(find.text("Setlist"));
      return [for (var i = 0; i < 3; i++) tile(i).topLeft - title];
    }

    final before = positions();
    final rowHeight = tile(0).height;

    await tester.tap(find.byIcon(Symbols.keyboard_arrow_up));
    await tester.pumpAndSettle();
    expect(positions(), before);
    expect(tile(0).width, SequenceSheetTile.thumbnailWidth);
    expect(tile(0).height, lessThan(rowHeight));
  });

  testWidgets("collapse button returns to the row as it was", (tester) async {
    await openSheet(tester);
    final current = item(currentIndex);
    final before = tester.getTopLeft(current);
    await tester.tap(find.byIcon(Symbols.keyboard_arrow_up));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Symbols.keyboard_arrow_down));
    await tester.pumpAndSettle();
    expect(isGrid(tester), isFalse);
    expect(find.byIcon(Symbols.keyboard_arrow_up), findsOneWidget);
    expect(tester.getTopLeft(current), before);
  });

  testWidgets("collapsed height stays fixed when the window is resized", (
    tester,
  ) async {
    await openSheet(tester);
    double height() =>
        tester.view.physicalSize.height -
        tester.getTopLeft(find.text("Setlist")).dy;
    final collapsed = height();

    await tester.tap(find.byIcon(Symbols.keyboard_arrow_up));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Symbols.keyboard_arrow_down));
    await tester.pumpAndSettle();

    for (final windowHeight in [800.0, 1600.0]) {
      tester.view.physicalSize = Size(800, windowHeight);
      await tester.pumpAndSettle();
      expect(height(), closeTo(collapsed, 1));
      expect(isGrid(tester), isFalse);
    }
  });

  testWidgets("expanded sheet collapses when the window gets too low", (
    tester,
  ) async {
    await openSheet(tester);
    await tester.tap(find.byIcon(Symbols.keyboard_arrow_up));
    await tester.pumpAndSettle();

    tester.view.physicalSize = const Size(800, 250);
    await tester.pumpAndSettle();
    expect(isGrid(tester), isFalse);
    expect(find.byIcon(Symbols.keyboard_arrow_up), findsNothing);
    expect(find.byIcon(Symbols.keyboard_arrow_down), findsNothing);
  });

  testWidgets("dragging the header up expands", (tester) async {
    await openSheet(tester);
    await tester.timedDrag(
      find.text("Setlist"),
      const Offset(0, -600),
      const Duration(seconds: 1),
    );
    await tester.pumpAndSettle();
    expect(isGrid(tester), isTrue);
    expect(find.byIcon(Symbols.keyboard_arrow_down), findsOneWidget);
    expect(item(currentIndex), findsOneWidget);
  });

  testWidgets("dragging the header down collapses a scrolled grid", (
    tester,
  ) async {
    await openSheet(tester);
    await tester.tap(find.byIcon(Symbols.keyboard_arrow_up));
    await tester.pumpAndSettle();
    final expandedTop = tester.getTopLeft(find.text("Setlist")).dy;

    await tester.timedDrag(
      find.text("Setlist"),
      const Offset(0, 150),
      const Duration(milliseconds: 500),
    );
    await tester.pump();
    expect(
      tester.getTopLeft(find.text("Setlist")).dy,
      greaterThan(expandedTop + 100),
    );

    await tester.timedDrag(
      find.text("Setlist"),
      const Offset(0, 500),
      const Duration(seconds: 1),
    );
    await tester.pumpAndSettle();
    expect(isGrid(tester), isFalse);
    expect(item(currentIndex), findsOneWidget);
  });

  testWidgets("flinging the expanded header down collapses", (tester) async {
    await openSheet(tester);
    await tester.tap(find.byIcon(Symbols.keyboard_arrow_up));
    await tester.pumpAndSettle();
    await tester.fling(find.text("Setlist"), const Offset(0, 100), 1500);
    await tester.pumpAndSettle();
    expect(isGrid(tester), isFalse);
    expect(find.text("Setlist"), findsOneWidget);
  });

  testWidgets("dragging the header down from collapsed dismisses", (
    tester,
  ) async {
    await openSheet(tester);
    await tester.timedDrag(
      find.text("Setlist"),
      const Offset(0, 250),
      const Duration(seconds: 1),
    );
    await tester.pumpAndSettle();
    expect(find.text("Setlist"), findsNothing);
  });

  testWidgets("dragging the row down dismisses", (tester) async {
    await openSheet(tester);
    await tester.fling(item(currentIndex), const Offset(0, 200), 1500);
    await tester.pumpAndSettle();
    expect(find.text("Setlist"), findsNothing);
  });

  Future<ValueNotifier<int>> openFollowingSheet(
    WidgetTester tester, {
    required int current,
  }) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final notifier = ValueNotifier(current);
    addTearDown(notifier.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => SequenceSheet.showModal(
                  context,
                  itemCount: itemCount,
                  builder: (context) => ValueListenableBuilder(
                    valueListenable: notifier,
                    builder: (context, current, _) => SequenceSheet(
                      title: "Pages",
                      itemCount: itemCount,
                      currentIndex: current,
                      itemBuilder: (context, index) => SequenceSheetTile(
                        label: "Item $index",
                        current: index == current,
                        onTap: () {},
                        thumbnail: const SizedBox(
                          width: SequenceSheetTile.thumbnailWidth,
                          height: SequenceSheetTile.thumbnailHeight,
                        ),
                      ),
                    ),
                  ),
                ),
                child: const Text("open"),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text("open"));
    await tester.pumpAndSettle();
    return notifier;
  }

  testWidgets("the row follows the current item", (tester) async {
    final current = await openFollowingSheet(tester, current: 0);
    final firstLeft = tester.getTopLeft(item(0)).dx;

    current.value = 1;
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(item(0)).dx, firstLeft);

    current.value = 30;
    await tester.pumpAndSettle();
    expect(item(30), findsOneWidget);

    current.value = 0;
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(item(0)).dx, firstLeft);
  });

  testWidgets("the grid follows the current item", (tester) async {
    final current = await openFollowingSheet(tester, current: 0);
    await tester.tap(find.byIcon(Symbols.keyboard_arrow_up));
    await tester.pumpAndSettle();
    expect(item(39), findsNothing);

    current.value = 39;
    await tester.pumpAndSettle();

    expect(item(39), findsOneWidget);
    expect(isGrid(tester), isTrue);
  });
}
