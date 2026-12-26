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

void main() {
  test("the first positions", () {
    expect(keysAfter(null, 3), ["a0", "a1", "a2"]);
    expect(keyBetween(null, "a0"), "Zz");
    expect(keyBetween("a0", "a1"), "a0V");
    expect(keysAfter("a5", 0), isEmpty);
  });

  test("appended positions stay ordered and short", () {
    final keys = keysAfter(null, 5000);
    expect(keys, [...keys]..sort());
    expect(keys.toSet(), hasLength(5000));
    expect(keys.last.length, lessThanOrEqualTo(4));
  });

  test("a new position is always between its neighbours", () {
    for (var seed = 0; seed < 50; seed++) {
      final random = Random(seed);
      final keys = <String>[];
      for (var i = 0; i < 300; i++) {
        // often at the same place, which makes the keys longer
        final at = random.nextInt(3) == 0
            ? random.nextInt(keys.length + 1)
            : keys.length ~/ 2;
        final before = at == 0 ? null : keys[at - 1];
        final after = at == keys.length ? null : keys[at];
        final key = keyBetween(before, after);
        if (before != null) expect(key.compareTo(before), greaterThan(0));
        if (after != null) expect(key.compareTo(after), lessThan(0));
        keys.insert(at, key);
      }
    }
  });

  test("positions can always be added before the first", () {
    var first = "a0";
    for (var i = 0; i < 5000; i++) {
      final key = keyBetween(null, first);
      expect(key.compareTo(first), lessThan(0));
      first = key;
    }
  });

  test("neighbours in the wrong order are refused", () {
    expect(() => keyBetween("a1", "a0"), throwsArgumentError);
    expect(() => keyBetween("a1", "a1"), throwsArgumentError);
    expect(() => keyBetween("0", null), throwsArgumentError);
  });
}
