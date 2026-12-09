/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

class ContextMenuOption {
  final IconData? icon;
  final String title;
  final void Function(BuildContext context)? onSelected;

  const ContextMenuOption({
    this.icon,
    required this.title,
    required this.onSelected,
  });
}

class MenuButton extends StatelessWidget {
  final Iterable<ContextMenuOption> options;
  final Icon icon;
  final EdgeInsetsGeometry padding;
  final String? tooltip;

  const MenuButton({
    super.key,
    this.icon = const Icon(Symbols.more_vert, opticalSize: 20),
    required this.options,
    this.padding = const EdgeInsets.all(8),
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final compact =
        kIsWeb || Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    return PopupMenuButton<ContextMenuOption>(
      icon: icon,
      tooltip: tooltip,
      padding: padding,
      onSelected: (option) => option.onSelected?.call(context),
      menuPadding: const EdgeInsets.all(0),
      itemBuilder: (context) => options
          .map(
            (o) => PopupMenuItem<ContextMenuOption>(
              value: o,
              height: compact ? 40 : kMinInteractiveDimension,
              child: ListTile(
                minVerticalPadding: compact ? 0 : null,
                minTileHeight: compact ? 40 : null,
                mouseCursor: SystemMouseCursors.click,
                leading: o.icon != null ? Icon(o.icon) : null,
                title: Text(o.title),
              ),
            ),
          )
          .toList(),
    );
  }
}
