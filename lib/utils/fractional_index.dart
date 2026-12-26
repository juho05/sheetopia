/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

const _digits =
    "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";

const _first = "a0";

String keyBetween(String? before, String? after) {
  if (before != null && after != null && before.compareTo(after) >= 0) {
    throw ArgumentError("$before is not before $after");
  }
  if (before == null && after == null) return _first;

  if (before == null) {
    final whole = _wholeOf(after!);
    if (whole.length < after.length) return whole;
    return _decrement(whole) ??
        (throw ArgumentError.value(after, "after", "is the first position"));
  }

  final whole = _wholeOf(before);
  final fraction = before.substring(whole.length);
  if (after == null) {
    return _increment(whole) ?? whole + _between(fraction, null);
  }

  final wholeAfter = _wholeOf(after);
  if (whole == wholeAfter) {
    return whole + _between(fraction, after.substring(whole.length));
  }
  final next = _increment(whole);
  return next != null && next.compareTo(after) < 0
      ? next
      : whole + _between(fraction, null);
}

List<String> keysAfter(String? before, int count) {
  final keys = <String>[];
  for (var i = 0; i < count; i++) {
    keys.add(before = keyBetween(before, null));
  }
  return keys;
}

String _wholeOf(String key) {
  final head = key.codeUnitAt(0);
  final digits = switch (head) {
    >= 0x61 && <= 0x7a => head - 0x61 + 1, // a-z
    >= 0x41 && <= 0x5a => 0x5a - head + 1, // A-Z
    _ => throw ArgumentError.value(key, "key", "not a position"),
  };
  if (key.length < digits + 1) {
    throw ArgumentError.value(key, "key", "not a position");
  }
  return key.substring(0, digits + 1);
}

/// null after the greatest whole number this format can write, z and 26 digits
String? _increment(String whole) {
  final digits = whole.substring(1).split("");
  for (var i = digits.length - 1; i >= 0; i--) {
    final next = _digits.indexOf(digits[i]) + 1;
    if (next < _digits.length) {
      digits[i] = _digits[next];
      return whole[0] + digits.join();
    }
    digits[i] = _digits[0];
  }
  if (whole[0] == "z") return null;
  if (whole[0] == "Z") return _first;
  final head = String.fromCharCode(whole.codeUnitAt(0) + 1);
  final count = head.compareTo("a") >= 0
      ? digits.length + 1
      : digits.length - 1;
  return head + _digits[0] * count;
}

/// null before the smallest whole number this format can write, A and 26 digits
String? _decrement(String whole) {
  final digits = whole.substring(1).split("");
  for (var i = digits.length - 1; i >= 0; i--) {
    final previous = _digits.indexOf(digits[i]) - 1;
    if (previous >= 0) {
      digits[i] = _digits[previous];
      return whole[0] + digits.join();
    }
    digits[i] = _digits[_digits.length - 1];
  }
  if (whole[0] == "A") return null;
  final last = _digits[_digits.length - 1];
  if (whole[0] == "a") return "Z$last";
  final head = String.fromCharCode(whole.codeUnitAt(0) - 1);
  final count = head.compareTo("a") >= 0
      ? digits.length - 1
      : digits.length + 1;
  return head + last * count;
}

/// A fraction between [before] and [after] (null: 1). Never ends with a zero, so
/// that there is always room before it.
String _between(String before, String? after) {
  if (after != null) {
    var common = 0;
    while (common < after.length &&
        (common < before.length ? before[common] : _digits[0]) ==
            after[common]) {
      common++;
    }
    if (common > 0) {
      return after.substring(0, common) +
          _between(
            common < before.length ? before.substring(common) : "",
            after.substring(common),
          );
    }
  }

  final low = before.isEmpty ? 0 : _digits.indexOf(before[0]);
  final high = after == null ? _digits.length : _digits.indexOf(after[0]);
  if (high - low > 1) return _digits[(low + high) ~/ 2];
  if (after != null && after.length > 1) return after[0];
  return _digits[low] +
      _between(before.isEmpty ? "" : before.substring(1), null);
}
