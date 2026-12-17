// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/theme.dart';
import '../../core/properties_ext.dart';
import '../../core/state.dart';
import '../../core/number_format.dart';
import '../../src/rust/api/data.dart';
import '../../src/rust/api/properties.dart';
import '../canvas/column_mapping.dart';
import '../components/prime_select.dart';
import 'table_selection.dart';

class DataTablePanel extends StatefulWidget {
  const DataTablePanel({super.key});

  @override
  State<DataTablePanel> createState() => _DataTablePanelState();
}

class _DataTablePanelState extends State<DataTablePanel> {
  final ScrollController _horizontalController = ScrollController();
  final ScrollController _verticalController = ScrollController();
  final ScrollController _gutterController = ScrollController();

  // Fixed layout widths: the scroll content budgets data columns + the
  // trailing add-column button, so growing the table never overflows. The `#`
  // gutter lives outside the horizontal scroller and stays pinned.
  static const double _indexColWidth = 40.0;
  static const double _dataColWidth = 100.0;
  static const double _minColWidth = 60.0;
  static const double _maxColWidth = 420.0;
  static const double _addColWidth = 36.0;

  /// Fixed row height for O(1) virtualization (see `itemExtent` on both
  /// synchronized `ListView.builder`s). Also powers scroll-into-view math.
  static const double _rowHeight = 28.0;
  static const double _headerHeight = 50.0;
  static const double _valueBarHeight = 28.0;
  static const double _statsFooterHeight = 22.0;
  static const int _trailingGhostRows = 15;
  static const int _minDisplayRows = 25;

  final GlobalKey _dataViewportKey = GlobalKey();
  final GlobalKey _panelKey = GlobalKey();
  final MenuController _columnMenuController = MenuController();
  List<Widget> _columnMenuChildren = const <Widget>[];
  final Map<String, Map<int, double>> _columnWidthsByTable = {};
  bool _isDraggingCells = false;
  CellRange? _fillDragSource;
  CellRange? _fillPreviewRange;

  final SpreadsheetSelectionController _selection =
      SpreadsheetSelectionController();

  int? _editingRow;
  int? _editingCol;
  String _editOriginalValue = '';
  int? _renamingCol;
  String? _lastTableId;
  int _virtualRowCapacity = 0;
  int? _rowDragAnchor;
  int? _colDragAnchor;
  bool _syncingVerticalScroll = false;
  int? _lastCellClickRow;
  int? _lastCellClickCol;
  Duration _lastCellClickTime = Duration.zero;
  int? _lastHeaderClickCol;
  Duration _lastHeaderClickTime = Duration.zero;
  int? _lastResizeClickCol;
  Duration _lastResizeClickTime = Duration.zero;
  static const Duration _doubleClickWindow = Duration(milliseconds: 400);

  final TextEditingController _editController = TextEditingController();
  final TextEditingController _renameController = TextEditingController();
  final TextEditingController _valueBarController = TextEditingController();
  final FocusScopeNode _tableFocusScope = FocusScopeNode(
    debugLabel: 'table-focus-scope',
  );
  final FocusNode _gridFocus = FocusNode(debugLabel: 'table-grid');
  final FocusNode _editorFocus = FocusNode(debugLabel: 'table-editor');
  final FocusNode _renameFocus = FocusNode(debugLabel: 'table-rename');
  late final FocusNode _valueBarFocus = FocusNode(
    debugLabel: 'table-value-bar',
    onKeyEvent: _handleValueBarKeyEvent,
  );

  bool get _isEditing => _editingRow != null && _editingCol != null;

  @override
  void initState() {
    super.initState();
    final initial = ProjectState.instance.activeTable.value;
    if (initial != null) {
      _lastTableId = initial.id;
      if (initial.columns.isNotEmpty) {
        _selection.selectSingle(0, 0);
      }
    }
    _selection.addListener(_onSelectionChanged);
    _verticalController.addListener(_onVerticalScroll);
    _gutterController.addListener(_onGutterScroll);
    ProjectState.instance.isTableEditable.addListener(_onEditStateChanged);
    ProjectState.instance.activeTable.addListener(_onActiveTableChanged);
    _syncValueBar();
  }

  void _onSelectionChanged() {
    if (!mounted) return;
    _syncValueBar();
    setState(() {});
    _scheduleSelectionIntoView();
  }

  void _onActiveTableChanged() {
    if (!mounted) return;
    final table = ProjectState.instance.activeTable.value;
    if (table == null) {
      if (_isEditing || _renamingCol != null) {
        _gridFocus.requestFocus();
        setState(() {
          _editingRow = null;
          _editingCol = null;
          _editOriginalValue = '';
          _renamingCol = null;
        });
      }
      _selection.clear();
      _syncValueBar();
      return;
    }

    final colCount = table.columns.length;
    if (table.id != _lastTableId) {
      _lastTableId = table.id;
      _virtualRowCapacity = 0;
      final hadEditOrRename = _isEditing || _renamingCol != null;
      if (hadEditOrRename) {
        _gridFocus.requestFocus();
        setState(() {
          _editingRow = null;
          _editingCol = null;
          _editOriginalValue = '';
          _renamingCol = null;
        });
      }
      _selection.clear();
      if (colCount > 0) _selection.selectSingle(0, 0);
      _syncValueBar();
      return;
    }

    final widths = _columnWidthsByTable[table.id];
    if (widths != null) {
      widths.removeWhere((index, _) => index < 0 || index >= colCount);
    }

    final rowCount = _rowCount(table);
    final maxRows = math.max(
      _displayRowCount(table),
      math.max(
        math.max(rowCount + _trailingGhostRows, _minDisplayRows),
        _virtualRowCapacity,
      ),
    );
    _selection.clampTo(maxRows, colCount);

    if (_selection.anchor == null && _selection.focus == null && colCount > 0) {
      _selection.selectSingle(0, 0);
    }

    if (_isEditing && (_editingCol! < 0 || _editingCol! >= colCount)) {
      _gridFocus.requestFocus();
      setState(() {
        _editingRow = null;
        _editingCol = null;
        _editOriginalValue = '';
      });
    }
    if (_renamingCol != null &&
        (_renamingCol! < 0 || _renamingCol! >= colCount)) {
      _gridFocus.requestFocus();
      setState(() => _renamingCol = null);
    }
    _syncValueBar();
  }

  void _onEditStateChanged() {
    if (!mounted) return;
    if (ProjectState.instance.isTableEditable.value) return;
    final wasEditorFocused = _editorFocus.hasFocus;
    final wasRenameFocused = _renameFocus.hasFocus;
    if (_isEditing || _renamingCol != null) {
      if (wasEditorFocused || wasRenameFocused) {
        _gridFocus.requestFocus();
      }
      setState(() {
        _editingRow = null;
        _editingCol = null;
        _editOriginalValue = '';
        _renamingCol = null;
      });
    }
    _syncValueBar();
  }

  void _onVerticalScroll() {
    _syncVertical(_verticalController, _gutterController);
    _maybeGrowVirtualRows();
  }

  void _onGutterScroll() {
    _syncVertical(_gutterController, _verticalController);
    _maybeGrowVirtualRows();
  }

  void _syncVertical(ScrollController from, ScrollController to) {
    if (_syncingVerticalScroll) return;
    if (!from.hasClients || !to.hasClients) return;
    final maxExtent = to.position.maxScrollExtent;
    final target = from.offset.clamp(0.0, maxExtent).toDouble();
    if ((to.offset - target).abs() < 0.01) return;
    _syncingVerticalScroll = true;
    try {
      to.jumpTo(target);
    } finally {
      _syncingVerticalScroll = false;
    }
  }

  void _maybeGrowVirtualRows() {
    if (!mounted) return;
    final controller = _verticalController.hasClients
        ? _verticalController
        : (_gutterController.hasClients ? _gutterController : null);
    if (controller == null) return;
    final position = controller.position;
    if (!position.hasViewportDimension) return;
    if (position.maxScrollExtent <= 0) return;
    if (position.pixels < position.maxScrollExtent - _rowHeight * 3) return;
    final table = ProjectState.instance.activeTable.value;
    if (table == null) return;
    final display = _displayRowCount(table);
    final next = display + 50;
    if (next > _virtualRowCapacity) {
      setState(() => _virtualRowCapacity = next);
    }
  }

  @override
  void dispose() {
    ProjectState.instance.isTableEditable.removeListener(_onEditStateChanged);
    ProjectState.instance.activeTable.removeListener(_onActiveTableChanged);
    _selection.removeListener(_onSelectionChanged);
    _verticalController.removeListener(_onVerticalScroll);
    _gutterController.removeListener(_onGutterScroll);
    _horizontalController.dispose();
    _verticalController.dispose();
    _gutterController.dispose();
    _selection.dispose();
    _editController.dispose();
    _renameController.dispose();
    _valueBarController.dispose();
    _tableFocusScope.dispose();
    _gridFocus.dispose();
    _editorFocus.dispose();
    _renameFocus.dispose();
    _valueBarFocus.dispose();
    super.dispose();
  }

  void _snack(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          message,
          style: TextStyle(fontSize: 12, color: error ? Colors.white : null),
        ),
        backgroundColor: error ? const Color(0xFF7F1D1D) : null,
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: error ? 4 : 2),
      ),
    );
  }

  /// Compact role badge text: X, Y, ±X, ±Y, T.
  static String _roleBadge(DTOColumnRole role) {
    switch (role) {
      case DTOColumnRole.x:
        return 'X';
      case DTOColumnRole.y:
        return 'Y';
      case DTOColumnRole.xError:
        return '±X';
      case DTOColumnRole.yError:
        return '±Y';
      case DTOColumnRole.text:
        return 'T';
    }
  }

  /// Rows are the max of numeric and text vectors, so `[T, Y]` tables keep
  /// their row count even when the numeric side is all NaN.
  static int _rowCount(DTODataTable table) {
    var count = 0;
    for (final col in table.columns) {
      if (col.data.length > count) count = col.data.length;
      if (col.textData.length > count) count = col.textData.length;
    }
    return count;
  }

  int _displayRowCount(DTODataTable table) {
    final materialized = _rowCount(table);
    var count = math.max(materialized + _trailingGhostRows, _minDisplayRows);
    if (_virtualRowCapacity > count) count = _virtualRowCapacity;
    var maxRow = 0;
    final active = _selection.activeCell;
    if (active != null && active.row > maxRow) maxRow = active.row;
    final anchor = _selection.anchor;
    if (anchor != null && anchor.row > maxRow) maxRow = anchor.row;
    for (final interval in _selection.selectedRows) {
      if (interval.end > maxRow) maxRow = interval.end;
    }
    count = math.max(count, maxRow + _trailingGhostRows + 1);
    return count;
  }

  // ---------------------------------------------------------------------------
  // Column widths
  // ---------------------------------------------------------------------------

  Map<int, double> _colWidths(DTODataTable table) =>
      _columnWidthsByTable.putIfAbsent(table.id, () => <int, double>{});

  double _colWidth(DTODataTable table, int col) {
    final width = _columnWidthsByTable[table.id]?[col] ?? _dataColWidth;
    return width.clamp(_minColWidth, _maxColWidth).toDouble();
  }

  double _columnsTotalWidth(DTODataTable table) {
    var total = _addColWidth;
    for (var i = 0; i < table.columns.length; i++) {
      total += _colWidth(table, i);
    }
    return total;
  }

  double _columnLeft(DTODataTable table, int col) {
    var left = 0.0;
    for (var i = 0; i < col && i < table.columns.length; i++) {
      left += _colWidth(table, i);
    }
    return left;
  }

  int _columnAtContentX(DTODataTable table, double x) {
    if (table.columns.isEmpty) return 0;
    if (x <= 0) return 0;
    var acc = 0.0;
    for (var i = 0; i < table.columns.length; i++) {
      final width = _colWidth(table, i);
      if (x < acc + width) return i;
      acc += width;
    }
    return table.columns.length - 1;
  }

  double _measureTextWidth(String text, TextStyle style) {
    if (text.isEmpty) return 0;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  void _autoFitColumn(DTODataTable table, int col) {
    if (col < 0 || col >= table.columns.length) return;
    final column = table.columns[col];
    const cellStyle = TextStyle(fontSize: 12);
    const headerStyle = TextStyle(fontSize: 11, fontWeight: FontWeight.bold);
    var maxWidth =
        math.max(
          _measureTextWidth(column.name, headerStyle),
          _measureTextWidth('[${_roleBadge(column.role)}]', headerStyle),
        ) +
        24.0;
    final materialized = _rowCount(table);
    if (materialized > 0) {
      var firstRow = 0;
      var lastRow = math.min(materialized - 1, 199);
      if (_verticalController.hasClients) {
        final position = _verticalController.position;
        if (position.hasViewportDimension) {
          firstRow = (position.pixels / _rowHeight).floor().clamp(
            0,
            materialized - 1,
          );
          lastRow =
              ((position.pixels + position.viewportDimension) / _rowHeight)
                  .ceil()
                  .clamp(firstRow, materialized - 1);
        }
      }
      if (lastRow - firstRow > 300) lastRow = firstRow + 300;
      for (var row = firstRow; row <= lastRow; row++) {
        final String text;
        if (column.role == DTOColumnRole.text) {
          text = row < column.textData.length ? column.textData[row] : '';
        } else {
          final raw = row < column.data.length ? column.data[row] : double.nan;
          text = raw.isNaN ? '' : formatTableCell(raw);
        }
        if (text.isEmpty) continue;
        maxWidth = math.max(
          maxWidth,
          _measureTextWidth(text, cellStyle) + 24.0,
        );
      }
    }
    final width = maxWidth.clamp(_minColWidth, _maxColWidth).toDouble();
    setState(() {
      _colWidths(table)[col] = width;
    });
  }

  // ---------------------------------------------------------------------------
  // Cell Value Bar
  // ---------------------------------------------------------------------------

  String _editableCellText(DTODataTable table, int row, int col) {
    if (col < 0 || col >= table.columns.length || row < 0) return '';
    final column = table.columns[col];
    if (column.role == DTOColumnRole.text) {
      return row < column.textData.length ? column.textData[row] : '';
    }
    final raw = row < column.data.length ? column.data[row] : double.nan;
    return formatEditableNumber(raw);
  }

  void _syncValueBar() {
    final table = ProjectState.instance.activeTable.value;
    var text = '';
    if (table != null && table.columns.isNotEmpty) {
      final active = _selection.activeCell;
      if (active != null) {
        final coord = active.clamped(
          _displayRowCount(table),
          table.columns.length,
        );
        text = _editableCellText(table, coord.row, coord.col);
      }
    }
    if (_valueBarController.text == text) return;
    _valueBarController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _commitValueBar() {
    final table = ProjectState.instance.activeTable.value;
    if (table != null &&
        table.columns.isNotEmpty &&
        ProjectState.instance.isTableEditable.value) {
      final active = _selection.activeCell;
      if (active != null) {
        final coord = active.clamped(
          _displayRowCount(table),
          table.columns.length,
        );
        final err = ProjectState.instance.commitTableCell(
          table.id,
          coord.row,
          coord.col,
          _valueBarController.text,
        );
        if (err != null) _snack('Edit failed: $err', error: true);
      }
    }
    _syncValueBar();
    _gridFocus.requestFocus();
  }

  KeyEventResult _handleValueBarKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) {
        _syncValueBar();
        _gridFocus.requestFocus();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyDownEvent) _commitValueBar();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      if (event is KeyDownEvent) {
        _commitValueBar();
        final table = ProjectState.instance.activeTable.value;
        if (table != null && table.columns.isNotEmpty) {
          _advanceTab(
            table,
            forward: !HardwareKeyboard.instance.isShiftPressed,
          );
        }
        _gridFocus.requestFocus();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ---------------------------------------------------------------------------
  // Selection helpers for menus & clipboard
  // ---------------------------------------------------------------------------

  CellRange? _materializedSelectionRange(DTODataTable table) {
    final materialized = _rowCount(table);
    final colCount = table.columns.length;
    if (materialized <= 0 || colCount <= 0) return null;
    final limitRows = _selection.kind == SelectionKind.all
        ? materialized
        : _displayRowCount(table);
    final range = _selection.effectiveRange(limitRows, colCount);
    if (range == null || range.top >= materialized) return null;
    return CellRange(
      range.top,
      range.left,
      math.min(range.bottom, materialized - 1),
      range.right,
    );
  }

  static bool _isTableBlank(DTODataTable table) {
    for (final column in table.columns) {
      if (column.role == DTOColumnRole.text) {
        if (column.textData.any((value) => value.isNotEmpty)) return false;
      } else if (column.data.any((value) => !value.isNaN)) {
        return false;
      }
    }
    return true;
  }

  static int _positiveMod(int value, int modulus) {
    if (modulus <= 0) return 0;
    final result = value % modulus;
    return result < 0 ? result + modulus : result;
  }

  static double _rawNumberAt(DTODataTable table, int row, int col) {
    if (row < 0 || col < 0 || col >= table.columns.length) return double.nan;
    final column = table.columns[col];
    if (column.role == DTOColumnRole.text) {
      if (row >= column.textData.length) return double.nan;
      return tryParseLocalized(column.textData[row]) ?? double.nan;
    }
    if (row >= column.data.length) return double.nan;
    return column.data[row];
  }

  static String _rawTextAt(DTODataTable table, int row, int col) {
    if (row < 0 || col < 0 || col >= table.columns.length) return '';
    final column = table.columns[col];
    if (column.role == DTOColumnRole.text) {
      return row < column.textData.length ? column.textData[row] : '';
    }
    final value = row < column.data.length ? column.data[row] : double.nan;
    return value.isNaN ? '' : formatEditableNumber(value);
  }

  static String _serializeTsvText(String text) {
    if (text.contains('\t') ||
        text.contains('\n') ||
        text.contains('\r') ||
        text.contains('"')) {
      return '"${text.replaceAll('"', '""')}"';
    }
    return text;
  }

  static String _serializeTableSelectionTsv(
    DTODataTable table,
    CellRange range,
  ) {
    final buffer = StringBuffer();
    for (var row = range.top; row <= range.bottom; row++) {
      if (row > range.top) buffer.write('\n');
      for (var col = range.left; col <= range.right; col++) {
        if (col > range.left) buffer.write('\t');
        final column = table.columns[col];
        if (column.role == DTOColumnRole.text) {
          final text = row < column.textData.length ? column.textData[row] : '';
          buffer.write(_serializeTsvText(text));
        } else {
          final raw = row < column.data.length ? column.data[row] : double.nan;
          buffer.write(raw.isNaN ? '' : formatEditableNumber(raw));
        }
      }
    }
    return buffer.toString();
  }

  static String _detectClipboardDelimiter(String text) {
    var hasTab = false;
    var hasSemicolon = false;
    var hasComma = false;
    var hasDot = false;
    var inQuotes = false;
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < text.length && text[i + 1] == '"') {
          i++;
          continue;
        }
        inQuotes = !inQuotes;
        continue;
      }
      if (inQuotes) continue;
      if (ch == '\n') break;
      if (ch == '\t') hasTab = true;
      if (ch == ';') hasSemicolon = true;
      if (ch == ',') hasComma = true;
      if (ch == '.') hasDot = true;
    }
    if (hasTab) return '\t';
    if (hasSemicolon) return ';';
    if (hasComma && !hasDot) return ',';
    return '\t';
  }

  /// Parses clipboard text into a rectangular cell grid (ragged rows are
  /// padded by the paste handler). Supports tab/comma/semicolon delimiters
  /// and `"..."` quoting with doubled quotes and embedded newlines/tabs.
  static List<List<String>>? _parseClipboardGrid(String raw) {
    if (raw.isEmpty) return null;
    final text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final delimiter = _detectClipboardDelimiter(text);
    final rows = <List<String>>[];
    var currentRow = <String>[];
    final field = StringBuffer();
    var inQuotes = false;

    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < text.length && text[i + 1] == '"') {
            field.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          field.write(ch);
        }
        continue;
      }
      if (ch == '"' && field.isEmpty) {
        inQuotes = true;
      } else if (ch == delimiter) {
        currentRow.add(field.toString());
        field.clear();
      } else if (ch == '\n') {
        currentRow.add(field.toString());
        field.clear();
        rows.add(currentRow);
        currentRow = <String>[];
      } else {
        field.write(ch);
      }
    }
    if (field.isNotEmpty || currentRow.isNotEmpty) {
      currentRow.add(field.toString());
      rows.add(currentRow);
    }
    while (rows.isNotEmpty && rows.last.every((cell) => cell.isEmpty)) {
      rows.removeLast();
    }
    return rows.isEmpty ? null : rows;
  }

  Future<void> _handleCopy() async {
    final table = ProjectState.instance.activeTable.value;
    if (table == null) return;
    final range = _materializedSelectionRange(table);
    if (range == null) return;
    await Clipboard.setData(
      ClipboardData(text: _serializeTableSelectionTsv(table, range)),
    );
  }

  Future<void> _handleCut() async {
    await _handleCopy();
    final table = ProjectState.instance.activeTable.value;
    if (table != null) _clearSelectedCells(table);
  }

  // ---------------------------------------------------------------------------
  // Paste handler
  // ---------------------------------------------------------------------------

  bool _isPasting = false;

  Future<void> _handlePaste() async {
    if (_isPasting) return;
    _isPasting = true;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final raw = data?.text;
      if (!mounted || raw == null || raw.trim().isEmpty) return;

      final table = ProjectState.instance.activeTable.value;
      if (table == null) return;

      // A blank table is an invitation to import a full clipboard table with
      // headers/delimiters/roles rather than pasting into pre-made columns.
      if (_isTableBlank(table)) {
        ProjectState.instance.handlePaste(raw, displayName: 'Pasted Table');
        return;
      }
      if (!ProjectState.instance.isTableEditable.value) return;

      final grid = _parseClipboardGrid(raw);
      if (grid == null || grid.isEmpty) return;
      final height = grid.length;
      final width = grid.fold<int>(0, (maxWidth, row) {
        return math.max(maxWidth, row.length);
      });
      if (height == 0 || width == 0) return;

      final selectionRange = _materializedSelectionRange(table);
      if (height == 1 &&
          width == 1 &&
          selectionRange != null &&
          selectionRange.cellCount > 1) {
        _broadcastPasteTableCells(table, selectionRange, grid[0][0]);
        _gridFocus.requestFocus();
        return;
      }

      final anchor = _selection.anchor ?? _selection.activeCell;
      final startRow = math.max(0, anchor?.row ?? 0);
      final colCount = table.columns.length;
      if (colCount == 0) {
        ProjectState.instance.handlePaste(raw, displayName: 'Pasted Table');
        return;
      }
      final startCol = math.max(0, anchor?.col ?? 0).clamp(0, colCount - 1);

      // Wide pastes append the missing Y columns instead of silently
      // truncating the right-hand side of the clipboard block.
      final neededCols = startCol + width;
      var workingTable = table;
      if (neededCols > colCount) {
        var missing = neededCols - colCount;
        while (missing > 0) {
          final batch = math.min(missing, 100);
          final err = ProjectState.instance.addTableColumns(
            workingTable.id,
            batch,
            DTOColumnRole.y,
          );
          if (err != null) {
            _snack('Paste failed: $err', error: true);
            return;
          }
          missing -= batch;
        }
        workingTable = ProjectState.instance.activeTable.value ?? workingTable;
      }

      final patches = <DTOCellPatch>[];
      for (var r = 0; r < height; r++) {
        final row = grid[r];
        for (var c = 0; c < width; c++) {
          final colIndex = startCol + c;
          final rawCell = c < row.length ? row[c] : '';
          final column = workingTable.columns[colIndex];
          if (column.role == DTOColumnRole.text) {
            patches.add(
              DTOCellPatch(
                row: BigInt.from(startRow + r),
                col: BigInt.from(colIndex),
                numeric: double.nan,
                text: rawCell,
              ),
            );
          } else {
            patches.add(
              DTOCellPatch(
                row: BigInt.from(startRow + r),
                col: BigInt.from(colIndex),
                numeric: tryParseLocalized(rawCell) ?? double.nan,
                text: '',
              ),
            );
          }
        }
      }

      final err = ProjectState.instance.commitTableCellsBatch(
        workingTable.id,
        patches,
      );
      if (err != null) {
        _snack('Paste failed: $err', error: true);
        return;
      }
      final endRow = startRow + height - 1;
      final endCol = startCol + width - 1;
      _selection.selectSingle(startRow, startCol);
      _selection.extendTo(endRow, endCol);
      _gridFocus.requestFocus();
    } finally {
      _isPasting = false;
    }
  }

  void _broadcastPasteTableCells(
    DTODataTable table,
    CellRange range,
    String rawCell,
  ) {
    final patches = <DTOCellPatch>[];
    final parsed = tryParseLocalized(rawCell) ?? double.nan;
    for (var row = range.top; row <= range.bottom; row++) {
      for (var col = range.left; col <= range.right; col++) {
        final column = table.columns[col];
        if (column.role == DTOColumnRole.text) {
          patches.add(
            DTOCellPatch(
              row: BigInt.from(row),
              col: BigInt.from(col),
              numeric: double.nan,
              text: rawCell,
            ),
          );
        } else {
          patches.add(
            DTOCellPatch(
              row: BigInt.from(row),
              col: BigInt.from(col),
              numeric: parsed,
              text: '',
            ),
          );
        }
      }
    }
    final err = ProjectState.instance.commitTableCellsBatch(table.id, patches);
    if (err != null) _snack('Paste failed: $err', error: true);
  }

  // ---------------------------------------------------------------------------
  // Drag fill handle
  // ---------------------------------------------------------------------------

  void _startFillDrag(PointerDownEvent event) {
    if ((event.buttons & kPrimaryButton) == 0) return;
    final table = ProjectState.instance.activeTable.value;
    if (table == null || table.columns.isEmpty) return;
    if (_isEditing || _renamingCol != null) return;
    final source = _materializedSelectionRange(table);
    if (source == null) return;
    _gridFocus.requestFocus();
    _isDraggingCells = false;
    _rowDragAnchor = null;
    _colDragAnchor = null;
    setState(() {
      _fillDragSource = source;
      _fillPreviewRange = null;
    });
  }

  void _updateFillPreview(Offset globalPosition) {
    final source = _fillDragSource;
    if (source == null) return;
    final table = ProjectState.instance.activeTable.value;
    if (table == null || table.columns.isEmpty) return;
    final box =
        _dataViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final local = box.globalToLocal(globalPosition);
    final dataDy = local.dy - (_headerHeight + 1.0);
    final verticalOffset = _verticalController.hasClients
        ? _verticalController.offset
        : 0.0;
    final horizontalOffset = _horizontalController.hasClients
        ? _horizontalController.offset
        : 0.0;
    final displayRows = _displayRowCount(table);
    final targetRow = ((dataDy + verticalOffset) / _rowHeight)
        .floor()
        .clamp(0, math.max(0, displayRows - 1))
        .toInt();
    final targetCol = _columnAtContentX(
      table,
      local.dx + horizontalOffset,
    ).clamp(0, table.columns.length - 1).toInt();
    final extension = _computeFillExtension(source, targetRow, targetCol);
    if (extension == _fillPreviewRange) return;
    setState(() => _fillPreviewRange = extension);
  }

  CellRange? _computeFillExtension(
    CellRange source,
    int targetRow,
    int targetCol,
  ) {
    final verticalOverhang = targetRow < source.top
        ? source.top - targetRow
        : targetRow > source.bottom
        ? targetRow - source.bottom
        : 0;
    final horizontalOverhang = targetCol < source.left
        ? source.left - targetCol
        : targetCol > source.right
        ? targetCol - source.right
        : 0;
    if (verticalOverhang == 0 && horizontalOverhang == 0) return null;
    if (verticalOverhang >= horizontalOverhang) {
      if (targetRow > source.bottom) {
        return CellRange(
          source.bottom + 1,
          source.left,
          targetRow,
          source.right,
        );
      }
      return CellRange(targetRow, source.left, source.top - 1, source.right);
    }
    if (targetCol > source.right) {
      return CellRange(source.top, source.right + 1, source.bottom, targetCol);
    }
    return CellRange(source.top, targetCol, source.bottom, source.left - 1);
  }

  void _commitFill(CellRange source, CellRange extension) {
    final table = ProjectState.instance.activeTable.value;
    if (table == null || table.columns.isEmpty) return;
    if (source.right >= table.columns.length) return;
    if (extension.right >= table.columns.length) return;
    final vertical =
        extension.top > source.bottom || extension.bottom < source.top;
    final patches = <DTOCellPatch>[];
    if (vertical) {
      final below = extension.top > source.bottom;
      for (var col = source.left; col <= source.right; col++) {
        final column = table.columns[col];
        if (column.role == DTOColumnRole.text) {
          for (var row = extension.top; row <= extension.bottom; row++) {
            final sourceRow =
                source.top + _positiveMod(row - source.top, source.height);
            patches.add(
              DTOCellPatch(
                row: BigInt.from(row),
                col: BigInt.from(col),
                numeric: double.nan,
                text: _rawTextAt(table, sourceRow, col),
              ),
            );
          }
          continue;
        }

        final points = <({int row, double value})>[];
        for (var row = source.top; row <= source.bottom; row++) {
          final value = _rawNumberAt(table, row, col);
          if (value.isFinite) points.add((row: row, value: value));
        }
        double? step;
        if (points.length >= 2) {
          final first = points.first;
          final last = points.last;
          final span = last.row - first.row;
          if (span > 0) step = (last.value - first.value) / span;
        }

        for (var row = extension.top; row <= extension.bottom; row++) {
          final double value;
          if (step != null) {
            if (below) {
              final anchor = points.last;
              value = anchor.value + step * (row - anchor.row);
            } else {
              final anchor = points.first;
              value = anchor.value - step * (anchor.row - row);
            }
          } else {
            final sourceRow =
                source.top + _positiveMod(row - source.top, source.height);
            value = _rawNumberAt(table, sourceRow, col);
          }
          patches.add(
            DTOCellPatch(
              row: BigInt.from(row),
              col: BigInt.from(col),
              numeric: value,
              text: '',
            ),
          );
        }
      }
    } else {
      final right = extension.left > source.right;
      for (var row = source.top; row <= source.bottom; row++) {
        final points = <({int col, double value})>[];
        for (var col = source.left; col <= source.right; col++) {
          final column = table.columns[col];
          if (column.role == DTOColumnRole.text) continue;
          final value = _rawNumberAt(table, row, col);
          if (value.isFinite) points.add((col: col, value: value));
        }
        double? step;
        if (points.length >= 2) {
          final first = points.first;
          final last = points.last;
          final span = last.col - first.col;
          if (span > 0) step = (last.value - first.value) / span;
        }

        for (var col = extension.left; col <= extension.right; col++) {
          final targetColumn = table.columns[col];
          final targetIsText = targetColumn.role == DTOColumnRole.text;
          if (step != null) {
            final double value;
            if (right) {
              final anchor = points.last;
              value = anchor.value + step * (col - anchor.col);
            } else {
              final anchor = points.first;
              value = anchor.value - step * (anchor.col - col);
            }
            if (targetIsText) {
              patches.add(
                DTOCellPatch(
                  row: BigInt.from(row),
                  col: BigInt.from(col),
                  numeric: double.nan,
                  text: formatEditableNumber(value),
                ),
              );
            } else {
              patches.add(
                DTOCellPatch(
                  row: BigInt.from(row),
                  col: BigInt.from(col),
                  numeric: value,
                  text: '',
                ),
              );
            }
            continue;
          }

          final sourceCol =
              source.left + _positiveMod(col - source.left, source.width);
          final sourceColumn = table.columns[sourceCol];
          if (targetIsText) {
            final text = sourceColumn.role == DTOColumnRole.text
                ? _rawTextAt(table, row, sourceCol)
                : formatEditableNumber(_rawNumberAt(table, row, sourceCol));
            patches.add(
              DTOCellPatch(
                row: BigInt.from(row),
                col: BigInt.from(col),
                numeric: double.nan,
                text: text,
              ),
            );
          } else {
            final value = sourceColumn.role == DTOColumnRole.text
                ? (tryParseLocalized(_rawTextAt(table, row, sourceCol)) ??
                      double.nan)
                : _rawNumberAt(table, row, sourceCol);
            patches.add(
              DTOCellPatch(
                row: BigInt.from(row),
                col: BigInt.from(col),
                numeric: value,
                text: '',
              ),
            );
          }
        }
      }
    }
    if (patches.isEmpty) return;
    final err = ProjectState.instance.commitTableCellsBatch(table.id, patches);
    if (err != null) {
      _snack('Fill failed: $err', error: true);
      return;
    }
    final fullTop = math.min(source.top, extension.top);
    final fullLeft = math.min(source.left, extension.left);
    final fullBottom = math.max(source.bottom, extension.bottom);
    final fullRight = math.max(source.right, extension.right);
    _selection.selectSingle(fullTop, fullLeft);
    _selection.extendTo(fullBottom, fullRight);
    _gridFocus.requestFocus();
  }

  // ---------------------------------------------------------------------------
  // Edit mode & focus handoff
  // ---------------------------------------------------------------------------

  void _enterEditMode(
    DTODataTable table,
    int row,
    int col, {
    String? initialText,
  }) {
    if (!ProjectState.instance.isTableEditable.value) return;
    if (col < 0 || col >= table.columns.length || row < 0) return;
    final colData = table.columns[col];
    final String existing;
    if (colData.role == DTOColumnRole.text) {
      existing = row < colData.textData.length ? colData.textData[row] : '';
    } else {
      final raw = row < colData.data.length ? colData.data[row] : double.nan;
      existing = formatEditableNumber(raw);
    }
    final text = initialText ?? existing;
    _editController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    setState(() {
      _editingRow = row;
      _editingCol = col;
      _editOriginalValue = existing;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_editingRow != row || _editingCol != col) return;
      _editorFocus.requestFocus();
      _editController.selection = TextSelection.collapsed(
        offset: _editController.text.length,
      );
    });
    _scrollCellIntoView(row, col);
  }

  /// Leaves Edit mode. Requests grid focus BEFORE clearing the editing cell in
  /// setState so primaryFocus never transits through null/rootScope.
  void _exitEditMode({required bool commit, bool restoreGridFocus = true}) {
    final row = _editingRow;
    final col = _editingCol;
    if (row == null || col == null) {
      if (restoreGridFocus) _gridFocus.requestFocus();
      return;
    }
    final text = _editController.text;
    final original = _editOriginalValue;
    if (commit && text != original) {
      final table = ProjectState.instance.activeTable.value;
      if (table != null && row >= 0 && col >= 0 && col < table.columns.length) {
        final err = ProjectState.instance.commitTableCell(
          table.id,
          row,
          col,
          text,
        );
        if (err != null) _snack('Edit failed: $err', error: true);
      }
    }
    if (restoreGridFocus) _gridFocus.requestFocus();
    if (!mounted) return;
    setState(() {
      _editingRow = null;
      _editingCol = null;
      _editOriginalValue = '';
    });
  }

  void _enterEditOnActive({String? initialText}) {
    final table = ProjectState.instance.activeTable.value;
    if (table == null || table.columns.isEmpty) return;
    if (!ProjectState.instance.isTableEditable.value) return;
    final coord = _activeCoord(table);
    if (_selection.kind != SelectionKind.cellRange ||
        _selection.focus != coord) {
      _selection.selectSingle(coord.row, coord.col);
    }
    _enterEditMode(table, coord.row, coord.col, initialText: initialText);
  }

  CellCoord _activeCoord(DTODataTable table) {
    final current = _selection.activeCell ?? const CellCoord(0, 0);
    final maxRows = _displayRowCount(table);
    final maxCols = table.columns.length;
    if (maxCols <= 0) return const CellCoord(0, 0);
    return current.clamped(maxRows, maxCols);
  }

  // ---------------------------------------------------------------------------
  // Navigation helpers
  // ---------------------------------------------------------------------------

  void _moveBy(DTODataTable table, int dr, int dc, {required bool extend}) {
    if (table.columns.isEmpty) return;
    _selection.moveBy(
      dr,
      dc,
      maxRows: _displayRowCount(table),
      maxCols: table.columns.length,
      extend: extend,
    );
  }

  void _advanceTab(DTODataTable table, {required bool forward}) {
    if (table.columns.isEmpty) return;
    _selection.advanceTab(
      forward: forward,
      maxRows: _displayRowCount(table),
      maxCols: table.columns.length,
    );
  }

  void _advanceEnter(DTODataTable table, {required bool forward}) {
    if (table.columns.isEmpty) return;
    _selection.advanceEnter(
      forward: forward,
      maxRows: _displayRowCount(table),
      maxCols: table.columns.length,
    );
  }

  int _pageRows() {
    if (_verticalController.hasClients) {
      final viewport = _verticalController.position.viewportDimension;
      if (viewport > 0) {
        return math.max(1, (viewport / _rowHeight).floor() - 1);
      }
    }
    return 10;
  }

  void _pageMove(
    DTODataTable table, {
    required bool down,
    required bool extend,
  }) {
    if (table.columns.isEmpty) return;
    final page = _pageRows();
    final active = _activeCoord(table);
    final dr = down ? page : -page;
    final wanted = active.row + dr;
    final maxRows = math.max(
      _displayRowCount(table),
      math.max(1, wanted + _trailingGhostRows + 1),
    );
    _selection.moveBy(
      dr,
      0,
      maxRows: maxRows,
      maxCols: table.columns.length,
      extend: extend,
    );
  }

  int _lastMaterializedRow(DTODataTable table) {
    final rows = _rowCount(table);
    return rows > 0 ? rows - 1 : 0;
  }

  void _jumpTo(DTODataTable table, int row, int col, {required bool extend}) {
    if (table.columns.isEmpty) return;
    final maxRow = math.max(0, _displayRowCount(table) - 1);
    final r = row.clamp(0, maxRow);
    final c = col.clamp(0, table.columns.length - 1);
    if (extend) {
      _selection.extendTo(r, c);
    } else {
      _selection.selectSingle(r, c);
    }
  }

  void _clearSelectedCells(DTODataTable table) {
    if (!ProjectState.instance.isTableEditable.value) return;
    if (table.columns.isEmpty) return;
    final materialized = _rowCount(table);
    if (materialized <= 0) return;
    final colCount = table.columns.length;
    final limitRows = _selection.kind == SelectionKind.all
        ? materialized
        : _displayRowCount(table);
    final range = _selection.effectiveRange(limitRows, colCount);
    if (range == null) return;
    if (range.top >= materialized) return;
    final top = range.top;
    final bottom = math.min(range.bottom, materialized - 1);
    final left = range.left.clamp(0, colCount - 1);
    final right = range.right.clamp(0, colCount - 1);
    if (top > bottom || left > right) return;
    final err = ProjectState.instance.clearTableCellsRange(
      table.id,
      top,
      bottom,
      left,
      right,
    );
    if (err != null) _snack('Clear failed: $err', error: true);
  }

  void _selectAllCells(DTODataTable table) {
    final rows = _rowCount(table);
    final cols = table.columns.length;
    if (rows <= 0 || cols <= 0) return;
    _selection.selectAll(rows, cols);
  }

  /// Ensures the active cell is visible in both scroll views.
  void _scheduleSelectionIntoView() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final active = _selection.activeCell;
      if (active == null) return;
      _scrollCellIntoView(active.row, active.col);
    });
  }

  void _scrollCellIntoView(int row, int col) {
    if (_verticalController.hasClients) {
      final position = _verticalController.position;
      final viewportHeight = position.viewportDimension;
      final currentOffset = position.pixels;
      final cellTop = row * _rowHeight;
      final cellBottom = cellTop + _rowHeight;
      if (cellTop < currentOffset) {
        _verticalController.jumpTo(
          cellTop.clamp(0.0, position.maxScrollExtent),
        );
      } else if (cellBottom > currentOffset + viewportHeight) {
        _verticalController.jumpTo(
          (cellBottom - viewportHeight).clamp(0.0, position.maxScrollExtent),
        );
      }
    }
    if (_horizontalController.hasClients) {
      final position = _horizontalController.position;
      final viewportWidth = position.viewportDimension;
      final currentOffsetX = position.pixels;
      final table = ProjectState.instance.activeTable.value;
      final colWidth = table != null && col >= 0 && col < table.columns.length
          ? _colWidth(table, col)
          : _dataColWidth;
      final cellLeft = table != null && col >= 0 && col < table.columns.length
          ? _columnLeft(table, col)
          : col * _dataColWidth;
      final cellRight = cellLeft + colWidth;
      if (cellLeft < currentOffsetX) {
        _horizontalController.jumpTo(
          cellLeft.clamp(0.0, position.maxScrollExtent),
        );
      } else if (cellRight > currentOffsetX + viewportWidth) {
        _horizontalController.jumpTo(
          (cellRight - viewportWidth).clamp(0.0, position.maxScrollExtent),
        );
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Keyboard routing
  // ---------------------------------------------------------------------------

  bool _isGridEventContext() {
    if (!mounted) return false;
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return false;
    if (primary == _gridFocus || primary == _editorFocus) return true;
    return primary.ancestors.any(
      (ancestor) => ancestor == _gridFocus || ancestor == _editorFocus,
    );
  }

  static bool _isPrintableChar(String ch) {
    if (ch.isEmpty) return false;
    for (final rune in ch.runes) {
      if (rune < 0x20 || rune == 0x7f) return false;
    }
    return true;
  }

  static bool _isNumericInputChar(String ch) {
    if (ch.length != 1) return false;
    return '0123456789-+.,eE'.contains(ch);
  }

  KeyEventResult _handleGridKeyEvent(FocusNode node, KeyEvent event) {
    if (!_isGridEventContext()) return KeyEventResult.ignored;
    if (_valueBarFocus.hasFocus) return KeyEventResult.ignored;

    if (_renamingCol != null) {
      if (event is KeyDownEvent) {
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.escape) {
          _cancelRename();
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.tab) {
          final table = ProjectState.instance.activeTable.value;
          final col = _renamingCol;
          if (table != null &&
              col != null &&
              col >= 0 &&
              col < table.columns.length) {
            _commitRename(table, col, _renameController.text);
          } else {
            _cancelRename();
          }
          return KeyEventResult.handled;
        }
      }
      return KeyEventResult.ignored;
    }

    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }

    final table = ProjectState.instance.activeTable.value;
    final isEditing = _isEditing;
    final hk = HardwareKeyboard.instance;
    final ctrl = hk.isControlPressed || hk.isMetaPressed;
    final alt = hk.isAltPressed;
    final shift = hk.isShiftPressed;
    final key = event.logicalKey;

    if (ctrl) {
      if (isEditing) return KeyEventResult.ignored;
      if (alt) return KeyEventResult.ignored;
      if (table == null || table.columns.isEmpty) {
        return KeyEventResult.ignored;
      }
      if (key == LogicalKeyboardKey.keyA) {
        _selectAllCells(table);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyC && !shift) {
        _handleCopy();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyX && !shift) {
        _handleCut();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyV && !shift) {
        _handlePaste();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.home) {
        _jumpTo(table, 0, 0, extend: shift);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.end) {
        _jumpTo(
          table,
          _lastMaterializedRow(table),
          table.columns.length - 1,
          extend: shift,
        );
        return KeyEventResult.handled;
      }
      // Let MainLayout / TextField handle every other Ctrl chord
      // (Ctrl+Z/Y/S/F/H/O/N/E/…).
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.escape) {
      if (isEditing) {
        _exitEditMode(commit: false);
      } else {
        _selection.collapseToAnchor();
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.f2) {
      if (!isEditing && ProjectState.instance.isTableEditable.value) {
        _enterEditOnActive();
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.tab) {
      if (isEditing) {
        _exitEditMode(commit: true);
      }
      if (table != null && table.columns.isNotEmpty) {
        _advanceTab(table, forward: !shift);
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (isEditing) {
        _exitEditMode(commit: true);
      }
      if (table != null && table.columns.isNotEmpty) {
        _advanceEnter(table, forward: !shift);
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      if (isEditing) {
        if (key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight) {
          // Let the text field move its caret.
          return KeyEventResult.ignored;
        }
        _exitEditMode(commit: true);
        if (table != null && table.columns.isNotEmpty) {
          final dr = key == LogicalKeyboardKey.arrowUp ? -1 : 1;
          _moveBy(table, dr, 0, extend: shift);
        }
        return KeyEventResult.handled;
      }
      if (table != null && table.columns.isNotEmpty) {
        int dr = 0;
        int dc = 0;
        if (key == LogicalKeyboardKey.arrowUp) dr = -1;
        if (key == LogicalKeyboardKey.arrowDown) dr = 1;
        if (key == LogicalKeyboardKey.arrowLeft) dc = -1;
        if (key == LogicalKeyboardKey.arrowRight) dc = 1;
        _moveBy(table, dr, dc, extend: shift);
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.home) {
      if (isEditing) return KeyEventResult.ignored;
      if (table != null && table.columns.isNotEmpty) {
        final active = _activeCoord(table);
        _jumpTo(table, active.row, 0, extend: shift);
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.end) {
      if (isEditing) return KeyEventResult.ignored;
      if (table != null && table.columns.isNotEmpty) {
        final active = _activeCoord(table);
        _jumpTo(table, active.row, table.columns.length - 1, extend: shift);
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.pageUp ||
        key == LogicalKeyboardKey.pageDown) {
      if (isEditing) return KeyEventResult.ignored;
      if (table != null && table.columns.isNotEmpty) {
        _pageMove(
          table,
          down: key == LogicalKeyboardKey.pageDown,
          extend: shift,
        );
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.delete) {
      if (isEditing) return KeyEventResult.ignored;
      if (table != null) _clearSelectedCells(table);
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.backspace) {
      if (isEditing) return KeyEventResult.ignored;
      if (table != null && table.columns.isNotEmpty) {
        _enterEditOnActive(initialText: '');
      }
      return KeyEventResult.handled;
    }

    // Type-to-replace: printable characters in Navigation mode start editing
    // with that character. Numeric columns only accept numeric glyphs so
    // shortcuts such as `?` (Shift+/) still reach MainLayout.
    //
    // Never run this while the inline editor is focused. Windows delivers
    // printable key events up the focus chain even when EditableText already
    // handled the text input; re-entering edit mode here would replace the
    // buffer with each new character ("1" -> "2" -> "3" ...).
    if (!isEditing && event is KeyDownEvent && !alt) {
      final ch = event.character;
      if (ch != null &&
          _isPrintableChar(ch) &&
          table != null &&
          table.columns.isNotEmpty) {
        final col = _activeCoord(table).col;
        final isTextColumn = table.columns[col].role == DTOColumnRole.text;
        if (isTextColumn || _isNumericInputChar(ch)) {
          if (ProjectState.instance.isTableEditable.value) {
            _enterEditOnActive(initialText: ch);
          }
          return KeyEventResult.handled;
        }
      }
    }

    return KeyEventResult.ignored;
  }

  // ---------------------------------------------------------------------------
  // Mouse selection & drag behavior
  // ---------------------------------------------------------------------------

  void _handleCellPointerDown(
    DTODataTable tableData,
    int row,
    int col,
    PointerDownEvent event,
  ) {
    if (_isEditing && _editingRow == row && _editingCol == col) return;
    if ((event.buttons & kSecondaryButton) != 0) {
      _isDraggingCells = false;
      _rowDragAnchor = null;
      _colDragAnchor = null;
      if (_isEditing) _exitEditMode(commit: true);
      if (_renamingCol != null) {
        _commitRename(tableData, _renamingCol!, _renameController.text);
      }
      _gridFocus.requestFocus();
      final range = _selection.effectiveRange(
        _displayRowCount(tableData),
        tableData.columns.length,
      );
      final insideSelection = range != null && range.contains(row, col);
      if (!insideSelection) _selection.selectSingle(row, col);
      _showCellMenu(event.position, tableData, row, col);
      return;
    }
    if ((event.buttons & kPrimaryButton) == 0) return;
    final isDoubleClick =
        _lastCellClickRow == row &&
        _lastCellClickCol == col &&
        event.timeStamp >= _lastCellClickTime &&
        event.timeStamp - _lastCellClickTime <= _doubleClickWindow;
    _lastCellClickRow = row;
    _lastCellClickCol = col;
    _lastCellClickTime = event.timeStamp;
    if (isDoubleClick) {
      _isDraggingCells = false;
      _rowDragAnchor = null;
      _colDragAnchor = null;
      _handleCellDoubleTap(tableData, row, col);
      return;
    }
    _handleCellTap(tableData, row, col);
    _rowDragAnchor = null;
    _colDragAnchor = null;
    _isDraggingCells = true;
  }

  void _handleCellTap(DTODataTable tableData, int row, int col) {
    if (_isEditing && _editingRow == row && _editingCol == col) return;
    if (_isEditing) _exitEditMode(commit: true);
    if (_renamingCol != null) {
      _commitRename(tableData, _renamingCol!, _renameController.text);
    }
    _gridFocus.requestFocus();
    final shift = HardwareKeyboard.instance.isShiftPressed;
    if (shift && _selection.anchor != null) {
      _selection.extendTo(row, col);
    } else {
      _selection.selectSingle(row, col);
    }
    _scrollCellIntoView(row, col);
  }

  void _handleCellDoubleTap(DTODataTable tableData, int row, int col) {
    if (!ProjectState.instance.isTableEditable.value) return;
    if (_isEditing) {
      if (_editingRow == row && _editingCol == col) return;
      _exitEditMode(commit: true);
    }
    _gridFocus.requestFocus();
    _selection.selectSingle(row, col);
    _enterEditMode(tableData, row, col);
  }

  void _handlePanelPointerMove(PointerMoveEvent event) {
    if (_fillDragSource != null) {
      _updateFillPreview(event.position);
      return;
    }
    if (!_isDraggingCells && _rowDragAnchor == null && _colDragAnchor == null) {
      return;
    }
    final table = ProjectState.instance.activeTable.value;
    if (table == null || table.columns.isEmpty) return;
    final box =
        _dataViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final local = box.globalToLocal(event.position);
    final size = box.size;
    // The keyed box wraps the visible horizontal viewport (header + rows),
    // so local.dx is viewport-relative; local.dy includes the sticky header.
    final dataDy = local.dy - (_headerHeight + 1.0);
    final dataHeight = math.max(0.0, size.height - (_headerHeight + 1.0));

    if (_rowDragAnchor != null) {
      _autoScrollVerticalForDrag(dataDy, dataHeight);
      final verticalOffset = _verticalController.hasClients
          ? _verticalController.offset
          : 0.0;
      final displayRows = _displayRowCount(table);
      final row = ((dataDy + verticalOffset) / _rowHeight)
          .floor()
          .clamp(0, math.max(0, displayRows - 1))
          .toInt();
      _selection.extendRowsTo(row);
      return;
    }
    if (_colDragAnchor != null) {
      _autoScrollHorizontalForDrag(local.dx, size.width);
      final horizontalOffset = _horizontalController.hasClients
          ? _horizontalController.offset
          : 0.0;
      final col = _columnAtContentX(table, local.dx + horizontalOffset);
      _selection.extendColumnsTo(col);
      ProjectState.instance.selectColumn(table.id, col);
      return;
    }

    _autoScrollVerticalForDrag(dataDy, dataHeight);
    _autoScrollHorizontalForDrag(local.dx, size.width);

    final verticalOffset = _verticalController.hasClients
        ? _verticalController.offset
        : 0.0;
    final horizontalOffset = _horizontalController.hasClients
        ? _horizontalController.offset
        : 0.0;
    final displayRows = _displayRowCount(table);
    final row = ((dataDy + verticalOffset) / _rowHeight)
        .floor()
        .clamp(0, math.max(0, displayRows - 1))
        .toInt();
    final col = _columnAtContentX(table, local.dx + horizontalOffset);
    _selection.extendTo(row, col);
  }

  void _autoScrollVerticalForDrag(double dataDy, double dataHeight) {
    if (!_verticalController.hasClients) return;
    final position = _verticalController.position;
    double? target;
    if (dataDy < _rowHeight * 0.75 && position.pixels > 0) {
      target = position.pixels - _rowHeight;
    } else if (dataDy > dataHeight - _rowHeight * 0.75 &&
        position.pixels < position.maxScrollExtent) {
      target = position.pixels + _rowHeight;
    }
    if (target != null) {
      _verticalController.jumpTo(target.clamp(0.0, position.maxScrollExtent));
    }
  }

  void _autoScrollHorizontalForDrag(double dx, double width) {
    if (!_horizontalController.hasClients) return;
    final position = _horizontalController.position;
    double? target;
    if (dx < 24 && position.pixels > 0) {
      target = position.pixels - _dataColWidth * 0.5;
    } else if (dx > width - 24 && position.pixels < position.maxScrollExtent) {
      target = position.pixels + _dataColWidth * 0.5;
    }
    if (target != null) {
      _horizontalController.jumpTo(target.clamp(0.0, position.maxScrollExtent));
    }
  }

  void _endPointerDrag() {
    final source = _fillDragSource;
    final extension = _fillPreviewRange;
    final hadFill = source != null || extension != null;
    _isDraggingCells = false;
    _rowDragAnchor = null;
    _colDragAnchor = null;
    _fillDragSource = null;
    _fillPreviewRange = null;
    if (hadFill && mounted) setState(() {});
    if (source != null && extension != null) _commitFill(source, extension);
  }

  void _cancelPointerDrag() {
    final hadFill = _fillDragSource != null || _fillPreviewRange != null;
    _isDraggingCells = false;
    _rowDragAnchor = null;
    _colDragAnchor = null;
    _fillDragSource = null;
    _fillPreviewRange = null;
    if (hadFill && mounted) setState(() {});
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      controller: _columnMenuController,
      style: _contextMenuStyle(),
      menuChildren: _columnMenuChildren,
      child: Listener(
        key: _panelKey,
        onPointerDown: (_) {
          if (_columnMenuController.isOpen) _columnMenuController.close();
        },
        onPointerMove: _handlePanelPointerMove,
        onPointerUp: (_) => _endPointerDrag(),
        onPointerCancel: (_) => _cancelPointerDrag(),
        child: FocusScope(
          node: _tableFocusScope,
          child: Actions(
            actions: <Type, Action<Intent>>{
              NextFocusIntent: _DoNothingFocusAction(),
              PreviousFocusIntent: _DoNothingFocusAction(),
            },
            child: Focus(
              focusNode: _gridFocus,
              onKeyEvent: _handleGridKeyEvent,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () {
                  if (_renamingCol == null &&
                      !_isEditing &&
                      !_valueBarFocus.hasFocus) {
                    _gridFocus.requestFocus();
                  }
                },
                child: ValueListenableBuilder<DTODataTable?>(
                  valueListenable: ProjectState.instance.activeTable,
                  builder: (context, tableData, child) {
                    if (tableData == null) {
                      return Center(
                        child: Text(
                          'No table selected.',
                          style: TextStyle(color: PrimeTheme.textSecondary),
                        ),
                      );
                    }
                    return ValueListenableBuilder<bool>(
                      valueListenable: ProjectState.instance.isTableEditable,
                      builder: (context, isEditable, child) {
                        return _buildGrid(tableData, isEditable);
                      },
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGrid(DTODataTable tableData, bool isEditable) {
    final int materializedRows = _rowCount(tableData);
    final int colCount = tableData.columns.length;
    final int displayRowCount = _displayRowCount(tableData);
    final rangeRowCount = _selection.kind == SelectionKind.all
        ? materializedRows
        : displayRowCount;
    final selectionRange = _selection.effectiveRange(rangeRowCount, colCount);
    final activeCell =
        _selection.kind == SelectionKind.cellRange ||
            _selection.kind == SelectionKind.all
        ? _selection.activeCell
        : null;

    return Container(
      color: PrimeTheme.panelBackground,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildValueBar(tableData, isEditable, selectionRange, activeCell),
          Expanded(
            // Desktop ScrollBehavior auto-wraps every vertical Scrollable in
            // a Scrollbar. Disable that here so the synchronized row-number
            // gutter gets none, and the data grid keeps only its explicit
            // horizontal and far-right vertical scrollbars.
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(
                context,
              ).copyWith(scrollbars: false),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Fixed left `#` row-index gutter: sticky top header + virtual rows.
                  SizedBox(
                    width: _indexColWidth,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildFixedHeaderCell('#', materializedRows, colCount),
                        _buildHeaderDivider(),
                        Expanded(
                          child: ListView.builder(
                            controller: _gutterController,
                            itemExtent: _rowHeight,
                            addAutomaticKeepAlives: false,
                            addRepaintBoundaries: true,
                            itemCount: displayRowCount,
                            itemBuilder: (context, rowIndex) {
                              final isRowSelected = _selection.isRowSelected(
                                rowIndex,
                              );
                              return _buildRowIndexCell(
                                tableData,
                                rowIndex,
                                isRowSelected,
                                rowIndex >= materializedRows,
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                  // Horizontally scrollable data columns with sticky header row.
                  Expanded(
                    child: SizedBox(
                      key: _dataViewportKey,
                      child: Scrollbar(
                        controller: _horizontalController,
                        thumbVisibility: true,
                        child: SingleChildScrollView(
                          controller: _horizontalController,
                          scrollDirection: Axis.horizontal,
                          child: SizedBox(
                            width: _columnsTotalWidth(tableData),
                            child: Stack(
                              children: [
                                Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    _buildHeaderRow(tableData, colCount),
                                    _buildHeaderDivider(),
                                    Expanded(
                                      child: Scrollbar(
                                        controller: _verticalController,
                                        thumbVisibility: true,
                                        child: ListView.builder(
                                          controller: _verticalController,
                                          itemExtent: _rowHeight,
                                          addAutomaticKeepAlives: false,
                                          addRepaintBoundaries: true,
                                          itemCount: displayRowCount,
                                          itemBuilder: (context, rowIndex) {
                                            return _buildDataRow(
                                              tableData,
                                              rowIndex,
                                              colCount,
                                              isEditable,
                                              selectionRange,
                                              activeCell,
                                            );
                                          },
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                Positioned(
                                  top: _headerHeight + 1.0,
                                  left: 0,
                                  right: 0,
                                  bottom: 0,
                                  child: ClipRect(
                                    child: AnimatedBuilder(
                                      animation: _verticalController,
                                      builder: (context, child) {
                                        return _buildGridOverlay(
                                          tableData,
                                          isEditable,
                                        );
                                      },
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          _buildHeaderDivider(),
          _buildStatsFooter(tableData),
        ],
      ),
    );
  }

  Widget _buildValueBar(
    DTODataTable tableData,
    bool isEditable,
    CellRange? selectionRange,
    CellCoord? activeCell,
  ) {
    final colCount = tableData.columns.length;
    var badge = '';
    if (colCount > 0) {
      if (selectionRange != null && selectionRange.cellCount > 1) {
        badge = '${selectionRange.height}×${selectionRange.width} selected';
      } else if (activeCell != null) {
        final coord = activeCell.clamped(_displayRowCount(tableData), colCount);
        final column = tableData.columns[coord.col];
        badge =
            'R${coord.row + 1} · ${column.name} [${_roleBadge(column.role)}]';
      }
    }

    return Container(
      key: const ValueKey('table-value-bar'),
      height: _valueBarHeight,
      padding: const EdgeInsets.symmetric(horizontal: 8.0),
      decoration: BoxDecoration(
        color: PrimeTheme.backgroundDark.withValues(alpha: 0.35),
        border: Border(
          bottom: BorderSide(
            color: PrimeTheme.borderSide.withValues(alpha: 0.5),
          ),
        ),
      ),
      child: Row(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 190),
            child: Text(
              badge,
              key: const ValueKey('table-value-bar-badge'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: PrimeTheme.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Listener(
              onPointerDown: (_) {
                if (_isEditing) _exitEditMode(commit: true);
                final renaming = _renamingCol;
                if (renaming != null) {
                  final table = ProjectState.instance.activeTable.value;
                  if (table != null) {
                    _commitRename(table, renaming, _renameController.text);
                  }
                }
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!mounted) return;
                  _valueBarFocus.requestFocus();
                });
              },
              child: TextField(
                key: const ValueKey('table-value-bar-field'),
                controller: _valueBarController,
                focusNode: _valueBarFocus,
                readOnly: !isEditable,
                style: TextStyle(fontSize: 12, color: PrimeTheme.textPrimary),
                decoration: InputDecoration(
                  isDense: true,
                  isCollapsed: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 6.0),
                  hintText: 'Active cell value',
                  hintStyle: TextStyle(
                    fontSize: 12,
                    color: PrimeTheme.textSecondary.withValues(alpha: 0.5),
                  ),
                  border: InputBorder.none,
                ),
                onSubmitted: (_) => _commitValueBar(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatsFooter(DTODataTable tableData) {
    final range = _materializedSelectionRange(tableData);
    String? statsText;
    if (range != null && range.cellCount > 1) {
      var count = 0;
      var sum = 0.0;
      double? minValue;
      double? maxValue;
      for (var row = range.top; row <= range.bottom; row++) {
        for (var col = range.left; col <= range.right; col++) {
          final column = tableData.columns[col];
          if (column.role == DTOColumnRole.text) continue;
          if (row >= column.data.length) continue;
          final value = column.data[row];
          if (!value.isFinite) continue;
          count++;
          sum += value;
          if (minValue == null || value < minValue) minValue = value;
          if (maxValue == null || value > maxValue) maxValue = value;
        }
      }
      if (count > 0) {
        statsText =
            'Count: $count · Sum: ${formatTableCell(sum)} · '
            'Mean: ${formatTableCell(sum / count)} · '
            'Min: ${formatTableCell(minValue!)} · '
            'Max: ${formatTableCell(maxValue!)}';
      }
    }
    final text =
        statsText ??
        'Arrows/Tab navigate · F2/Double-click edit · Del clear · '
            'Backspace replace · Ctrl+C/V';
    return Container(
      key: const ValueKey('table-stats-footer'),
      height: _statsFooterHeight,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 8.0),
      decoration: BoxDecoration(
        color: PrimeTheme.backgroundDark.withValues(alpha: 0.35),
        border: Border(
          top: BorderSide(color: PrimeTheme.borderSide.withValues(alpha: 0.5)),
        ),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 10, color: PrimeTheme.textSecondary),
      ),
    );
  }

  Widget _buildHeaderDivider() {
    return SizedBox(height: 1, child: ColoredBox(color: PrimeTheme.borderSide));
  }

  TableProperties _tablePropertiesFor(DTODataTable table) {
    try {
      return getTableProperties(nodeId: table.id);
    } catch (_) {
      return fallbackTableProperties(table.name);
    }
  }

  ResolvedTableMappings _tableMappingsFor(
    DTODataTable table,
    TableProperties props,
  ) => resolveTableSeriesMappings(table, props, graphPalette: const <String>[]);

  Widget _buildHeaderRow(DTODataTable tableData, int colCount) {
    final props = _tablePropertiesFor(tableData);
    final mappings = _tableMappingsFor(tableData, props);
    return Container(
      height: _headerHeight,
      color: PrimeTheme.backgroundDark.withValues(alpha: 0.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int i = 0; i < colCount; i++)
            _buildInteractiveHeaderCell(
              tableData,
              i,
              _colWidth(tableData, i),
              mappings,
              mappings.hasMultipleY,
            ),
          _buildAddColumnButton(tableData),
        ],
      ),
    );
  }

  Widget _buildAddColumnButton(DTODataTable tableData) {
    return Tooltip(
      message: 'Add column',
      child: SizedBox(
        width: _addColWidth,
        height: _headerHeight,
        child: InkWell(
          onTap: () => _showAddColumnDialog(tableData),
          borderRadius: BorderRadius.circular(4),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6.0),
            child: Center(
              child: Icon(Icons.add, size: 16, color: PrimeTheme.textSecondary),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showAddColumnDialog(
    DTODataTable tableData, {
    int? insertAt,
  }) async {
    String name = 'Col ${tableData.columns.length + 1}';
    DTOColumnRole role = tableData.columns.any((c) => c.role == DTOColumnRole.x)
        ? DTOColumnRole.y
        : DTOColumnRole.x;
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: PrimeTheme.panelBackground,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(color: PrimeTheme.borderSide),
          ),
          title: Text(
            insertAt == null ? 'Add column' : 'Insert column',
            style: TextStyle(fontSize: 14, color: PrimeTheme.textPrimary),
          ),
          content: StatefulBuilder(
            builder: (ctx, setDialogState) {
              return SizedBox(
                width: 260,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Name',
                      style: TextStyle(
                        fontSize: 11,
                        color: PrimeTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    TextField(
                      controller: TextEditingController(text: name),
                      autofocus: true,
                      style: TextStyle(
                        fontSize: 12,
                        color: PrimeTheme.textPrimary,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 8,
                        ),
                        filled: true,
                        fillColor: PrimeTheme.searchBarBackground,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(4),
                          borderSide: BorderSide(color: PrimeTheme.borderSide),
                        ),
                      ),
                      onChanged: (v) => name = v,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Role',
                      style: TextStyle(
                        fontSize: 11,
                        color: PrimeTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    PrimeSelect<DTOColumnRole>(
                      value: role,
                      options: const {
                        DTOColumnRole.x: 'X: horizontal axis',
                        DTOColumnRole.y: 'Y: data series',
                        DTOColumnRole.xError: '±X: horizontal error',
                        DTOColumnRole.yError: '±Y: vertical error',
                        DTOColumnRole.text: 'T: text / label',
                      },
                      onChanged: (v) => setDialogState(() => role = v),
                    ),
                  ],
                ),
              );
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(
                'Cancel',
                style: TextStyle(color: PrimeTheme.textSecondary),
              ),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(insertAt == null ? 'Add' : 'Insert'),
            ),
          ],
        );
      },
    );
    if (result != true || !mounted) return;
    final String? err;
    if (insertAt == null) {
      err = ProjectState.instance.addTableColumn(tableData.id, name, role);
    } else {
      err = ProjectState.instance.insertTableColumnAt(
        tableData.id,
        insertAt,
        name,
        role,
      );
    }
    if (err != null) {
      _snack(
        insertAt == null
            ? 'Add column failed: $err'
            : 'Insert column failed: $err',
        error: true,
      );
    }
  }

  Widget _buildFixedHeaderCell(String text, int rowCount, int colCount) {
    return GestureDetector(
      key: const ValueKey('table-select-all'),
      onTap: () {
        _gridFocus.requestFocus();
        _selection.selectAll(rowCount, colCount);
      },
      child: Container(
        width: _indexColWidth,
        height: _headerHeight,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: PrimeTheme.backgroundDark.withValues(alpha: 0.5),
          border: Border(
            right: BorderSide(
              color: PrimeTheme.borderSide.withValues(alpha: 0.5),
            ),
          ),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.bold,
            color: PrimeTheme.textPrimary,
          ),
        ),
      ),
    );
  }

  Widget _buildInteractiveHeaderCell(
    DTODataTable tableData,
    int columnIndex,
    double width,
    ResolvedTableMappings mappings,
    bool hasMultipleY,
  ) {
    final col = tableData.columns[columnIndex];
    final errorMapping =
        (col.role == DTOColumnRole.xError ||
                col.role == DTOColumnRole.yError) &&
            hasMultipleY
        ? mappings.errorForColumn(columnIndex)
        : null;
    final roleBadgeText =
        errorMapping?.headerBadge ?? '[${_roleBadge(col.role)}]';
    final isColSelected =
        _selection.kind == SelectionKind.columns &&
            _selection.isColumnSelected(columnIndex) ||
        _selection.kind == SelectionKind.all;
    final isRenaming = _renamingCol == columnIndex;

    Color roleColor = PrimeTheme.textPrimary;
    switch (col.role) {
      case DTOColumnRole.x:
        roleColor = Colors.blueAccent;
        break;
      case DTOColumnRole.y:
        roleColor = Colors.greenAccent;
        break;
      case DTOColumnRole.xError:
        roleColor = Colors.purpleAccent;
        break;
      case DTOColumnRole.yError:
        roleColor = Colors.orangeAccent;
        break;
      case DTOColumnRole.text:
        roleColor = const Color(0xFF2DD4BF);
        break;
    }

    return Container(
      key: ValueKey('table-col-header-$columnIndex'),
      width: width,
      height: _headerHeight,
      decoration: BoxDecoration(
        color: isColSelected
            ? PrimeTheme.primaryAccent.withValues(alpha: 0.2)
            : Colors.transparent,
        border: Border(
          right: BorderSide(
            color: PrimeTheme.borderSide.withValues(alpha: 0.5),
          ),
        ),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: Listener(
              onPointerDown: (event) {
                if (_isEditing) _exitEditMode(commit: true);
                _gridFocus.requestFocus();
                final secondary = (event.buttons & kSecondaryButton) != 0;
                if (secondary) {
                  _colDragAnchor = null;
                  _isDraggingCells = false;
                  if (_selection.kind != SelectionKind.columns ||
                      !_selection.isColumnSelected(columnIndex)) {
                    _selection.selectColumns(columnIndex, columnIndex);
                  }
                  ProjectState.instance.selectColumn(tableData.id, columnIndex);
                  _showColumnMenu(event.position, tableData, columnIndex);
                  return;
                }
                if ((event.buttons & kPrimaryButton) == 0) return;
                _isDraggingCells = false;
                _rowDragAnchor = null;
                final existingAnchor = _selection.kind == SelectionKind.columns
                    ? _selection.anchor?.col
                    : null;
                final isDoubleClick =
                    _lastHeaderClickCol == columnIndex &&
                    event.timeStamp >= _lastHeaderClickTime &&
                    event.timeStamp - _lastHeaderClickTime <=
                        _doubleClickWindow;
                _lastHeaderClickCol = columnIndex;
                _lastHeaderClickTime = event.timeStamp;
                if (isDoubleClick) {
                  _colDragAnchor = null;
                  _beginRename(tableData, columnIndex);
                  return;
                }
                final shift = HardwareKeyboard.instance.isShiftPressed;
                if (shift && existingAnchor != null) {
                  _selection.extendColumnsTo(columnIndex);
                  _colDragAnchor = existingAnchor;
                } else {
                  _selection.selectColumns(columnIndex, columnIndex);
                  _colDragAnchor = columnIndex;
                }
                ProjectState.instance.selectColumn(tableData.id, columnIndex);
              },
              child: Container(
                color: Colors.transparent,
                padding: const EdgeInsets.only(
                  left: 12.0,
                  right: 10.0,
                  top: 4.0,
                  bottom: 4.0,
                ),
                child: isRenaming
                    ? TextField(
                        controller: _renameController,
                        focusNode: _renameFocus,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: PrimeTheme.textPrimary,
                        ),
                        decoration: const InputDecoration(
                          isDense: true,
                          contentPadding: EdgeInsets.zero,
                          border: InputBorder.none,
                        ),
                        onSubmitted: (v) =>
                            _commitRename(tableData, columnIndex, v),
                        onTapOutside: (_) => _commitRename(
                          tableData,
                          columnIndex,
                          _renameController.text,
                        ),
                      )
                    : Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            col.name,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: PrimeTheme.textPrimary,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            roleBadgeText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: roleColor,
                            ),
                          ),
                        ],
                      ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            width: 6,
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              child: Listener(
                onPointerDown: (event) {
                  if ((event.buttons & kPrimaryButton) == 0) return;
                  final isDoubleClick =
                      _lastResizeClickCol == columnIndex &&
                      event.timeStamp >= _lastResizeClickTime &&
                      event.timeStamp - _lastResizeClickTime <=
                          _doubleClickWindow;
                  _lastResizeClickCol = columnIndex;
                  _lastResizeClickTime = event.timeStamp;
                  if (isDoubleClick) {
                    _lastResizeClickCol = null;
                    _autoFitColumn(tableData, columnIndex);
                  }
                },
                child: GestureDetector(
                  key: ValueKey('table-col-resize-$columnIndex'),
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragUpdate: (details) {
                    setState(() {
                      final widths = _colWidths(tableData);
                      final current = widths[columnIndex] ?? _dataColWidth;
                      widths[columnIndex] = (current + details.delta.dx)
                          .clamp(_minColWidth, _maxColWidth)
                          .toDouble();
                    });
                  },
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _beginRename(DTODataTable tableData, int columnIndex) {
    if (columnIndex < 0 || columnIndex >= tableData.columns.length) return;
    _renameController.text = tableData.columns[columnIndex].name;
    setState(() => _renamingCol = columnIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _renamingCol != columnIndex) return;
      _renameFocus.requestFocus();
      _renameController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _renameController.text.length,
      );
    });
  }

  void _cancelRename() {
    if (_renamingCol == null) return;
    _gridFocus.requestFocus();
    setState(() => _renamingCol = null);
  }

  void _commitRename(DTODataTable tableData, int columnIndex, String value) {
    if (_renamingCol != columnIndex) return;
    _gridFocus.requestFocus();
    setState(() => _renamingCol = null);
    final err = ProjectState.instance.renameTableColumn(
      tableData.id,
      columnIndex,
      value,
    );
    if (err != null) _snack('Rename failed: $err', error: true);
  }

  ({int start, int end}) _rowIntervalFor(DTODataTable tableData, int rowIndex) {
    if (_selection.kind == SelectionKind.rows &&
        _selection.isRowSelected(rowIndex) &&
        _selection.selectedRows.isNotEmpty) {
      var start = _selection.selectedRows.first.start;
      var end = _selection.selectedRows.first.end;
      for (final interval in _selection.selectedRows.skip(1)) {
        start = math.min(start, interval.start);
        end = math.max(end, interval.end);
      }
      return (start: start, end: end);
    }
    return (start: rowIndex, end: rowIndex);
  }

  ({int count, int aboveAt, int belowAt}) _rowInsertPlan(
    DTODataTable tableData,
    int rowIndex,
  ) {
    final materialized = _rowCount(tableData);
    if (_selection.kind == SelectionKind.rows &&
        _selection.isRowSelected(rowIndex)) {
      final interval = _rowIntervalFor(tableData, rowIndex);
      if (materialized > 0 && interval.start < materialized) {
        final start = math.max(0, interval.start);
        final end = math.min(interval.end, materialized - 1);
        if (start <= end) {
          return (
            count: end - start + 1,
            aboveAt: start.clamp(0, materialized),
            belowAt: end + 1,
          );
        }
      }
    }
    return (
      count: 1,
      aboveAt: rowIndex.clamp(0, materialized),
      belowAt: (rowIndex + 1).clamp(0, materialized),
    );
  }

  List<int> _targetRowIndices(DTODataTable tableData, int rowIndex) {
    final materialized = _rowCount(tableData);
    final interval = _rowIntervalFor(tableData, rowIndex);
    final indices = <int>[];
    for (var row = interval.start; row <= interval.end; row++) {
      if (row >= 0 && row < materialized) indices.add(row);
    }
    return indices;
  }

  List<int> _contextColumnIndices(DTODataTable tableData, int columnIndex) {
    if (_selection.kind == SelectionKind.columns &&
        _selection.isColumnSelected(columnIndex)) {
      final indices = <int>[];
      for (final interval in _selection.selectedCols) {
        for (var col = interval.start; col <= interval.end; col++) {
          if (col >= 0 && col < tableData.columns.length) indices.add(col);
        }
      }
      if (indices.isNotEmpty) {
        indices.sort();
        return indices;
      }
    }
    return [columnIndex];
  }

  void _insertRows(DTODataTable tableData, int atRow, int count) {
    final err = ProjectState.instance.insertTableRowsAt(
      tableData.id,
      atRow,
      count,
    );
    if (err != null) _snack('Insert rows failed: $err', error: true);
  }

  void _deleteRows(DTODataTable tableData, int rowIndex) {
    final indices = _targetRowIndices(tableData, rowIndex);
    if (indices.isEmpty) return;
    final err = ProjectState.instance.deleteTableRowsAt(tableData.id, indices);
    if (err != null) _snack('Delete rows failed: $err', error: true);
  }

  void _clearRows(DTODataTable tableData, int rowIndex) {
    final materialized = _rowCount(tableData);
    final colCount = tableData.columns.length;
    if (materialized <= 0 || colCount <= 0) return;
    final interval = _rowIntervalFor(tableData, rowIndex);
    if (interval.start >= materialized) return;
    final top = interval.start.clamp(0, materialized - 1);
    final bottom = interval.end.clamp(0, materialized - 1);
    if (top > bottom) return;
    final err = ProjectState.instance.clearTableCellsRange(
      tableData.id,
      top,
      bottom,
      0,
      colCount - 1,
    );
    if (err != null) _snack('Clear rows failed: $err', error: true);
  }

  void _clearColumns(DTODataTable tableData, List<int> indices) {
    final materialized = _rowCount(tableData);
    if (materialized <= 0 || indices.isEmpty) return;
    final left = indices
        .reduce(math.min)
        .clamp(0, tableData.columns.length - 1);
    final right = indices
        .reduce(math.max)
        .clamp(0, tableData.columns.length - 1);
    if (left > right) return;
    final err = ProjectState.instance.clearTableCellsRange(
      tableData.id,
      0,
      materialized - 1,
      left,
      right,
    );
    if (err != null) _snack('Clear columns failed: $err', error: true);
  }

  void _deleteColumns(DTODataTable tableData, List<int> indices) {
    if (indices.isEmpty) return;
    final err = ProjectState.instance.removeTableColumnsAt(
      tableData.id,
      indices,
    );
    if (err != null) _snack('Delete columns failed: $err', error: true);
  }

  Future<void> _showCellMenu(
    Offset position,
    DTODataTable tableData,
    int rowIndex,
    int columnIndex,
  ) async {
    final targetRows = _targetRowIndices(tableData, rowIndex);
    final deleteRowsLabel = targetRows.length > 1
        ? 'Delete Rows'
        : 'Delete Row';
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx,
        position.dy,
      ),
      color: PrimeTheme.backgroundDark,
      elevation: 8,
      items: [
        _menuItem('cut', 'Cut (Ctrl+X)'),
        _menuItem('copy', 'Copy (Ctrl+C)'),
        _menuItem('paste', 'Paste (Ctrl+V)'),
        _menuItem('clear', 'Clear Contents (Delete)'),
        const PopupMenuDivider(height: 8),
        _menuItem('insert_row_above', 'Insert Row Above'),
        _menuItem('insert_row_below', 'Insert Row Below'),
        _menuItem(
          'delete_rows',
          deleteRowsLabel,
          enabled: targetRows.isNotEmpty,
          danger: true,
        ),
      ],
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case 'cut':
        await _handleCut();
        break;
      case 'copy':
        await _handleCopy();
        break;
      case 'paste':
        await _handlePaste();
        break;
      case 'clear':
        _clearSelectedCells(tableData);
        break;
      case 'insert_row_above':
        final plan = _rowInsertPlan(tableData, rowIndex);
        _insertRows(tableData, plan.aboveAt, plan.count);
        break;
      case 'insert_row_below':
        final plan = _rowInsertPlan(tableData, rowIndex);
        _insertRows(tableData, plan.belowAt, plan.count);
        break;
      case 'delete_rows':
        _deleteRows(tableData, rowIndex);
        break;
    }
    if (!mounted) return;
  }

  Future<void> _showRowMenu(
    Offset position,
    DTODataTable tableData,
    int rowIndex,
  ) async {
    final targetRows = _targetRowIndices(tableData, rowIndex);
    final suffix = targetRows.length > 1 ? 's' : '';
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx,
        position.dy,
      ),
      color: PrimeTheme.backgroundDark,
      elevation: 8,
      items: [
        _menuItem('insert_row_above', 'Insert Row Above'),
        _menuItem('insert_row_below', 'Insert Row Below'),
        const PopupMenuDivider(height: 8),
        _menuItem('clear_rows', 'Clear Row$suffix'),
        _menuItem(
          'delete_rows',
          'Delete Row$suffix',
          enabled: targetRows.isNotEmpty,
          danger: true,
        ),
      ],
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case 'insert_row_above':
        final plan = _rowInsertPlan(tableData, rowIndex);
        _insertRows(tableData, plan.aboveAt, plan.count);
        break;
      case 'insert_row_below':
        final plan = _rowInsertPlan(tableData, rowIndex);
        _insertRows(tableData, plan.belowAt, plan.count);
        break;
      case 'clear_rows':
        _clearRows(tableData, rowIndex);
        break;
      case 'delete_rows':
        _deleteRows(tableData, rowIndex);
        break;
    }
  }

  PopupMenuItem<String> _menuItem(
    String value,
    String label, {
    bool enabled = true,
    bool danger = false,
  }) {
    return PopupMenuItem<String>(
      value: value,
      enabled: enabled,
      child: Text(
        label,
        style: TextStyle(
          color: danger ? const Color(0xFFF87171) : PrimeTheme.textPrimary,
          fontSize: 12,
        ),
      ),
    );
  }

  void _setErrorBinding(
    DTODataTable tableData,
    int columnIndex,
    String mode, {
    int? targetCol,
  }) {
    final props = _tablePropertiesFor(tableData);
    final next = props.copyWith(
      errorBindings: upsertErrorColumnBinding(
        props.errorBindings,
        columnIndex,
        mode,
        targetCol: targetCol,
      ),
    );
    ProjectState.instance.updateTableProperties(tableData.id, next);
    if (mounted) setState(() {});
  }

  MenuStyle _contextMenuStyle() => MenuStyle(
    backgroundColor: WidgetStatePropertyAll(PrimeTheme.backgroundDark),
    elevation: const WidgetStatePropertyAll(8),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
    ),
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 8)),
    minimumSize: const WidgetStatePropertyAll(Size(180, 0)),
  );

  ButtonStyle _contextMenuButtonStyle({bool danger = false}) {
    return ButtonStyle(
      foregroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return PrimeTheme.textSecondary.withValues(alpha: 0.45);
        }
        return danger ? const Color(0xFFF87171) : PrimeTheme.textPrimary;
      }),
      iconColor: WidgetStatePropertyAll(PrimeTheme.textSecondary),
      overlayColor: WidgetStatePropertyAll(
        PrimeTheme.primaryAccent.withValues(alpha: 0.12),
      ),
      textStyle: const WidgetStatePropertyAll(TextStyle(fontSize: 12)),
      minimumSize: const WidgetStatePropertyAll(Size(0, 48)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 16),
      ),
      alignment: AlignmentDirectional.centerStart,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  Widget _columnMenuButton(
    String label,
    VoidCallback? onPressed, {
    bool danger = false,
  }) {
    return MenuItemButton(
      onPressed: onPressed,
      style: _contextMenuButtonStyle(danger: danger),
      child: Text(label),
    );
  }

  Widget _columnSubmenuButton({
    required String label,
    required List<Widget> children,
  }) {
    return SubmenuButton(
      style: _contextMenuButtonStyle(),
      menuStyle: _contextMenuStyle(),
      submenuIcon: WidgetStatePropertyAll(
        Icon(Icons.arrow_right, size: 20, color: PrimeTheme.textSecondary),
      ),
      menuChildren: children,
      child: Text(label),
    );
  }

  Widget _checkedMenuButton(
    String label,
    bool checked,
    VoidCallback? onPressed, {
    bool danger = false,
  }) {
    return MenuItemButton(
      onPressed: onPressed,
      style: _contextMenuButtonStyle(danger: danger),
      leadingIcon: checked
          ? Icon(Icons.check, size: 14, color: PrimeTheme.primaryAccent)
          : const SizedBox(width: 14, height: 14),
      child: Text(label),
    );
  }

  Widget _columnMenuDivider() =>
      Divider(height: 8, thickness: 1, color: PrimeTheme.borderSide);

  List<Widget> _buildColumnMenuChildren(
    DTODataTable tableData,
    int columnIndex,
  ) {
    final colCount = tableData.columns.length;
    final targetCols = _contextColumnIndices(tableData, columnIndex);
    final deleteLabel = targetCols.length > 1
        ? 'Delete ${targetCols.length} Selected Columns'
        : 'Delete Column';
    final clearLabel = targetCols.length > 1
        ? 'Clear ${targetCols.length} Columns'
        : 'Clear Column';
    final column = tableData.columns[columnIndex];
    final isErrorColumn =
        column.role == DTOColumnRole.xError ||
        column.role == DTOColumnRole.yError;
    final yColumns = [
      for (var i = 0; i < tableData.columns.length; i++)
        if (tableData.columns[i].role == DTOColumnRole.y) i,
    ];
    final props = _tablePropertiesFor(tableData);
    final mappings = _tableMappingsFor(tableData, props);
    final errorMapping = mappings.errorForColumn(columnIndex);

    void run(String choice) {
      _handleColumnMenuAction(tableData, columnIndex, targetCols, choice);
    }

    final items = <Widget>[_columnMenuButton('Rename', () => run('rename'))];
    if (isErrorColumn) {
      final mode = errorMapping?.mode ?? 'Auto';
      final explicitTarget = errorMapping?.explicitTargetColIndex;
      items.add(_columnMenuDivider());
      items.add(
        _columnSubmenuButton(
          label: 'Map Error To',
          children: [
            _checkedMenuButton('Auto', mode == 'Auto', () => run('map_auto')),
            _checkedMenuButton(
              'All Y Columns',
              mode == 'All',
              yColumns.length > 1 ? () => run('map_all') : null,
            ),
            for (final yIndex in yColumns)
              _checkedMenuButton(
                tableData.columns[yIndex].name,
                mode == 'Column' && explicitTarget == yIndex,
                () => run('map_col_$yIndex'),
              ),
            _checkedMenuButton('None', mode == 'None', () => run('map_none')),
          ],
        ),
      );
    }
    items.add(_columnMenuDivider());
    items.add(
      _columnSubmenuButton(
        label: 'Role',
        children: [
          for (final role in DTOColumnRole.values)
            _checkedMenuButton(
              '${_roleBadge(role)}: ${_roleName(role)}',
              column.role == role,
              () => run('role_${role.name}'),
            ),
        ],
      ),
    );
    items.addAll([
      _columnMenuDivider(),
      _columnMenuButton('Insert Column Left', () => run('insert_left')),
      _columnMenuButton('Insert Column Right', () => run('insert_right')),
      _columnMenuButton(clearLabel, () => run('clear_cols')),
      _columnMenuDivider(),
      _columnMenuButton(
        'Move Left',
        columnIndex > 0 ? () => run('left') : null,
      ),
      _columnMenuButton(
        'Move Right',
        columnIndex < colCount - 1 ? () => run('right') : null,
      ),
      _columnMenuButton('Sort Ascending', () => run('sort_asc')),
      _columnMenuButton('Sort Descending', () => run('sort_desc')),
      _columnMenuButton('Transform Column…', () => run('transform')),
      _columnMenuDivider(),
      _columnMenuButton(deleteLabel, () => run('delete'), danger: true),
    ]);
    return items;
  }

  void _showColumnMenu(
    Offset position,
    DTODataTable tableData,
    int columnIndex,
  ) {
    final box = _panelKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final localPosition = box.globalToLocal(position);
    final children = _buildColumnMenuChildren(tableData, columnIndex);
    setState(() {
      _columnMenuChildren = children;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _columnMenuController.open(position: localPosition);
    });
  }

  Future<void> _handleColumnMenuAction(
    DTODataTable tableData,
    int columnIndex,
    List<int> targetCols,
    String choice,
  ) async {
    if (!mounted) return;
    if (choice.startsWith('map_col_')) {
      final target = int.tryParse(choice.substring('map_col_'.length));
      if (target != null) {
        _setErrorBinding(tableData, columnIndex, 'Column', targetCol: target);
      }
      return;
    }
    final st = ProjectState.instance;
    String? err;
    switch (choice) {
      case 'map_auto':
        _setErrorBinding(tableData, columnIndex, 'Auto');
        return;
      case 'map_all':
        _setErrorBinding(tableData, columnIndex, 'All');
        return;
      case 'map_none':
        _setErrorBinding(tableData, columnIndex, 'None');
        return;
      case 'rename':
        _beginRename(tableData, columnIndex);
        return;
      case 'role_x':
        err = st.setTableColumnRole(tableData.id, columnIndex, DTOColumnRole.x);
        break;
      case 'role_y':
        err = st.setTableColumnRole(tableData.id, columnIndex, DTOColumnRole.y);
        break;
      case 'role_xError':
        err = st.setTableColumnRole(
          tableData.id,
          columnIndex,
          DTOColumnRole.xError,
        );
        break;
      case 'role_yError':
        err = st.setTableColumnRole(
          tableData.id,
          columnIndex,
          DTOColumnRole.yError,
        );
        break;
      case 'role_text':
        err = st.setTableColumnRole(
          tableData.id,
          columnIndex,
          DTOColumnRole.text,
        );
        break;
      case 'left':
        err = st.moveTableColumn(tableData.id, columnIndex, columnIndex - 1);
        break;
      case 'right':
        err = st.moveTableColumn(tableData.id, columnIndex, columnIndex + 1);
        break;
      case 'insert_left':
        await _showAddColumnDialog(tableData, insertAt: columnIndex);
        return;
      case 'insert_right':
        await _showAddColumnDialog(tableData, insertAt: columnIndex + 1);
        return;
      case 'clear_cols':
        _clearColumns(tableData, targetCols);
        return;
      case 'sort_asc':
        err = st.sortTableColumn(tableData.id, columnIndex, ascending: true);
        break;
      case 'sort_desc':
        err = st.sortTableColumn(tableData.id, columnIndex, ascending: false);
        break;
      case 'transform':
        _gridFocus.requestFocus();
        st.selectColumn(tableData.id, columnIndex);
        return;
      case 'delete':
        _deleteColumns(tableData, targetCols);
        return;
    }
    if (err != null) _snack('Column action failed: $err', error: true);
  }

  static String _roleName(DTOColumnRole role) {
    switch (role) {
      case DTOColumnRole.x:
        return 'horizontal axis';
      case DTOColumnRole.y:
        return 'data series';
      case DTOColumnRole.xError:
        return 'horizontal error';
      case DTOColumnRole.yError:
        return 'vertical error';
      case DTOColumnRole.text:
        return 'text / label';
    }
  }

  // ---------------------------------------------------------------------------
  // Row index cell
  // ---------------------------------------------------------------------------

  Widget _buildRowIndexCell(
    DTODataTable tableData,
    int rowIndex,
    bool isRowSelected,
    bool isGhost,
  ) {
    return Listener(
      key: ValueKey('table-row-index-$rowIndex'),
      onPointerDown: (event) {
        if (_isEditing) _exitEditMode(commit: true);
        if (_renamingCol != null) {
          _commitRename(tableData, _renamingCol!, _renameController.text);
        }
        _gridFocus.requestFocus();
        _isDraggingCells = false;
        if ((event.buttons & kSecondaryButton) != 0) {
          _rowDragAnchor = null;
          _colDragAnchor = null;
          if (_selection.kind != SelectionKind.rows ||
              !_selection.isRowSelected(rowIndex)) {
            _selection.selectRows(rowIndex, rowIndex);
          }
          _showRowMenu(event.position, tableData, rowIndex);
          return;
        }
        if ((event.buttons & kPrimaryButton) == 0) return;
        _colDragAnchor = null;
        final shift = HardwareKeyboard.instance.isShiftPressed;
        final existingAnchor = _selection.kind == SelectionKind.rows
            ? _selection.anchor?.row
            : null;
        if (shift && existingAnchor != null) {
          _selection.extendRowsTo(rowIndex);
          _rowDragAnchor = existingAnchor;
        } else {
          _selection.selectRows(rowIndex, rowIndex);
          _rowDragAnchor = rowIndex;
        }
      },
      child: Container(
        width: _indexColWidth,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: isRowSelected
              ? PrimeTheme.primaryAccent.withValues(alpha: 0.2)
              : Colors.transparent,
          border: Border(
            right: BorderSide(
              color: PrimeTheme.borderSide.withValues(alpha: 0.5),
            ),
            bottom: BorderSide(
              color: PrimeTheme.borderSide.withValues(alpha: 0.5),
            ),
          ),
        ),
        child: Text(
          '${rowIndex + 1}',
          style: TextStyle(
            fontSize: 12,
            color: isGhost
                ? PrimeTheme.textSecondary.withValues(alpha: 0.35)
                : PrimeTheme.textSecondary,
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Data cells — two-mode display (formatTableCell) vs inline editor
  // ---------------------------------------------------------------------------

  Widget _buildGridOverlay(DTODataTable tableData, bool isEditable) {
    final verticalOffset = _verticalController.hasClients
        ? _verticalController.offset
        : 0.0;
    final children = <Widget>[];

    final preview = _fillPreviewRange;
    if (preview != null && tableData.columns.isNotEmpty) {
      final leftCol = preview.left.clamp(0, tableData.columns.length - 1);
      final rightCol = preview.right.clamp(0, tableData.columns.length - 1);
      if (leftCol <= rightCol) {
        final left = _columnLeft(tableData, leftCol);
        var width = 0.0;
        for (var col = leftCol; col <= rightCol; col++) {
          width += _colWidth(tableData, col);
        }
        final top = preview.top * _rowHeight - verticalOffset;
        final height = preview.height * _rowHeight;
        children.add(
          Positioned(
            left: left,
            top: top,
            width: width,
            height: height,
            child: IgnorePointer(
              child: Container(
                key: const ValueKey('table-fill-preview'),
                decoration: BoxDecoration(
                  color: PrimeTheme.primaryAccent.withValues(alpha: 0.22),
                  border: Border.all(
                    color: PrimeTheme.primaryAccent,
                    width: 1.2,
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }

    final range = _materializedSelectionRange(tableData);
    if (range != null &&
        isEditable &&
        !_isEditing &&
        _renamingCol == null &&
        range.right < tableData.columns.length) {
      final left =
          _columnLeft(tableData, range.right) +
          _colWidth(tableData, range.right) -
          3.0;
      final top = (range.bottom + 1) * _rowHeight - verticalOffset - 3.0;
      children.add(
        Positioned(
          left: left,
          top: top,
          width: 6.0,
          height: 6.0,
          child: MouseRegion(
            cursor: SystemMouseCursors.precise,
            child: Listener(
              key: const ValueKey('table-fill-handle'),
              behavior: HitTestBehavior.opaque,
              onPointerDown: _startFillDrag,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: PrimeTheme.primaryAccent,
                  border: Border.all(color: Colors.white, width: 1.0),
                  borderRadius: BorderRadius.circular(1.0),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Stack(clipBehavior: Clip.none, children: children);
  }

  Widget _buildDataRow(
    DTODataTable tableData,
    int rowIndex,
    int colCount,
    bool isEditable,
    CellRange? selectionRange,
    CellCoord? activeCell,
  ) {
    return Container(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: PrimeTheme.borderSide.withValues(alpha: 0.5),
          ),
        ),
      ),
      child: Row(
        children: [
          for (int ci = 0; ci < colCount; ci++)
            _buildDataCell(
              tableData,
              rowIndex,
              ci,
              isEditable,
              selectionRange,
              activeCell,
            ),
          const SizedBox(width: _addColWidth),
        ],
      ),
    );
  }

  Widget _buildDataCell(
    DTODataTable tableData,
    int rowIndex,
    int colIndex,
    bool isEditable,
    CellRange? selectionRange,
    CellCoord? activeCell,
  ) {
    final col = tableData.columns[colIndex];
    final bool isText = col.role == DTOColumnRole.text;
    final double rawValue = rowIndex < col.data.length
        ? col.data[rowIndex]
        : double.nan;
    final String textValue = rowIndex < col.textData.length
        ? col.textData[rowIndex]
        : '';
    // NaN = empty numeric cell; an empty string = empty Text cell.
    final bool isEmpty = isText ? textValue.isEmpty : rawValue.isNaN;
    final bool isEditing = _editingRow == rowIndex && _editingCol == colIndex;
    final bool isSelected =
        selectionRange?.contains(rowIndex, colIndex) ?? false;
    final bool isActive =
        activeCell != null &&
        activeCell.row == rowIndex &&
        activeCell.col == colIndex;

    // Display string: compact locale-aware cells; blank for empty cells.
    final String displayText = isText
        ? textValue
        : (isEmpty ? '' : formatTableCell(rawValue));

    return Listener(
      key: ValueKey('table-cell-$rowIndex-$colIndex'),
      onPointerDown: (event) =>
          _handleCellPointerDown(tableData, rowIndex, colIndex, event),
      child: Container(
        width: _colWidth(tableData, colIndex),
        padding: const EdgeInsets.symmetric(vertical: 4.0, horizontal: 12.0),
        alignment: Alignment.centerLeft,
        decoration: BoxDecoration(
          color: isEditing
              ? PrimeTheme.backgroundDark
              : (isSelected
                    ? PrimeTheme.primaryAccent.withValues(alpha: 0.18)
                    : Colors.transparent),
          border: Border(
            right: BorderSide(
              color: PrimeTheme.borderSide.withValues(alpha: 0.5),
            ),
          ),
        ),
        // Draw the focus/selection outline as a foreground decoration so its
        // border width does not inset the child and clip the text baseline.
        foregroundDecoration: (isEditing || isActive)
            ? BoxDecoration(
                border: Border.all(color: PrimeTheme.primaryAccent, width: 1.2),
              )
            : null,
        child: isEditing
            ? TextField(
                key: const ValueKey('table-inline-editor'),
                controller: _editController,
                focusNode: _editorFocus,
                selectAllOnFocus: false,
                style: TextStyle(fontSize: 12, color: PrimeTheme.primaryAccent),
                decoration: const InputDecoration(
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                  border: InputBorder.none,
                ),
                keyboardType: isText
                    ? TextInputType.text
                    : const TextInputType.numberWithOptions(
                        decimal: true,
                        signed: true,
                      ),
                onSubmitted: (_) {
                  if (_editingRow == rowIndex && _editingCol == colIndex) {
                    _exitEditMode(commit: true);
                    final table = ProjectState.instance.activeTable.value;
                    if (table != null && table.columns.isNotEmpty) {
                      _advanceEnter(table, forward: true);
                    }
                  }
                },
                onTapOutside: (_) {
                  if (_editingRow == rowIndex && _editingCol == colIndex) {
                    _exitEditMode(commit: true);
                  }
                },
              )
            : Text(
                displayText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: isEmpty
                      ? PrimeTheme.textSecondary.withValues(alpha: 0.3)
                      : PrimeTheme.textPrimary,
                ),
              ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Helper: swallow focus-traversal intents so TAB/Shift+TAB stay in our
// custom cell-walk handler instead of escaping to the widget tree.
// ---------------------------------------------------------------------------

class _DoNothingFocusAction extends Action<Intent> {
  @override
  Object? invoke(Intent intent) => null;

  @override
  bool consumesKey(Intent intent) => true;
}
