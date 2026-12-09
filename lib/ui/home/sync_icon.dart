/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:sheetopia/data/repositories/sync/sync_repository.dart';
import 'package:sheetopia/ui/home/sync_dialog.dart';

class SyncIcon extends StatelessWidget {
  const SyncIcon({super.key});

  @override
  Widget build(BuildContext context) {
    final syncRepository = context.read<SyncRepository>();
    final theme = Theme.of(context);
    return IconButton(
      onPressed: () {
        SyncDialog.show(context);
      },
      icon: SizedBox.square(
        dimension: 24,
        child: ValueListenableBuilder(
          valueListenable: syncRepository.state,
          builder: (context, state, _) {
            return switch (state) {
              SyncState.none => const Icon(Symbols.cloud_off),
              SyncState.offline => const Icon(Symbols.wifi_off),
              SyncState.error => const Icon(Symbols.cloud_alert, fill: 1),
              SyncState.partial => const Icon(Symbols.cloud_alert, fill: 1),
              SyncState.success => const Icon(Symbols.cloud_done, fill: 1),
              SyncState.syncing => Stack(
                children: [
                  const Icon(Symbols.cloud, fill: 1),
                  Padding(
                    padding: const EdgeInsetsGeometry.all(8),
                    child: CircularProgressIndicator(
                      color: theme.colorScheme.surface,
                      strokeCap: StrokeCap.round,
                      strokeWidth: 2,
                    ),
                  ),
                ],
              ),
            };
          },
        ),
      ),
    );
  }
}
