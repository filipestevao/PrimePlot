// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// A single cell address in the data grid.
@immutable
class CellCoord {
  final int row;
  final int col;

  const CellCoord(this.row, this.col);

  CellCoord clamped(int maxRows, int maxCols) => CellCoord(
    row.clamp(0, math.max(0, maxRows - 1)),
    col.clamp(0, math.max(0, maxCols - 1)),
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CellCoord && row == other.row && col == other.col;

  @override
  int get hashCode => Object.hash(row, col);

  @override
  String toString() => 'CellCoord($row, $col)';
}

/// Normalized inclusive rectangular cell range.
@immutable
class CellRange {
  final int top;
  final int left;
  final int bottom;
  final int right;

  factory CellRange(int top, int left, int bottom, int right) {
    return CellRange._(
      math.min(top, bottom),
      math.min(left, right),
      math.max(top, bottom),
      math.max(left, right),
    );
  }

  const CellRange._(this.top, this.left, this.bottom, this.right);

  factory CellRange.fromCoords(CellCoord a, CellCoord b) =>
      CellRange(a.row, a.col, b.row, b.col);

  bool contains(int row, int col) =>
      row >= top && row <= bottom && col >= left && col <= right;

  int get height => bottom - top + 1;
  int get width => right - left + 1;
  int get cellCount => height * width;
  bool get isSingleCell => top == bottom && left == right;

  /// Intersects this range with a table of [maxRows] x [maxCols] cells.
  CellRange? clampedTo(int maxRows, int maxCols) {
    if (maxRows <= 0 || maxCols <= 0) return null;
    final t = top.clamp(0, maxRows - 1);
    final l = left.clamp(0, maxCols - 1);
    final b = bottom.clamp(0, maxRows - 1);
    final r = right.clamp(0, maxCols - 1);
    if (t > b || l > r) return null;
    return CellRange._(t, l, b, r);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CellRange &&
          top == other.top &&
          left == other.left &&
          bottom == other.bottom &&
          right == other.right;

  @override
  int get hashCode => Object.hash(top, left, bottom, right);

  @override
  String toString() => 'CellRange($top, $left, $bottom, $right)';
}

/// Inclusive interval of selected row/column indices.
@immutable
class IndexInterval {
  final int start;
  final int end;

  IndexInterval(int a, int b) : start = math.min(a, b), end = math.max(a, b);

  bool contains(int index) => index >= start && index <= end;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is IndexInterval && start == other.start && end == other.end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'IndexInterval($start, $end)';
}

enum SelectionKind { cellRange, rows, columns, all }

/// Pure Dart spreadsheet selection state shared by the grid and its tests.
class SpreadsheetSelectionController extends ChangeNotifier {
  SelectionKind _kind = SelectionKind.cellRange;
  CellCoord? _anchor;
  CellCoord? _focus;
  final List<IndexInterval> _selectedRows = [];
  final List<IndexInterval> _selectedCols = [];

  /// Multi-cell range preserved while Tab/Enter cycles the active cell inside
  /// it. Cleared by any ordinary selection/navigation change.
  CellRange? _pinnedRange;

  SelectionKind get kind => _kind;
  CellCoord? get anchor => _anchor;
  CellCoord? get focus => _focus;
  CellCoord? get activeCell => _focus ?? _anchor;
  List<IndexInterval> get selectedRows => List.unmodifiable(_selectedRows);
  List<IndexInterval> get selectedCols => List.unmodifiable(_selectedCols);

  bool isRowSelected(int row) =>
      _selectedRows.any((interval) => interval.contains(row));

  bool isColumnSelected(int col) =>
      _selectedCols.any((interval) => interval.contains(col));

  /// Current effective cell range for a table of [rowCount] x [colCount].
  ///
  /// Returns `null` when there is no selection or the table is empty.
  CellRange? effectiveRange(int rowCount, int colCount) {
    if (rowCount <= 0 || colCount <= 0) return null;
    if (_pinnedRange != null)
      return _pinnedRange!.clampedTo(rowCount, colCount);

    switch (_kind) {
      case SelectionKind.cellRange:
        final a = _anchor;
        final f = _focus;
        if (a == null && f == null) return null;
        final range = (a == null || f == null)
            ? CellRange(
                (a ?? f)!.row,
                (a ?? f)!.col,
                (a ?? f)!.row,
                (a ?? f)!.col,
              )
            : CellRange.fromCoords(a, f);
        return range.clampedTo(rowCount, colCount);
      case SelectionKind.rows:
        if (_selectedRows.isEmpty) return null;
        var top = _selectedRows.first.start;
        var bottom = _selectedRows.first.end;
        for (final interval in _selectedRows.skip(1)) {
          top = math.min(top, interval.start);
          bottom = math.max(bottom, interval.end);
        }
        final clampedTop = top.clamp(0, rowCount - 1);
        final clampedBottom = bottom.clamp(0, rowCount - 1);
        if (clampedTop > clampedBottom) return null;
        return CellRange(clampedTop, 0, clampedBottom, colCount - 1);
      case SelectionKind.columns:
        if (_selectedCols.isEmpty) return null;
        var left = _selectedCols.first.start;
        var right = _selectedCols.first.end;
        for (final interval in _selectedCols.skip(1)) {
          left = math.min(left, interval.start);
          right = math.max(right, interval.end);
        }
        final clampedLeft = left.clamp(0, colCount - 1);
        final clampedRight = right.clamp(0, colCount - 1);
        if (clampedLeft > clampedRight) return null;
        return CellRange(0, clampedLeft, rowCount - 1, clampedRight);
      case SelectionKind.all:
        return CellRange(0, 0, rowCount - 1, colCount - 1);
    }
  }

  void clear() {
    _kind = SelectionKind.cellRange;
    _anchor = null;
    _focus = null;
    _selectedRows.clear();
    _selectedCols.clear();
    _pinnedRange = null;
    notifyListeners();
  }

  void selectSingle(int row, int col) {
    final coord = CellCoord(math.max(0, row), math.max(0, col));
    _setSingle(coord);
    notifyListeners();
  }

  void _setSingle(CellCoord coord) {
    _kind = SelectionKind.cellRange;
    _anchor = coord;
    _focus = coord;
    _selectedRows.clear();
    _selectedCols.clear();
    _pinnedRange = null;
  }

  void extendTo(int row, int col) {
    final target = CellCoord(math.max(0, row), math.max(0, col));
    final anchor = _anchor;
    if (anchor == null) {
      _setSingle(target);
      notifyListeners();
      return;
    }
    _kind = SelectionKind.cellRange;
    _focus = target;
    _selectedRows.clear();
    _selectedCols.clear();
    _pinnedRange = null;
    notifyListeners();
  }

  /// Selects whole rows in the inclusive range [startRow]..[endRow].
  ///
  /// [startRow] is kept as the anchor so a later Shift+Click/extension grows
  /// from the originally clicked row even when dragging upward.
  void selectRows(int startRow, int endRow) {
    final start = math.max(0, startRow);
    final end = math.max(0, endRow);
    _kind = SelectionKind.rows;
    _selectedRows
      ..clear()
      ..add(IndexInterval(start, end));
    _selectedCols.clear();
    _anchor = CellCoord(start, 0);
    _focus = CellCoord(end, 0);
    _pinnedRange = null;
    notifyListeners();
  }

  /// Extends a row selection from its anchor to [row].
  void extendRowsTo(int row) {
    if (_kind != SelectionKind.rows || _anchor == null) {
      selectRows(row, row);
      return;
    }
    final baseRow = _anchor!.row;
    final target = math.max(0, row);
    _selectedRows
      ..clear()
      ..add(IndexInterval(baseRow, target));
    _focus = CellCoord(target, 0);
    _pinnedRange = null;
    notifyListeners();
  }

  /// Selects whole columns in the inclusive range [startCol]..[endCol].
  ///
  /// [startCol] is kept as the anchor so a later Shift+Click/extension grows
  /// from the originally clicked column even when dragging left.
  void selectColumns(int startCol, int endCol) {
    final start = math.max(0, startCol);
    final end = math.max(0, endCol);
    _kind = SelectionKind.columns;
    _selectedCols
      ..clear()
      ..add(IndexInterval(start, end));
    _selectedRows.clear();
    _anchor = CellCoord(0, start);
    _focus = CellCoord(0, end);
    _pinnedRange = null;
    notifyListeners();
  }

  /// Extends a column selection from its anchor to [col].
  void extendColumnsTo(int col) {
    if (_kind != SelectionKind.columns || _anchor == null) {
      selectColumns(col, col);
      return;
    }
    final baseCol = _anchor!.col;
    final target = math.max(0, col);
    _selectedCols
      ..clear()
      ..add(IndexInterval(baseCol, target));
    _focus = CellCoord(0, target);
    _pinnedRange = null;
    notifyListeners();
  }

  void selectAll(int maxRows, int maxCols) {
    if (maxRows <= 0 || maxCols <= 0) {
      clear();
      return;
    }
    _kind = SelectionKind.all;
    _selectedRows
      ..clear()
      ..add(IndexInterval(0, maxRows - 1));
    _selectedCols
      ..clear()
      ..add(IndexInterval(0, maxCols - 1));
    _anchor = const CellCoord(0, 0);
    _focus = CellCoord(maxRows - 1, maxCols - 1);
    _pinnedRange = null;
    notifyListeners();
  }

  /// Collapses a multi-cell/row/column selection back to the anchor cell.
  void collapseToAnchor() {
    final target = _anchor ?? _focus;
    if (target == null) {
      clear();
      return;
    }
    _setSingle(target);
    notifyListeners();
  }

  /// Moves the active cell by (dr, dc), clamping at table edges.
  void moveBy(
    int dr,
    int dc, {
    required int maxRows,
    required int maxCols,
    bool extend = false,
  }) {
    if (maxRows <= 0 || maxCols <= 0) return;
    final current = (_focus ?? _anchor ?? const CellCoord(0, 0)).clamped(
      maxRows,
      maxCols,
    );
    final target = CellCoord(
      (current.row + dr).clamp(0, maxRows - 1),
      (current.col + dc).clamp(0, maxCols - 1),
    );
    final wasCellRange = _kind == SelectionKind.cellRange && _anchor != null;
    _kind = SelectionKind.cellRange;
    _selectedRows.clear();
    _selectedCols.clear();
    _pinnedRange = null;
    if (extend && wasCellRange) {
      _anchor = _anchor;
      _focus = target;
    } else if (extend) {
      _anchor = current;
      _focus = target;
    } else {
      _anchor = target;
      _focus = target;
    }
    notifyListeners();
  }

  /// Tab / Shift+Tab navigation.
  ///
  /// When more than one cell is selected, the active cell walks inside that
  /// selected range (row-major, wrapping) while the range stays highlighted.
  /// Otherwise it steps across the table and wraps at row/column boundaries.
  void advanceTab({
    required bool forward,
    required int maxRows,
    required int maxCols,
  }) {
    if (maxRows <= 0 || maxCols <= 0) return;
    final current = _focus ?? _anchor;
    if (current == null) {
      _setSingle(
        forward ? const CellCoord(0, 0) : CellCoord(maxRows - 1, maxCols - 1),
      );
      notifyListeners();
      return;
    }

    final range = effectiveRange(maxRows, maxCols);
    if (range != null && range.cellCount > 1) {
      final width = range.width;
      final total = range.cellCount;
      final currentInside = range.contains(current.row, current.col)
          ? current
          : (forward
                ? CellCoord(range.top, range.left)
                : CellCoord(range.bottom, range.right));
      final index =
          (currentInside.row - range.top) * width +
          (currentInside.col - range.left);
      final nextIndex = forward
          ? (index + 1) % total
          : (index - 1 + total) % total;
      _pinnedRange = range;
      _focus = CellCoord(
        range.top + nextIndex ~/ width,
        range.left + nextIndex % width,
      );
      notifyListeners();
      return;
    }

    final base = current.clamped(maxRows, maxCols);
    int row = base.row;
    int col = base.col;
    if (forward) {
      col++;
      if (col >= maxCols) {
        col = 0;
        row++;
      }
      if (row >= maxRows) row = 0;
    } else {
      col--;
      if (col < 0) {
        col = maxCols - 1;
        row--;
      }
      if (row < 0) row = maxRows - 1;
    }
    _setSingle(CellCoord(row, col));
    notifyListeners();
  }

  /// Enter / Shift+Enter navigation.
  ///
  /// When more than one cell is selected, the active cell walks vertically
  /// inside that range (wrapping top/bottom) while the range stays highlighted.
  /// Otherwise it moves one row down/up and wraps at the table edge.
  void advanceEnter({
    required bool forward,
    required int maxRows,
    required int maxCols,
  }) {
    if (maxRows <= 0 || maxCols <= 0) return;
    final current = _focus ?? _anchor;
    if (current == null) {
      _setSingle(forward ? const CellCoord(0, 0) : CellCoord(maxRows - 1, 0));
      notifyListeners();
      return;
    }

    final range = effectiveRange(maxRows, maxCols);
    if (range != null && range.cellCount > 1) {
      final inside = range.contains(current.row, current.col);
      final row = inside ? current.row : (forward ? range.bottom : range.top);
      final col = current.col.clamp(range.left, range.right);
      final nextRow = forward
          ? (row >= range.bottom ? range.top : row + 1)
          : (row <= range.top ? range.bottom : row - 1);
      _pinnedRange = range;
      _focus = CellCoord(nextRow, col);
      notifyListeners();
      return;
    }

    final base = current.clamped(maxRows, maxCols);
    final nextRow = forward
        ? (base.row + 1) % maxRows
        : (base.row - 1 + maxRows) % maxRows;
    _setSingle(CellCoord(nextRow, base.col));
    notifyListeners();
  }

  /// Keeps selection valid after undo/redo, row/column deletion, or a table
  /// switch. Clamps coordinates/intervals to `maxRows` x `maxCols`, clearing
  /// the selection when nothing remains.
  void clampTo(int maxRows, int maxCols) {
    if (maxRows <= 0 || maxCols <= 0) {
      _kind = SelectionKind.cellRange;
      _anchor = null;
      _focus = null;
      _selectedRows.clear();
      _selectedCols.clear();
      _pinnedRange = null;
      notifyListeners();
      return;
    }

    if (_anchor != null) {
      _anchor = _anchor!.clamped(maxRows, maxCols);
    }
    if (_focus != null) {
      _focus = _focus!.clamped(maxRows, maxCols);
    }
    if (_pinnedRange != null) {
      _pinnedRange = _pinnedRange!.clampedTo(maxRows, maxCols);
      if (_pinnedRange == null) _kind = SelectionKind.cellRange;
    }

    void clampIntervals(List<IndexInterval> intervals, int maxIndex) {
      final clamped = <IndexInterval>[];
      for (final interval in intervals) {
        final start = interval.start.clamp(0, maxIndex);
        final end = interval.end.clamp(0, maxIndex);
        if (start <= end) clamped.add(IndexInterval(start, end));
      }
      intervals
        ..clear()
        ..addAll(clamped);
    }

    if (_kind == SelectionKind.rows || _kind == SelectionKind.all) {
      clampIntervals(_selectedRows, maxRows - 1);
    }
    if (_kind == SelectionKind.columns || _kind == SelectionKind.all) {
      clampIntervals(_selectedCols, maxCols - 1);
    }

    if (_kind == SelectionKind.rows && _selectedRows.isEmpty) {
      _kind = SelectionKind.cellRange;
      _anchor = null;
      _focus = null;
    } else if (_kind == SelectionKind.columns && _selectedCols.isEmpty) {
      _kind = SelectionKind.cellRange;
      _anchor = null;
      _focus = null;
    } else if (_kind == SelectionKind.all &&
        (_selectedRows.isEmpty || _selectedCols.isEmpty)) {
      _kind = SelectionKind.cellRange;
      _anchor = null;
      _focus = null;
    }
    notifyListeners();
  }
}
