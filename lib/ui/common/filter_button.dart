/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

class FilterButton extends StatelessWidget {
  static const double collapseWidth = 500;

  final bool active;
  final bool collapsed;
  final String label;
  final void Function() onPressed;

  const FilterButton({
    super.key,
    required this.active,
    required this.onPressed,
    this.collapsed = false,
    this.label = "Filter",
  });

  @override
  Widget build(BuildContext context) {
    final icon = active
        ? const Icon(Symbols.filter_alt, fill: 1)
        : const Icon(Symbols.filter_alt);
    if (collapsed) {
      return IconButton(icon: icon, onPressed: onPressed);
    }
    if (active) {
      return FilledButton.icon(
        icon: icon,
        label: Text(label),
        onPressed: onPressed,
      );
    }
    return OutlinedButton.icon(
      icon: icon,
      label: Text(label),
      onPressed: onPressed,
    );
  }
}
