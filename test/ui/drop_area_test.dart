/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/ui/common/drop_area.dart';

void main() {
  late List<String> drops;
  late int cacheClears;
  late GoRouter router;

  Widget dropArea(String name) => DropArea(
    onDrop: (files) => drops.add(name),
    child: const SizedBox.expand(),
  );

  Widget page(String name) => Scaffold(body: dropArea(name));

  setUp(() {
    drops = [];
    cacheClears = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel("desktop_drop"), (
          call,
        ) async {
          if (call.method == "clearReceivingCache") cacheClears++;
          return null;
        });
    router = GoRouter(
      routes: [
        GoRoute(
          path: "/",
          builder: (context, state) => page("home"),
          routes: [
            GoRoute(
              path: "exercises",
              builder: (context, state) => page("exercises"),
              routes: [
                GoRoute(
                  path: "create",
                  builder: (context, state) =>
                      Scaffold(body: _Later(child: dropArea("create"))),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  });

  tearDown(() => router.dispose());

  Future<void> drop(WidgetTester tester) async {
    const codec = StandardMethodCodec();
    Future<void> send(String method, Object args) =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          "desktop_drop",
          codec.encodeMethodCall(MethodCall(method, args)),
          (_) {},
        );
    await send("entered", [100.0, 100.0]);
    await tester.pump();
    await send("performOperation_linux", [
      "file:///tmp/a.pdf",
      [100.0, 100.0],
    ]);
    await tester.pump();
    await tester.idle();
  }

  Future<void> pumpRouter(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
  }

  testWidgets("a page below that was never shown doesn't block drops", (
    tester,
  ) async {
    await pumpRouter(tester);
    router.go("/exercises/create");
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));

    await drop(tester);

    expect(drops, ["create"]);
  });

  testWidgets("a page below doesn't block drops after a choice dialog", (
    tester,
  ) async {
    await pumpRouter(tester);
    final context = tester.element(find.byType(DropArea));
    final choice = showDialog<bool>(
      context: context,
      builder: (context) => const AlertDialog(content: Text("choice")),
    );
    await tester.pumpAndSettle();
    Navigator.of(context).pop(true);
    await choice;
    router.go("/exercises/create");
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));

    await drop(tester);

    expect(drops, ["create"]);
  });

  testWidgets("the page below gets drops again once it is current", (
    tester,
  ) async {
    await pumpRouter(tester);
    router.go("/exercises/create");
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    router.pop();
    await tester.pumpAndSettle();

    await drop(tester);

    expect(drops, ["exercises"]);
  });

  testWidgets("drops are ignored while a dialog is open", (tester) async {
    await pumpRouter(tester);
    showDialog(
      context: tester.element(find.byType(DropArea)),
      builder: (context) => const AlertDialog(content: Text("dialog")),
    );
    await tester.pumpAndSettle();

    await drop(tester);

    expect(drops, isEmpty);
    expect(cacheClears, 1);
  });

  testWidgets("a page below doesn't clear an accepted drop", (tester) async {
    await pumpRouter(tester);
    router.go("/exercises");
    await tester.pumpAndSettle();

    await drop(tester);

    expect(drops, ["exercises"]);
    expect(cacheClears, 0);
  });
}

class _Later extends StatefulWidget {
  final Widget child;

  const _Later({required this.child});

  @override
  State<_Later> createState() => _LaterState();
}

class _LaterState extends State<_Later> {
  bool _built = false;

  @override
  void initState() {
    super.initState();
    Future.delayed(
      const Duration(seconds: 2),
      () => mounted ? setState(() => _built = true) : null,
    );
  }

  @override
  Widget build(BuildContext context) =>
      _built ? widget.child : const SizedBox();
}
