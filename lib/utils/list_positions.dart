/*
 * Copyright 2025-2027 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:collection/collection.dart';
import 'package:sheetopia/utils/fractional_index.dart';

typedef ListEntry = ({String id, String position});

/// The positions to write so that the entry [id] follows the entry [after] or is the first if it's null.
/// If [after] is not in the list any more it comes last.
/// [entries] has to be in order.
Map<String, String> positionsToMove(
  List<ListEntry> entries, {
  required String id,
  required String? after,
}) {
  final others = entries.where((entry) => entry.id != id).toList();
  final previous = others.indexWhere((entry) => entry.id == after);
  final index = after == null
      ? 0
      : previous == -1
      ? others.length
      : previous + 1;
  final before = index == 0 ? null : others[index - 1].position;

  final equal = others
      .skip(index)
      .takeWhile((entry) => entry.position == before)
      .toList();
  final end = others.elementAtOrNull(index + equal.length)?.position;

  final positions = <String, String>{};
  var position = before;
  for (final moved in [id, for (final entry in equal) entry.id]) {
    position = keyBetween(position, end);
    positions[moved] = position;
  }
  return positions;
}
