/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/scores/score.dart';
import 'package:sheetopia/data/repositories/sync/local_files.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';

class ThumbnailService {
  static const int _maxCachedPaths = 2000;

  ThumbnailService();

  final Map<String, String> _pathCache = {};
  Directory? _cacheDir;

  /// Deletes the thumbnails of files that are no longer on this device.
  Future<void> deleteUnused(Future<Set<String>> Function() heldHashes) async {
    try {
      final cacheDir = await _thumbnailsDir();
      if (!await cacheDir.exists()) return;
      final dirs = await cacheDir.list().toList();
      final held = await heldHashes();
      for (final dir in dirs) {
        if (held.contains(path.basename(dir.path))) continue;
        await dir.delete(recursive: true);
      }
    } on FileSystemException catch (e, st) {
      Log.warn("Failed to delete unused thumbnails", e: e, st: st);
    }
  }

  /// Already resolved thumbnail path, without touching the file system.
  String? cachedThumbnail(
    Score score, {
    required int width,
    required int height,
  }) {
    if (score.file == null) return null;
    return _pathCache[_cacheKey(_hashOf(score), width: width, height: height)];
  }

  Future<String?> getThumbnail(
    Score score, {
    required int width,
    required int height,
  }) async {
    if (score.file == null) return null;
    if (!score.fileType.isKnown) return null;
    final hash = _hashOf(score);
    final key = _cacheKey(hash, width: width, height: height);
    final cached = _pathCache[key];
    if (cached != null) return cached;

    final path = await _thumbnailPath(hash, width: width, height: height);
    if (await File(path).exists()) {
      _cachePath(key, path);
      return path;
    }
    final generated = switch (score.fileType) {
      FileType.pdf => await _generateThumbnailPDF(
        score,
        width: width,
        height: height,
      ),
      _ => null,
    };
    if (generated != null) _cachePath(key, generated);
    return generated;
  }

  static String _hashOf(Score score) => LocalFiles.hashOf(score.fileReference);

  String _cacheKey(String hash, {required int width, required int height}) =>
      "$hash/${width}x$height";

  void _cachePath(String key, String path) {
    if (_pathCache.length >= _maxCachedPaths) {
      _pathCache.remove(_pathCache.keys.first);
    }
    _pathCache[key] = path;
  }

  Future<String?> _generateThumbnailPDF(
    Score score, {
    required int width,
    required int height,
  }) async {
    final pdf = await PdfDocument.openFile(
      score.file!.path,
      useProgressiveLoading: true,
    );
    if (pdf.pages.isEmpty) return null;
    PdfImage? pdfImage;
    try {
      final page = pdf.pages.first;
      final fullHeight = width * (page.height / page.width);
      final actualHeight = min(height, fullHeight.floor());

      bool renderHigherResolution = width < 500;

      pdfImage = await page.render(
        x: 0,
        y: 0,
        fullWidth: width.toDouble() * (renderHigherResolution ? 2 : 1),
        fullHeight: fullHeight * (renderHigherResolution ? 2 : 1),
        width: width * (renderHigherResolution ? 2 : 1),
        height: actualHeight * (renderHigherResolution ? 2 : 1),
      );
      if (pdfImage == null) return null;

      final path = await _thumbnailPath(
        _hashOf(score),
        width: width,
        height: height,
        create: true,
      );

      await compute((pdfImage) async {
        var image = img.Image.fromBytes(
          width: pdfImage.width,
          height: pdfImage.height,
          bytes: pdfImage.pixels.buffer,
          format: img.Format.uint8,
          numChannels: 4,
          order: img.ChannelOrder.bgra,
        );
        if (renderHigherResolution) {
          image = img.resize(
            image,
            width: width,
            height: height,
            interpolation: img.Interpolation.average,
          );
        }
        await img.encodeJpgFile(path, image, quality: 90);
      }, pdfImage);

      return path;
    } finally {
      pdfImage?.dispose();
      await pdf.dispose();
    }
  }

  Future<Directory> _thumbnailsDir() async => _cacheDir ??= Directory(
    path.join((await getApplicationCacheDirectory()).path, "thumbnails"),
  );

  Future<String> _thumbnailPath(
    String hash, {
    required int width,
    required int height,
    bool create = false,
  }) async {
    final dir = Directory(path.join((await _thumbnailsDir()).path, hash));
    if (create) await dir.create(recursive: true);
    return path.join(dir.path, "${width}x$height.jpg");
  }
}
