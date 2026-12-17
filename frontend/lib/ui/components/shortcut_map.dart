// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

//! Shared keyboard shortcut reference (used by the `?` overlay and the
//! Settings → Keyboard tab so the two can never drift apart).

import 'package:flutter/material.dart';

import '../../core/theme.dart';

/// (keys, action) rows in display order.
const shortcutRows = [
  ('Ctrl + N', 'New project'),
  ('Ctrl + O', 'Open project'),
  ('Ctrl + S', 'Save project'),
  ('Ctrl + Shift + S', 'Save project as…'),
  ('Ctrl + E', 'Export figure'),
  ('Ctrl + Shift + E', 'Export data'),
  ('Ctrl + F', 'Search nodes & commands'),
  ('Ctrl + Z', 'Undo'),
  ('Ctrl + Y', 'Redo'),
  ('Ctrl + H', 'Toggle series statistics'),
  ('Home', 'Reset view to home ranges'),
  ('Esc', 'Clear selection'),
  ('Ctrl + /  or  ?', 'This shortcut map'),
];

/// (keys, action) rows for the data grid, shown under a separate
/// "Table editing" heading so they stay discoverable without cluttering the
/// global list.
const tableShortcutRows = [
  ('Tab / Shift + Tab', 'Next / previous cell'),
  ('Arrows', 'Move the cell cursor'),
  ('Enter / Shift + Enter', 'Move down / up'),
  ('F2  or  double-click', 'Edit active cell'),
  ('Delete', 'Clear selected cells'),
  ('Backspace', 'Clear cell and start typing'),
  ('Ctrl + C / X / V', 'Copy, cut and paste cells'),
  ('Ctrl + A', 'Select all cells'),
];

class ShortcutMap extends StatelessWidget {
  const ShortcutMap({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (keys, action) in shortcutRows) _ShortcutRow(keys, action),
        const SizedBox(height: 10),
        Text(
          'Table editing',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.6,
            color: PrimeTheme.textSecondary,
          ),
        ),
        const SizedBox(height: 4),
        for (final (keys, action) in tableShortcutRows)
          _ShortcutRow(keys, action),
      ],
    );
  }
}

class _ShortcutRow extends StatelessWidget {
  const _ShortcutRow(this.keys, this.action);

  final String keys;
  final String action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 140,
            child: Text(
              keys,
              style: TextStyle(
                fontSize: 11.5,
                fontFamily: 'monospace',
                color: PrimeTheme.primaryAccent,
              ),
            ),
          ),
          Expanded(
            child: Text(
              action,
              style: TextStyle(fontSize: 12, color: PrimeTheme.textPrimary),
            ),
          ),
        ],
      ),
    );
  }
}
