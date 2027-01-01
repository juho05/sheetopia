/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/utils/fractional_index.dart';
import 'package:sheetopia/utils/list_positions.dart';

void main() {
  List<ListEntry> apply(
    List<ListEntry> entries,
    Map<String, String> positions,
  ) =>
      {
          for (final entry in entries) entry.id: entry.position,
          ...positions,
        }.entries.map((e) => (id: e.key, position: e.value)).toList()
        ..sort((a, b) {
          final order = a.position.compareTo(b.position);
          return order != 0 ? order : a.id.compareTo(b.id);
        });

  String ids(List<ListEntry> entries) => entries.map((e) => e.id).join();

  final entries = [
    for (final (i, position) in keysAfter(null, 4).indexed)
      (id: "abcd"[i], position: position),
  ];

  for (final (id, after, expected) in [
    ("d", null, "dabc"),
    ("d", "a", "adbc"),
    ("a", "d", "bcda"),
    ("a", "b", "bacd"),
    ("b", "a", "abcd"),
    ("a", "deleted", "bcda"),
    ("x", "b", "abxcd"),
  ]) {
    test("$id after $after writes one position", () {
      final positions = positionsToMove(entries, id: id, after: after);
      expect(positions.keys, [id]);
      expect(ids(apply(entries, positions)), expected);
    });
  }

  test("the first entry of a list", () {
    for (final after in [null, "deleted"]) {
      expect(positionsToMove([], id: "a", after: after), {"a": "a0"});
    }
  });

  test("equal positions make room up to the next different one", () {
    final entries = [
      (id: "a", position: "a0"),
      for (final id in ["b", "c", "d", "e"]) (id: id, position: "a1"),
      (id: "f", position: "a2"),
    ];
    final positions = positionsToMove(entries, id: "f", after: "c");
    expect(positions.keys, ["f", "d", "e"]);
    expect(ids(apply(entries, positions)), "abcfde");

    // there is room before the first and after the last of them
    for (final (after, expected) in [("a", "axbcdef"), ("e", "abcdexf")]) {
      final positions = positionsToMove(entries, id: "x", after: after);
      expect(positions.keys, ["x"]);
      expect(ids(apply(entries, positions)), expected);
    }
  });

  test("any series of moves ends in the order of the screen", () {
    for (var seed = 0; seed < 300; seed++) {
      final random = Random(seed);
      var next = 0;
      var stored = <ListEntry>[];
      for (var step = 0; step < 30; step++) {
        final shown = [for (final entry in stored) entry.id];
        final id = shown.isEmpty || random.nextInt(3) == 0
            ? "${next++}"
            : shown.removeAt(random.nextInt(shown.length));
        final index = random.nextInt(shown.length + 1);
        final after = index == 0 ? null : shown[index - 1];
        shown.insert(index, id);
        stored = apply(stored, positionsToMove(stored, id: id, after: after));
        expect([for (final entry in stored) entry.id], shown);

        // another device used the same position
        if (random.nextBool()) {
          final same = stored[random.nextInt(stored.length)].position;
          stored = apply(stored, {"${next++}": same});
        }
      }
    }
  });
}
