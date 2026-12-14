/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/widgets.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/utils/app_shutdown.dart';
import 'package:window_manager/window_manager.dart';

class WindowCloseListener extends WindowListener {
  @override
  Future<void> onWindowClose() async {
    appIsClosing = true;
    final bool isPreventClose = await windowManager.isPreventClose();
    if (!isPreventClose) return;
    await WidgetsBinding.instance.handleRequestAppExit().timeout(
      const Duration(seconds: 3),
      onTimeout: () {
        Log.warn("Exit handlers timed out, closing anyway");
        return AppExitResponse.exit;
      },
    );
    await windowManager.setPreventClose(false);
    await windowManager.close();
    exit(0);
  }
}
