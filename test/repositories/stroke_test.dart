/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/repositories/scores/stroke.dart';

Stroke _stroke({
  int colorValue = 0xFFFF0000,
  double width = 0.004,
  List<StrokePoint>? points,
  List<double>? outline,
}) => Stroke(
  colorValue: colorValue,
  width: width,
  points:
      points ??
      const [
        StrokePoint(x: 0.1, y: 0.2, pressure: 0.5),
        StrokePoint(x: 0.3, y: 0.4, pressure: 0.5),
      ],
  outline: outline ?? const [0.1, 0.2, 0.3, 0.4, 0.5, 0.6],
);

void main() {
  group('encode/decode', () {
    test('round-trips color, width, points and outline', () {
      final original = _stroke();
      final stroke = decodeStrokes(encodeStrokes([original])).single;

      expect(stroke.colorValue, original.colorValue);
      expect(stroke.width, original.width);
      expect(stroke.points.length, original.points.length);
      for (var i = 0; i < stroke.points.length; i++) {
        expect(stroke.points[i].x, original.points[i].x);
        expect(stroke.points[i].y, original.points[i].y);
        expect(stroke.points[i].pressure, original.points[i].pressure);
      }
      expect(stroke.outline, original.outline);
    });

    test('preserves outline coordinates at 5-decimal precision', () {
      const outline = [0.12345, 0.98765, 0.00001, 0.99999];
      final decoded = decodeStrokes(encodeStrokes([_stroke(outline: outline)]));

      expect(decoded.single.outline, outline);
    });

    test('drops strokes without an outline', () {
      final withoutOutline = {
        'c': 0xFFFF0000,
        'w': 0.004,
        'p': [
          [0.1, 0.2, 0.5],
        ],
      };
      final data = jsonEncode([
        withoutOutline,
        {...withoutOutline, 'o': <double>[]},
        _stroke().toJson(),
      ]);

      expect(decodeStrokes(data), hasLength(1));
    });
  });

  test('rounded() quantizes x/y to 5 decimals and keeps pressure', () {
    const p = StrokePoint(x: 0.123456789, y: 0.987654321, pressure: 0.25);
    final r = p.rounded();

    expect(r.x, 0.12346);
    expect(r.y, 0.98765);
    expect(r.pressure, 0.25);
    expect(r.rounded().x, r.x);
    expect(r.rounded().y, r.y);
  });

  test('bounds are computed from the raw points', () {
    final stroke = _stroke(
      points: const [
        StrokePoint(x: 0.4, y: 0.9, pressure: 0.5),
        StrokePoint(x: 0.1, y: 0.3, pressure: 0.5),
        StrokePoint(x: 0.7, y: 0.5, pressure: 0.5),
      ],
      outline: const [0.0, 0.0, 1.0, 1.0],
    );

    expect(stroke.bounds.minX, 0.1);
    expect(stroke.bounds.minY, 0.3);
    expect(stroke.bounds.maxX, 0.7);
    expect(stroke.bounds.maxY, 0.9);
  });
}
