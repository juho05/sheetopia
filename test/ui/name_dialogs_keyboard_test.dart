/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/ui/common/name_dialog.dart';
import 'package:sheetopia/ui/score/chrome/bookmark_dialog.dart';

void main() {
  Future<void> openOnLandscapePhoneWithKeyboard(
    WidgetTester tester,
    void Function(BuildContext context) open,
  ) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) =>
            // ignore: deprecated_member_use
            MaterialUiCompatibilityBridge(child: child!),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => open(context),
              child: const Text("open"),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text("open"));
    await tester.pumpAndSettle();
  }

  testWidgets("bookmark dialog fits above the keyboard", (tester) async {
    await openOnLandscapePhoneWithKeyboard(
      tester,
      (context) => BookmarkDialog.show(context, page: 0),
    );

    expect(tester.takeException(), isNull);
    await tester.tap(find.text("Save"));
    await tester.pumpAndSettle();
    expect(find.byType(BookmarkDialog), findsNothing);
  });

  testWidgets("name dialog with an error fits above the keyboard", (
    tester,
  ) async {
    await openOnLandscapePhoneWithKeyboard(
      tester,
      (context) => NameDialog.show(
        context,
        title: "New setlist",
        confirmLabel: "Create",
        validate: (name) => "A setlist with this name already exists",
      ),
    );
    await tester.enterText(find.byType(TextField), "Recital");
    await tester.pumpAndSettle();

    expect(find.text("A setlist with this name already exists"), findsOne);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text("Cancel"));
    await tester.pumpAndSettle();
    expect(find.byType(NameDialog), findsNothing);
  });
}
