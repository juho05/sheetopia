/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sheetopia/data/services/thumbnail_service.dart';

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  final String root;

  _FakePathProvider(this.root);

  @override
  Future<String?> getApplicationCachePath() async => root;
}

void main() {
  test("only thumbnails of files on this device are kept", () async {
    final cache = await Directory.systemTemp.createTemp("thumbnail_test");
    addTearDown(() => cache.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(cache.path);
    final service = ThumbnailService();

    await service.deleteUnused(() async => const {}); // no folder yet

    final kept = Directory("${cache.path}/thumbnails/held");
    final unused = Directory("${cache.path}/thumbnails/unused");
    for (final dir in [kept, unused]) {
      await dir.create(recursive: true);
      await File("${dir.path}/10x10.jpg").writeAsString("image");
    }
    await service.deleteUnused(() async => {"held"});

    expect(await kept.exists(), isTrue);
    expect(await unused.exists(), isFalse);
  });
}
