// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

import 'dart:typed_data' hide Uint64List;
import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show Uint64List;
import '../src/rust/api/data.dart';
import '../src/rust/api/project.dart';
import '../src/rust/api/properties.dart';
import '../src/rust/api/persistence.dart' as persist;
import '../src/rust/api/palettes.dart' as pal;
import '../src/rust/api/transforms.dart' as tr;
import '../src/rust/api/history.dart' as hist;
import '../src/rust/api/prefs.dart' as prefs;
import 'number_format.dart';
import 'properties_ext.dart';
import 'theme.dart';

/// Double-click home view: inspector-defined axis ranges per graph.
/// Null bound = Auto.
class GraphHomeView {
  final double? xMin;
  final double? xMax;
  final double? yMin;
  final double? yMax;

  const GraphHomeView({this.xMin, this.xMax, this.yMin, this.yMax});

  bool matches(GraphProperties props) {
    return xMin == props.xMin &&
        xMax == props.xMax &&
        yMin == props.yMin &&
        yMax == props.yMax;
  }
}

/// A lightweight, globally accessible state manager.
class ProjectState {
  static final ProjectState instance = ProjectState._internal();
  ProjectState._internal();

  bool _initialLoaded = false;

  /// Holds the active DataTable. Both the Table UI and the Canvas listen to this.
  final ValueNotifier<DTODataTable?> activeTable = ValueNotifier(null);

  /// Holds list of tables for currently selected graph. Canvas will render these
  /// when non-empty. Kept separate to preserve legacy single-table flows.
  final ValueNotifier<List<DTODataTable>> activeTables = ValueNotifier([]);

  /// Canvas curve visibility mode. OFF (default): selecting a dataset
  /// previews every sibling curve of its graph, with the selected one
  /// highlighted. ON: only the selected dataset's curve is drawn.
  final ValueNotifier<bool> isolateActiveCurve = ValueNotifier(false);

  /// Display name shown in the Table panel header (reacts to file drops & resets).
  final ValueNotifier<String> tableDisplayName = ValueNotifier('Table');

  /// Controls whether the table cells are currently editable.
  final ValueNotifier<bool> isTableEditable = ValueNotifier(true);

  // Panel titles (legacy for current layout)
  final ValueNotifier<String> tableName = ValueNotifier('Table');
  final ValueNotifier<String> graphName = ValueNotifier('Graph');

  // Dynamic project tree state
  final ValueNotifier<ProjectNode?> projectTree = ValueNotifier(null);
  final ValueNotifier<String?> selectedProjectNodeId = ValueNotifier(null);

  /// Focused table column driving the Transform dock panel
  /// (null = panel hidden). Set by header clicks, cleared on selection
  /// change, project reload, or structural edits to that table.
  final ValueNotifier<({String tableId, int colIndex})?> selectedColumn =
      ValueNotifier(null);

  /// Focuses a table column (opens the Transform panel).
  void selectColumn(String tableId, int colIndex) {
    selectedColumn.value = (tableId: tableId, colIndex: colIndex);
  }

  void clearSelectedColumn() {
    if (selectedColumn.value != null) selectedColumn.value = null;
  }

  /// Drops the column focus when its table/column no longer exists.
  void _pruneSelectedColumn() {
    final sel = selectedColumn.value;
    if (sel == null) return;
    final root = projectTree.value;
    final table = activeTable.value;
    final nodeGone = root == null || findNodeById(root, sel.tableId) == null;
    final colGone =
        table == null ||
        table.id != sel.tableId ||
        sel.colIndex < 0 ||
        sel.colIndex >= table.columns.length;
    if (nodeGone || colGone) selectedColumn.value = null;
  }

  // Active Properties State
  final ValueNotifier<FolderProperties?> activeFolderProps = ValueNotifier(
    null,
  );
  final ValueNotifier<GraphProperties?> activeGraphProps = ValueNotifier(null);
  final ValueNotifier<TableProperties?> activeTableProps = ValueNotifier(null);
  final ValueNotifier<FunctionProperties?> activeFunctionProps = ValueNotifier(
    null,
  );
  final ValueNotifier<ShapeProperties?> activeShapeProps = ValueNotifier(null);
  final ValueNotifier<String> activeTheme = ValueNotifier('primeplot');

  /// Decimal separator for display (`.` or `,`). Parsing accepts both
  /// everywhere; changing this remounts the shell (see `main.dart`).
  final ValueNotifier<String> decimalSeparator = ValueNotifier('.');

  /// Thousands grouping in display (`,` for dot-decimals, `.` for comma).
  /// Export stays machine-readable (never grouped).
  final ValueNotifier<bool> useThousands = ValueNotifier(false);

  /// Check GitHub for new versions on startup.
  final ValueNotifier<bool> checkForUpdates = ValueNotifier(true);

  /// Loads saved user preferences from the Rust backend.
  void initTheme() {
    try {
      final p = prefs.getPreferences();
      PrimeTheme.setTheme(p.theme);
      activeTheme.value = p.theme;
      decimalSeparator.value = (p.decimalSeparator == ',') ? ',' : '.';
      useThousands.value = p.thousandsSeparator;
      checkForUpdates.value = p.checkForUpdates;
    } catch (e) {
      debugPrint("Error loading preferences: $e");
    }
  }

  /// Sets the decimal separator and persists it (theme + grouping preserved).
  void setDecimalSeparator(String separator) {
    final sep = (separator == ',') ? ',' : '.';
    if (decimalSeparator.value == sep) return;
    try {
      final p = prefs.getPreferences();
      prefs.setPreferences(
        prefs: prefs.AppPreferences(
          theme: p.theme,
          decimalSeparator: sep,
          thousandsSeparator: p.thousandsSeparator,
          checkForUpdates: p.checkForUpdates,
        ),
      );
    } catch (e) {
      debugPrint("Error saving preferences: $e");
    }
    decimalSeparator.value = sep;
    refreshCanvas.value++;
  }

  /// Sets thousands grouping and persists it (theme + separator preserved).
  void setThousandsSeparator(bool enabled) {
    if (useThousands.value == enabled) return;
    try {
      final p = prefs.getPreferences();
      prefs.setPreferences(
        prefs: prefs.AppPreferences(
          theme: p.theme,
          decimalSeparator: p.decimalSeparator,
          thousandsSeparator: enabled,
          checkForUpdates: p.checkForUpdates,
        ),
      );
    } catch (e) {
      debugPrint("Error saving preferences: $e");
    }
    useThousands.value = enabled;
    refreshCanvas.value++;
  }

  /// Sets the startup update-check preference and persists it.
  void setCheckForUpdates(bool enabled) {
    if (checkForUpdates.value == enabled) return;
    try {
      final p = prefs.getPreferences();
      prefs.setPreferences(
        prefs: prefs.AppPreferences(
          theme: p.theme,
          decimalSeparator: p.decimalSeparator,
          thousandsSeparator: p.thousandsSeparator,
          checkForUpdates: enabled,
        ),
      );
    } catch (e) {
      debugPrint("Error saving preferences: $e");
    }
    checkForUpdates.value = enabled;
  }

  /// Sets the active theme and persists it via Rust backend (other prefs
  /// such as the decimal separator are preserved).
  void setTheme(String themeId) {
    if (activeTheme.value == themeId) return;
    PrimeTheme.setTheme(themeId);
    activeTheme.value = themeId;
    refreshCanvas.value++;
    try {
      final current = prefs.getPreferences();
      prefs.setPreferences(
        prefs: prefs.AppPreferences(
          theme: themeId,
          decimalSeparator: current.decimalSeparator,
          thousandsSeparator: current.thousandsSeparator,
          checkForUpdates: current.checkForUpdates,
        ),
      );
    } catch (e) {
      debugPrint("Error saving preferences: $e");
    }
  }

  final ValueNotifier<int> refreshCanvas = ValueNotifier(0);

  /// Incremented after property mutations so the shell can re-anchor
  /// keyboard focus if an inspector rebuild disposed the focused control.
  final ValueNotifier<int> propertyMutation = ValueNotifier(0);

  /// Undo/redo availability (drives title-bar buttons).
  final ValueNotifier<bool> canUndo = ValueNotifier(false);
  final ValueNotifier<bool> canRedo = ValueNotifier(false);

  DateTime? _lastCheckpointAt;

  /// Snapshots pre-mutation state for undo, coalescing bursts (sliders,
  /// typing) into one step per 500 ms. Best-effort: never fails mutations.
  /// Records an undo checkpoint now (coalesced; see Step G).
  /// MUST run before the Rust mutation it guards.
  void checkpointCoalesced() {
    final now = DateTime.now();
    if (_lastCheckpointAt != null &&
        now.difference(_lastCheckpointAt!) <
            const Duration(milliseconds: 500)) {
      return;
    }
    _lastCheckpointAt = now;
    try {
      hist.checkpoint();
      canUndo.value = true;
      canRedo.value = false;
    } catch (_) {}
  }

  void _refreshHistoryStatus() {
    try {
      final s = hist.historyStatus();
      canUndo.value = s.canUndo;
      canRedo.value = s.canRedo;
    } catch (_) {}
  }

  /// Restores the last checkpoint. Returns null on success, error otherwise.
  String? undo() {
    try {
      final tree = hist.undo();
      projectTree.value = tree;
      final sel = selectedProjectNodeId.value;
      if (sel != null && findNodeById(tree, sel) != null) {
        selectProjectNode(sel);
      } else {
        selectedProjectNodeId.value = null;
        activeTables.value = [];
        activeTable.value = null;
        activeFolderProps.value = null;
        activeGraphProps.value = null;
        activeTableProps.value = null;
        activeFunctionProps.value = null;
        activeShapeProps.value = null;
      }
      _lastCheckpointAt = null;
      markDirty();
      _notifyPropertyMutation();
      _refreshHistoryStatus();
      return null;
    } catch (e) {
      return e.toString().replaceFirst('Exception: ', '');
    }
  }

  /// Re-applies an undone state. Returns null on success, error otherwise.
  String? redo() {
    try {
      final tree = hist.redo();
      projectTree.value = tree;
      final sel = selectedProjectNodeId.value;
      if (sel != null && findNodeById(tree, sel) != null) {
        selectProjectNode(sel);
      } else {
        selectedProjectNodeId.value = null;
        activeTables.value = [];
        activeTable.value = null;
        activeFolderProps.value = null;
        activeGraphProps.value = null;
        activeTableProps.value = null;
        activeFunctionProps.value = null;
        activeShapeProps.value = null;
      }
      _lastCheckpointAt = null;
      markDirty();
      _notifyPropertyMutation();
      _refreshHistoryStatus();
      return null;
    } catch (e) {
      return e.toString().replaceFirst('Exception: ', '');
    }
  }

  /// Canvas statistics overlay visibility (σ button / Ctrl+H shortcut).
  final ValueNotifier<bool> showStatsHud = ValueNotifier(false);

  /// Live cursor position in data coordinates (null when off-canvas).
  /// Mirrors the viewport crosshair readout for the status bar.
  final ValueNotifier<Offset?> cursorCoords = ValueNotifier(null);

  /// Category label under the crosshair on a categorical bar chart, and the
  /// numeric value along the value axis. Null on continuous charts.
  final ValueNotifier<String?> cursorCategory = ValueNotifier(null);
  final ValueNotifier<double?> cursorValue = ValueNotifier(null);

  /// Slice readout on a Pie chart (`"Label — value (percent)"`) plus the
  /// hovered slice index for the painter's radial pop-out. Null off-slice.
  final ValueNotifier<String?> cursorSlice = ValueNotifier(null);
  final ValueNotifier<int?> hoveredPieSlice = ValueNotifier(null);

  /// Stable key for the exportable figure (RepaintBoundary around the
  /// painted canvas, excluding crosshair/marquee overlays).
  final GlobalKey canvasCaptureKey = GlobalKey();

  /// Figure export background: ON skips the chart page fill entirely
  /// (transparent PNG). Toggled transiently during capture, then restored.
  final ValueNotifier<bool> exportTransparent = ValueNotifier(false);

  /// True while a PNG/clipboard capture is being rendered. The canvas
  /// suppresses selection dimming so exports are always publication-ready.
  final ValueNotifier<bool> exportingFigure = ValueNotifier(false);

  /// App version for the title bar / About dialog (loaded once at startup).
  String appVersion = '';

  /// Number of nodes in the project tree (status bar).
  int get nodeCount {
    int count(ProjectNode node) {
      var n = 1;
      for (final c in node.children) {
        n += count(c);
      }
      return n;
    }

    final root = projectTree.value;
    return root == null ? 0 : count(root);
  }

  /// Path of the currently open `.primeplot` file (null = untitled).
  final ValueNotifier<String?> currentFilePath = ValueNotifier(null);

  /// App version recorded in the manifest of the currently open file
  /// (null for untitled projects or files without recorded version).
  final ValueNotifier<String?> savedAppVersion = ValueNotifier(null);

  /// True when in-memory state differs from the last save / load / new.
  final ValueNotifier<bool> isDirty = ValueNotifier(false);

  /// Marks the project as modified (shows `*` in the title bar).
  void markDirty() {
    if (!isDirty.value) isDirty.value = true;
  }

  /// Marks the project as clean (no unsaved changes).
  void markClean() {
    if (isDirty.value) isDirty.value = false;
  }

  void _notifyPropertyMutation() {
    propertyMutation.value++;
  }

  /// File name shown in the title bar (`Untitled` when never saved).
  String get displayFileName {
    final p = currentFilePath.value;
    if (p == null || p.isEmpty) return 'Untitled';
    final sep = p.contains('/') ? '/' : '\\';
    final base = p.split(sep).last;
    return base.isEmpty ? 'Untitled' : base;
  }

  /// Session home view per graph: last inspector-defined X/Y ranges.
  /// A null bound means Auto. Navigation (zoom/pan/box) never touches it;
  /// double-click restores it. Cleared on load/new; lazily seeded from the
  /// saved ranges on first selection.
  final Map<String, GraphHomeView> _homeViews = {};

  GraphHomeView homeViewFor(String plotId, GraphProperties? current) {
    return _homeViews.putIfAbsent(
      plotId,
      () => GraphHomeView(
        xMin: current?.xMin,
        xMax: current?.xMax,
        yMin: current?.yMin,
        yMax: current?.yMax,
      ),
    );
  }

  /// Rich-text (LaTeX) toggle state lives in the node properties (SSOT), so
  /// it persists in `.primeplot` bundles and participates in undo/redo.
  bool getLatexMode(String nodeId, String field) {
    if (field == 'xLabel' || field == 'yLabel') {
      final props = getGraphProperties(nodeId: nodeId);
      return field == 'xLabel' ? props.xLabelLatex : props.yLabelLatex;
    }
    if (field == 'legendDisplayName') {
      final root = projectTree.value;
      final node = root == null ? null : findNodeById(root, nodeId);
      if (node?.nodeType == NodeType.function) {
        return getFunctionProperties(nodeId: nodeId).legendLatex;
      }
      return getTableProperties(nodeId: nodeId).legendLatex;
    }
    return false;
  }

  void toggleLatexMode(String nodeId, String field) {
    if (field == 'xLabel' || field == 'yLabel') {
      final props = getGraphProperties(nodeId: nodeId);
      updateGraphProperties(
        nodeId,
        field == 'xLabel'
            ? props.copyWith(xLabelLatex: !props.xLabelLatex)
            : props.copyWith(yLabelLatex: !props.yLabelLatex),
      );
    } else if (field == 'legendDisplayName') {
      final root = projectTree.value;
      final node = root == null ? null : findNodeById(root, nodeId);
      if (node?.nodeType == NodeType.function) {
        final props = getFunctionProperties(nodeId: nodeId);
        updateFunctionProperties(
          nodeId,
          props.copyWith(legendLatex: !props.legendLatex),
        );
      } else {
        final props = getTableProperties(nodeId: nodeId);
        updateTableProperties(
          nodeId,
          props.copyWith(legendLatex: !props.legendLatex),
        );
      }
    }
    refreshCanvas.value++;
  }

  void updateFolderProperties(String nodeId, FolderProperties newProps) {
    checkpointCoalesced();
    setFolderProperties(nodeId: nodeId, props: newProps);
    if (selectedProjectNodeId.value == nodeId) {
      activeFolderProps.value = newProps;
    }
    markDirty();
    _notifyPropertyMutation();
  }

  void updateGraphProperties(
    String nodeId,
    GraphProperties newProps, {
    bool isHomeUpdate = false,
  }) {
    checkpointCoalesced();
    setGraphProperties(nodeId: nodeId, props: newProps);
    // If it's the active plot, update the notifier
    final activePlotId = _getActivePlotId();
    if (activePlotId == nodeId) {
      activeGraphProps.value = newProps;
    }
    // Inspector range edits (re)define the double-click home view.
    if (isHomeUpdate) {
      _homeViews[nodeId] = GraphHomeView(
        xMin: newProps.xMin,
        xMax: newProps.xMax,
        yMin: newProps.yMin,
        yMax: newProps.yMax,
      );
    }
    markDirty();
    _notifyPropertyMutation();
  }

  void updateTableProperties(String nodeId, TableProperties newProps) {
    checkpointCoalesced();
    setTableProperties(nodeId: nodeId, props: newProps);
    if (selectedProjectNodeId.value == nodeId) {
      activeTableProps.value = newProps;
    }
    markDirty();
    _notifyPropertyMutation();
  }

  void updateFunctionProperties(String nodeId, FunctionProperties newProps) {
    checkpointCoalesced();
    setFunctionProperties(nodeId: nodeId, props: newProps);
    if (selectedProjectNodeId.value == nodeId) {
      activeFunctionProps.value = newProps;
    }
    // Canvas samples function props live but doesn't listen to them.
    refreshCanvas.value++;
    markDirty();
    _notifyPropertyMutation();
  }

  void updateShapeProperties(String nodeId, ShapeProperties newProps) {
    checkpointCoalesced();
    setShapeProperties(nodeId: nodeId, props: newProps);
    if (selectedProjectNodeId.value == nodeId) {
      activeShapeProps.value = newProps;
    }
    markDirty();
    _notifyPropertyMutation();
  }

  /// Public ID of the plot governing the canvas (selected plot or parent
  /// of the selected dataset/function/shape). Null when no plot is active.
  String? get activePlotId => _getActivePlotId();

  /// Restores the inspector-defined home view (Home key / double-click
  /// equivalent). No-op when already home or no plot is active.
  void resetActiveView() {
    final id = activePlotId;
    final gp = activeGraphProps.value;
    if (id == null || gp == null) return;
    final home = homeViewFor(id, gp);
    if (home.matches(gp)) return;
    updateGraphProperties(
      id,
      gp.copyWith(
        xMin: () => home.xMin,
        xMax: () => home.xMax,
        yMin: () => home.yMin,
        yMax: () => home.yMax,
      ),
    );
  }

  /// Clears the explorer selection (Esc hotkey).
  void clearSelection() {
    selectedProjectNodeId.value = null;
  }

  String? _getActivePlotId() {
    final root = projectTree.value;
    final selectedId = selectedProjectNodeId.value;
    if (root == null || selectedId == null) return null;

    final node = findNodeById(root, selectedId);
    if (node == null) return null;

    if (node.nodeType == NodeType.plot) return node.id;
    if (node.nodeType == NodeType.folder) {
      // Folders present their first descendant plot (if any).
      return _findFirstGraphNode(node);
    }
    if (node.nodeType == NodeType.dataset ||
        node.nodeType == NodeType.function ||
        node.nodeType == NodeType.shape) {
      final parent = _findParentById(root, selectedId);
      if (parent != null && parent.nodeType == NodeType.plot) {
        return parent.id;
      }
    }
    return null;
  }

  ProjectNode? _findParentById(ProjectNode root, String targetId) {
    for (final c in root.children) {
      if (c.id == targetId) return root;
      final found = _findParentById(c, targetId);
      if (found != null) return found;
    }
    return null;
  }

  void loadInitialData() {
    // Idempotent: MainLayout remounts on theme switch (ValueKey) and must
    // not wipe live project state, file path, or dirty flag.
    if (_initialLoaded) return;
    _initialLoaded = true;
    // Start with an empty table – Rust is the single source of truth.
    activeTable.value = getEmptyTableData();
    projectTree.value = getProjectTree();
    currentFilePath.value = null;
    savedAppVersion.value = null;
    _homeViews.clear();
    clearSelectedColumn();
    markClean();
  }

  /// Parses a raw clipboard string via Rust and updates all dependent state.
  /// [displayName] is used when the data comes from a dropped file.
  void pasteTable(String rawText, {String? displayName}) {
    checkpointCoalesced();
    final parsed = parseClipboardTable(raw: rawText);
    activeTable.value = parsed;
    tableDisplayName.value = displayName ?? 'Table';
    if (displayName != null) {
      renameProjectNodeWrapper('table_1', displayName);
    }
    refreshCanvas.value++;
    markDirty();
  }

  /// Creates a new blank 10-row × 2-column table in the active graph.
  void newTable() {
    checkpointCoalesced();
    final parentId = getValidParentGraphId();
    if (parentId == null) return;

    final active = activeTable.value;
    if (active != null && active.columns.every((c) => c.data.isEmpty)) {
      final newColumns = active.columns
          .map(
            (col) => DTODataColumn(
              name: col.name,
              role: col.role,
              data: Float64List.fromList(List.generate(10, (_) => double.nan)),
              textData: col.role == DTOColumnRole.text
                  ? List<String>.filled(10, '')
                  : const <String>[],
            ),
          )
          .toList();
      saveTable(tableId: active.id, columns: newColumns);
      final updated = getTable(tableId: active.id);
      _applyUpdatedTable(updated);
      tableDisplayName.value = updated.name;
      refreshCanvas.value++;
      return;
    }

    final newTree = addEmptyTable(
      parentId: parentId,
      name: 'Table',
      rowCount: BigInt.from(10),
      colCount: BigInt.from(2),
    );
    projectTree.value = newTree;
    final root = projectTree.value;
    final parent = findNodeById(root, parentId);
    if (parent != null && parent.children.isNotEmpty) {
      final newNode = parent.children.last;
      selectProjectNode(newNode.id);
    }
    markDirty();
  }

  /// Creates a new empty graph node, auto-creating a folder when none exists.
  /// Mirrors the Project Explorer "Add Item → Add Graph" behavior and selects
  /// the new graph. [chartType] accepts `"XY"`, `"Bar"`, or `"Pie"`; Bar/Pie
  /// graphs also receive a starter `[Category (Text), Value (Y)]` dataset.
  void newGraph({String chartType = 'XY'}) {
    checkpointCoalesced();
    final root = projectTree.value;
    if (root == null) return;

    final type = normalizedChartType(chartType);
    final graphName = switch (type) {
      'Bar' => 'Bar Chart',
      'Pie' => 'Pie Chart',
      _ => 'Graph',
    };

    ProjectNode? targetFolder;
    void findFolder(ProjectNode node) {
      if (targetFolder != null) return;
      if (node.nodeType == NodeType.folder && node.id != 'root_1') {
        targetFolder = node;
        return;
      }
      for (final child in node.children) {
        findFolder(child);
      }
    }

    findFolder(root);
    String? graphId;
    if (targetFolder != null) {
      graphId = addProjectNodeAndReturnId(
        targetFolder!.id,
        graphName,
        NodeType.plot,
      );
    } else {
      final folderId = addProjectNodeAndReturnId(
        'root_1',
        'Folder',
        NodeType.folder,
      );
      graphId = addProjectNodeAndReturnId(folderId, graphName, NodeType.plot);
    }
    if (graphId.isEmpty) return;

    if (type != 'XY') {
      final graphProps = getGraphProperties(nodeId: graphId);
      setGraphProperties(
        nodeId: graphId,
        props: graphProps.copyWith(
          chartType: type,
          legendPosition: type == 'Pie'
              ? 'Outside Right'
              : graphProps.legendPosition,
        ),
      );

      // Starter categorical dataset: Category (Text) + Value (Y).
      final newTree = addEmptyTable(
        parentId: graphId,
        name: 'Table',
        rowCount: BigInt.from(10),
        colCount: BigInt.from(2),
      );
      projectTree.value = newTree;
      final graphNode = findNodeById(newTree, graphId);
      ProjectNode? tableNode;
      if (graphNode != null) {
        for (final child in graphNode.children) {
          if (child.nodeType == NodeType.dataset) tableNode = child;
        }
      }
      if (tableNode != null) {
        try {
          setColumnRole(
            tableId: tableNode.id,
            colIndex: BigInt.from(0),
            role: 'Text',
          );
          renameColumn(
            tableId: tableNode.id,
            colIndex: BigInt.from(0),
            newName: 'Category',
          );
          renameColumn(
            tableId: tableNode.id,
            colIndex: BigInt.from(1),
            newName: 'Value',
          );
        } catch (_) {
          // Keep the starter table even if a column update fails.
        }
      }
    }

    selectProjectNode(graphId);
  }

  /// Canonical chart type of a graph node (`"XY"` when unknown).
  String graphChartType(String graphId) {
    try {
      return normalizedChartType(getGraphProperties(nodeId: graphId).chartType);
    } catch (_) {
      return 'XY';
    }
  }

  /// Creates a new function node in the active graph (auto-creating a
  /// Cartesian graph when the project has none or the active graph is a Pie
  /// chart) and selects it. Used by the command palette and explorer.
  void newFunction() {
    checkpointCoalesced();
    var graphId = getValidParentGraphId();
    if (graphId != null && graphChartType(graphId) == 'Pie') {
      graphId = null;
    }
    if (graphId == null) {
      newGraph();
      graphId = getValidParentGraphId();
    }
    if (graphId == null) return;
    final id = addProjectNodeAndReturnId(
      graphId,
      'Function',
      NodeType.function,
    );
    if (id.isNotEmpty) selectProjectNode(id);
  }

  /// Clears all data rows, keeping the column schema, resetting to an empty table.
  void clearTableData() {
    checkpointCoalesced();
    final active = activeTable.value;
    if (active == null) return;
    final newColumns = active.columns
        .map(
          (col) => DTODataColumn(
            name: col.name,
            role: col.role,
            data: Float64List(0),
            textData: const <String>[],
          ),
        )
        .toList();
    saveTable(tableId: active.id, columns: newColumns);
    final updated = getTable(tableId: active.id);
    _applyUpdatedTable(updated);
    tableDisplayName.value = updated.name;
    refreshCanvas.value++;
  }

  void updateTable(DTODataTable newTable) {
    checkpointCoalesced();
    activeTable.value = newTable;
    final tables = activeTables.value;
    if (tables.isNotEmpty) {
      final idx = tables.indexWhere((t) => t.id == newTable.id);
      if (idx != -1) {
        final newList = List<DTODataTable>.from(tables);
        newList[idx] = newTable;
        activeTables.value = newList;
      }
    } else {
      activeTables.value = [newTable];
    }
    markDirty();
  }

  void toggleTableEditMode() {
    isTableEditable.value = !isTableEditable.value;
  }

  void addProjectNodeWrapper(String parentId, String name, NodeType type) {
    checkpointCoalesced();
    final newTree = addProjectNode(
      parentId: parentId,
      name: name,
      nodeType: type,
    );
    projectTree.value = newTree;
    markDirty();
  }

  /// Adds a project node and returns its generated ID.
  String addProjectNodeAndReturnId(
    String parentId,
    String name,
    NodeType type,
  ) {
    checkpointCoalesced();
    final newTree = addProjectNode(
      parentId: parentId,
      name: name,
      nodeType: type,
    );
    projectTree.value = newTree;
    markDirty();
    // New node is the last child of parent with the matching type
    final parent = findNodeById(newTree, parentId);
    if (parent != null) {
      for (int i = parent.children.length - 1; i >= 0; i--) {
        if (parent.children[i].nodeType == type) return parent.children[i].id;
      }
    }
    return '';
  }

  void moveProjectNodeWrapper(String nodeId, String newParentId) {
    checkpointCoalesced();
    final newTree = moveProjectNode(nodeId: nodeId, newParentId: newParentId);
    projectTree.value = newTree;
    markDirty();
  }

  void selectProjectNode(String nodeId) {
    selectedProjectNodeId.value = nodeId;
    clearSelectedColumn();

    // Attempt to resolve node type from current project tree and fetch tables
    final root = projectTree.value;
    ProjectNode? node = findNodeById(root, nodeId);
    if (node != null) {
      String? plotId;
      if (node.nodeType == NodeType.plot) {
        plotId = node.id;
      } else if (node.nodeType == NodeType.dataset ||
          node.nodeType == NodeType.function ||
          node.nodeType == NodeType.shape) {
        if (root != null) {
          final parent = _findParentById(root, node.id);
          if (parent != null && parent.nodeType == NodeType.plot) {
            plotId = parent.id;
          }
        }
      }

      // Refresh active properties based on node type
      if (node.nodeType == NodeType.folder) {
        activeFolderProps.value = getFolderProperties(nodeId: nodeId);
        // Folders show their first descendant plot on the canvas (if any),
        // so curves (incl. functions) keep rendering at Project level.
        final firstPlot = _findFirstGraphNode(node);
        if (firstPlot != null) {
          plotId = firstPlot;
          activeGraphProps.value = getGraphProperties(nodeId: firstPlot);
          fetchTablesForGraph(firstPlot);
          final plotNode = findNodeById(root, firstPlot);
          if (plotNode != null) graphName.value = plotNode.name;
        } else {
          activeTables.value = [];
          activeTable.value = null;
        }
      } else if (node.nodeType == NodeType.plot) {
        activeGraphProps.value = getGraphProperties(nodeId: nodeId);
      } else if (node.nodeType == NodeType.dataset) {
        activeTableProps.value = getTableProperties(nodeId: nodeId);
      } else if (node.nodeType == NodeType.function) {
        activeFunctionProps.value = getFunctionProperties(nodeId: nodeId);
        if (plotId != null) {
          // Keep the data grid on the previous table; only refresh the
          // canvas set so this graph's sibling curves are available.
          fetchTablesForGraph(plotId, syncActiveTable: false);
        }
      } else if (node.nodeType == NodeType.shape) {
        activeShapeProps.value = getShapeProperties(nodeId: nodeId);
      }

      // Ensure graph properties are also loaded if a child of a graph is selected
      if (plotId != null && node.nodeType != NodeType.plot) {
        activeGraphProps.value = getGraphProperties(nodeId: plotId);
      }

      // Seed the double-click home view from the saved ranges (once).
      if (plotId != null) {
        homeViewFor(plotId, activeGraphProps.value);
      }

      if (node.nodeType == NodeType.plot) {
        // Fetch all tables for this graph from Rust and update state
        fetchTablesForGraph(nodeId);
        graphName.value = node.name;
      } else if (node.nodeType == NodeType.dataset) {
        // Single dataset selected — keep previewing the whole graph's
        // curves (siblings stay dimmed behind the highlighted one) while
        // the data grid shows the selected table. Isolate mode narrows the
        // canvas to the selected curve only.
        try {
          final table = getTable(tableId: nodeId);
          if (plotId != null) {
            fetchTablesForGraph(plotId);
          }
          activeTable.value = table;
          tableDisplayName.value = table.name;
          if (plotId != null && isolateActiveCurve.value) {
            activeTables.value = [table];
          }
        } catch (e) {
          // ignore and keep existing state
        }
      }
    }
  }

  /// Flips canvas curve visibility and re-applies it for the current
  /// dataset selection (no-op for non-dataset selections).
  void toggleIsolateActiveCurve() {
    isolateActiveCurve.value = !isolateActiveCurve.value;
    final sel = selectedProjectNodeId.value;
    final root = projectTree.value;
    if (sel != null && root != null) {
      final node = findNodeById(root, sel);
      if (node != null && node.nodeType == NodeType.dataset) {
        selectProjectNode(sel);
      }
    }
    refreshCanvas.value++;
  }

  ProjectNode? findNodeById(ProjectNode? node, String id) {
    if (node == null) return null;
    if (node.id == id) return node;
    for (var child in node.children) {
      final found = findNodeById(child, id);
      if (found != null) return found;
    }
    return null;
  }

  void reorderGraphChildren(String parentId, int oldIndex, int newIndex) {
    checkpointCoalesced();
    final newTree = reorderProjectChildren(
      parentId: parentId,
      oldIndex: BigInt.from(oldIndex),
      newIndex: BigInt.from(newIndex),
    );
    projectTree.value = newTree;
    markDirty();
  }

  /// Resolves the nearest valid parent Graph node ID (NodeType.plot).
  /// If no graph is found, returns null.
  String? getValidParentGraphId() {
    final selectedId = selectedProjectNodeId.value;
    final root = projectTree.value;
    if (root == null) return null;

    if (selectedId != null) {
      final selectedNode = findNodeById(root, selectedId);
      if (selectedNode != null) {
        if (selectedNode.nodeType == NodeType.plot) return selectedNode.id;
        // If selected is a dataset, try to find its parent graph
        final parent = _findParentOfNode(root, selectedId);
        if (parent != null && parent.nodeType == NodeType.plot) {
          return parent.id;
        }
      }
    }

    // Fallback: return the first graph in the tree
    return _findFirstGraphNode(root);
  }

  ProjectNode? _findParentOfNode(ProjectNode root, String nodeId) {
    for (var child in root.children) {
      if (child.id == nodeId) return root;
      final found = _findParentOfNode(child, nodeId);
      if (found != null) return found;
    }
    return null;
  }

  String? _findFirstGraphNode(ProjectNode node) {
    if (node.nodeType == NodeType.plot) return node.id;
    for (var child in node.children) {
      final found = _findFirstGraphNode(child);
      if (found != null) return found;
    }
    return null;
  }

  /// Fetch tables for a graph from Rust and update activeTables.
  ///
  /// When [syncActiveTable] is false the data grid keeps its current table;
  /// only the canvas series set is refreshed (Function selection).
  void fetchTablesForGraph(String graphId, {bool syncActiveTable = true}) {
    try {
      final tables = getTablesForGraph(graphId: graphId);
      activeTables.value = tables;
      if (syncActiveTable) {
        if (tables.isNotEmpty) {
          activeTable.value = tables.first;
          tableDisplayName.value = tables.first.name;
        } else {
          // Clear stale table from previous graph
          activeTable.value = null;
        }
      }
    } catch (e) {
      // Keep previous state on error
    }
  }

  void handleDataImport(String raw, String displayName) {
    checkpointCoalesced();
    _importOne(raw, displayName);
  }

  /// Imports several data files as separate tables under the active graph,
  /// as a single undo step. Returns how many were imported and the display
  /// names that failed.
  ({int imported, List<String> failed}) handleDataImports(
    List<({String raw, String name})> files,
  ) {
    checkpointCoalesced();
    var imported = 0;
    final failed = <String>[];
    for (final f in files) {
      try {
        if (_importOne(f.raw, f.name)) {
          imported++;
        } else {
          failed.add(f.name);
        }
      } catch (e) {
        debugPrint("Import failed for ${f.name}: $e");
        failed.add(f.name);
      }
    }
    return (imported: imported, failed: failed);
  }

  /// Adds one table from raw text. Returns true on success. No checkpoint —
  /// callers own the undo boundary so batches stay a single step.
  bool _importOne(String raw, String displayName) {
    final parentId = getValidParentGraphId();
    if (parentId == null) {
      debugPrint("No valid graph found to import data into.");
      return false;
    }

    // Perform insertion
    final newTree = addTableFromRaw(
      parentId: parentId,
      raw: raw,
      displayName: displayName,
    );
    projectTree.value = newTree;

    // Canonical selection path: loads graph props (viewport limits),
    // fetches tables and sets the graph name. Direct assignment of
    // selectedProjectNodeId here used to leave activeGraphProps stale/null,
    // silently disabling canvas navigation until nodes were reselected.
    selectProjectNode(parentId);
    markDirty();
    return true;
  }

  /// Handles paste operations by either updating an existing selected table
  /// or creating a new table node within the currently active graph.
  void handlePaste(String rawText, {String? displayName}) {
    checkpointCoalesced();
    final root = projectTree.value;

    // 1. If an active table exists, update it.
    if (activeTable.value != null) {
      final tableId = activeTable.value!.id;
      updateTableFromRaw(tableId: tableId, raw: rawText);

      // If a displayName is provided (e.g., "Pasted Table"), rename the node.
      if (displayName != null) {
        renameProjectNodeWrapper(tableId, displayName);
      }

      // Refresh the table data
      final updatedTable = getTable(tableId: tableId);
      activeTable.value = updatedTable;
      tableDisplayName.value = updatedTable.name;

      final parentGraph = root == null
          ? null
          : _findParentOfNode(root, tableId);
      if (parentGraph != null) {
        fetchTablesForGraph(parentGraph.id);
      }
      refreshCanvas.value++;
      markDirty();
      return;
    }

    // 2. Fallback: Import as new data node into current graph
    handleDataImport(rawText, displayName ?? 'Pasted Table');
  }

  void deleteProjectNodeWrapper(String nodeId) {
    checkpointCoalesced();
    final newTree = deleteProjectNode(nodeId: nodeId);
    projectTree.value = newTree;
    markDirty();

    // Clean up active selections if deleted
    if (selectedProjectNodeId.value == nodeId) {
      selectedProjectNodeId.value = null;
      activeTable.value = getEmptyTableData();
      activeTables.value = [];
    } else {
      // If we deleted a table that was currently the activeTable
      if (activeTable.value?.id == nodeId) {
        activeTable.value = getEmptyTableData();
      }

      // If the selected node is a graph, we should refresh its tables because one of its children might have been deleted
      final stillSelected = findNodeById(
        newTree,
        selectedProjectNodeId.value ?? '',
      );
      if (stillSelected != null && stillSelected.nodeType == NodeType.plot) {
        fetchTablesForGraph(stillSelected.id);
      }
    }
    _pruneSelectedColumn();
  }

  void renameProjectNodeWrapper(String nodeId, String newName) {
    checkpointCoalesced();
    final newTree = renameProjectNode(nodeId: nodeId, newName: newName);
    projectTree.value = newTree;
    // Also update legacy names if editing the default items
    if (nodeId == 'table_1') tableName.value = newName;
    if (nodeId == 'graph_1') graphName.value = newName;
    markDirty();
  }

  /// Re-aligns a graph's curves to a palette (curve order → color order).
  /// Returns null on success, error message otherwise.
  String? applyPalette(String graphId, String palette) {
    checkpointCoalesced();
    try {
      pal.applyPalette(graphId: graphId, palette: palette);
    } catch (e) {
      return e.toString();
    }
    // Reload the inspector snapshot when a curve is selected: the painter
    // reads Rust live, but the inspector holds a snapshot.
    final sel = selectedProjectNodeId.value;
    if (sel != null) {
      final node = findNodeById(projectTree.value, sel);
      if (node != null && node.nodeType == NodeType.dataset) {
        try {
          activeTableProps.value = getTableProperties(nodeId: sel);
        } catch (_) {
          // Keep previous snapshot on error.
        }
      }
    }
    markDirty();
    refreshCanvas.value++;
    return null;
  }

  // ---------------------------------------------------------------------------
  // Column management (Step B): structural edits on one dataset.
  // Each returns null on success, error message otherwise.
  // ---------------------------------------------------------------------------

  static String columnRoleName(DTOColumnRole role) {
    switch (role) {
      case DTOColumnRole.x:
        return 'X';
      case DTOColumnRole.y:
        return 'Y';
      case DTOColumnRole.xError:
        return 'XError';
      case DTOColumnRole.yError:
        return 'YError';
      case DTOColumnRole.text:
        return 'Text';
    }
  }

  /// Pushes [updated] to both table notifiers and marks the project dirty.
  /// The canvas listens to `activeTables`, so both must stay in sync.
  void _applyUpdatedTable(DTODataTable updated) {
    activeTable.value = updated;
    final list = activeTables.value;
    final idx = list.indexWhere((t) => t.id == updated.id);
    if (idx != -1) {
      final newList = List<DTODataTable>.from(list);
      newList[idx] = updated;
      activeTables.value = newList;
    } else {
      // Single-table view: mirror updateTable so the canvas (which listens
      // to activeTables, not activeTable) repaints immediately.
      activeTables.value = [updated];
    }
    markDirty();
  }

  String? _applyColumnUpdate(DTODataTable updated) {
    // NOTE: no checkpoint here — callers snapshot BEFORE their FFI call,
    // because the `updated` DTO is already post-mutation by the time it
    // arrives. Checkpointing here would make undo a silent no-op.
    _applyUpdatedTable(updated);
    return null;
  }

  DTODataTable? _cachedTable(String tableId) {
    final active = activeTable.value;
    if (active != null && active.id == tableId) return active;
    for (final table in activeTables.value) {
      if (table.id == tableId) return table;
    }
    try {
      return getTable(tableId: tableId);
    } catch (_) {
      return null;
    }
  }

  static int _tableRowCount(DTODataTable table) {
    var rows = 0;
    for (final col in table.columns) {
      if (col.data.length > rows) rows = col.data.length;
      if (col.textData.length > rows) rows = col.textData.length;
    }
    return rows;
  }

  static String _cleanError(Object error) =>
      error.toString().replaceFirst('Exception: ', '');

  /// Mirrors Rust `parse_text_value` for local DTO updates on Text columns.
  static double _parseTextNumeric(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return double.nan;
    final dot = trimmed.indexOf('.');
    final comma = trimmed.indexOf(',');
    String normalised;
    if (comma >= 0 && dot >= 0) {
      normalised = comma < dot
          ? trimmed.replaceAll(',', '')
          : trimmed.replaceAll('.', '').replaceAll(',', '.');
    } else if (comma >= 0) {
      normalised = trimmed.replaceAll(',', '.');
    } else {
      normalised = trimmed;
    }
    return double.tryParse(normalised) ?? double.nan;
  }

  /// Builds a new table replacing only `columns[colIndex]` for an in-bounds
  /// cell write, reusing every other column DTO reference.
  static DTODataTable _tableWithLocalCell(
    DTODataTable table,
    int row,
    int colIndex,
    double numeric,
    String text,
  ) {
    final old = table.columns[colIndex];
    final isText = old.role == DTOColumnRole.text;
    final dataLength = old.data.length > row ? old.data.length : row + 1;
    final data = Float64List(dataLength);
    if (dataLength > old.data.length) {
      data.fillRange(old.data.length, dataLength, double.nan);
    }
    data.setRange(0, old.data.length, old.data);
    data[row] = isText ? _parseTextNumeric(text) : numeric;

    List<String> textData;
    if (isText || old.textData.isNotEmpty) {
      final textLength = old.textData.length > row
          ? old.textData.length
          : row + 1;
      final next = List<String>.filled(textLength, '');
      for (var i = 0; i < old.textData.length; i++) {
        next[i] = old.textData[i];
      }
      next[row] = isText ? text : '';
      textData = next;
    } else {
      textData = old.textData;
    }

    final newColumns = List<DTODataColumn>.from(table.columns);
    newColumns[colIndex] = DTODataColumn(
      name: old.name,
      role: old.role,
      data: data,
      textData: textData,
    );
    return DTODataTable(id: table.id, name: table.name, columns: newColumns);
  }

  // ---------------------------------------------------------------------------
  // Table cell & structure wrappers (Phase 9 Step B): surgical edits return
  // null on success, an error string otherwise. Checkpoints always run BEFORE
  // the Rust mutation so undo restores the pre-edit state.
  // ---------------------------------------------------------------------------

  /// Commits one edited cell. Empty numeric input clears to `NaN`; Text
  /// columns store the trimmed raw input.
  ///
  /// Fast path: when the parsed value/text already matches the current cell
  /// and the row is materialized, returns immediately with no checkpoint,
  /// no FFI call, and no canvas repaint.
  String? commitTableCell(String tableId, int row, int col, String rawInput) {
    if (row < 0) return 'row index $row out of range';
    final table = _cachedTable(tableId);
    if (table == null) return "table '$tableId' not found";
    if (col < 0 || col >= table.columns.length) {
      return 'column index $col out of range';
    }
    final column = table.columns[col];
    final isText = column.role == DTOColumnRole.text;
    final trimmed = rawInput.trim();
    final numeric = isText
        ? double.nan
        : (trimmed.isEmpty
              ? double.nan
              : (tryParseLocalized(trimmed) ?? double.nan));
    final rows = _tableRowCount(table);
    final inBounds = row < rows;
    if (inBounds) {
      if (isText) {
        final current = row < column.textData.length
            ? column.textData[row]
            : '';
        if (current == trimmed) return null;
      } else {
        final current = row < column.data.length
            ? column.data[row]
            : double.nan;
        if (numeric.isNaN ? current.isNaN : numeric == current) return null;
      }
    }
    checkpointCoalesced();
    try {
      final newRowCount = setTableCell(
        tableId: tableId,
        row: BigInt.from(row),
        col: BigInt.from(col),
        numeric: numeric,
        text: isText ? trimmed : '',
      );
      final updated = inBounds && newRowCount.toInt() <= rows
          ? _tableWithLocalCell(table, row, col, numeric, trimmed)
          : getTable(tableId: tableId);
      _applyUpdatedTable(updated);
      return null;
    } catch (e) {
      return _cleanError(e);
    }
  }

  String? commitTableCellsBatch(String tableId, List<DTOCellPatch> patches) {
    if (patches.isEmpty) return null;
    checkpointCoalesced();
    try {
      _applyUpdatedTable(
        setTableCellsBatch(tableId: tableId, patches: patches),
      );
      return null;
    } catch (e) {
      return _cleanError(e);
    }
  }

  String? clearTableCellsRange(String tableId, int r0, int r1, int c0, int c1) {
    if (r0 < 0 || c0 < 0 || r0 > r1 || c0 > c1) return null;
    checkpointCoalesced();
    try {
      _applyUpdatedTable(
        clearTableRange(
          tableId: tableId,
          rowStart: BigInt.from(r0),
          rowEnd: BigInt.from(r1),
          colStart: BigInt.from(c0),
          colEnd: BigInt.from(c1),
        ),
      );
      return null;
    } catch (e) {
      return _cleanError(e);
    }
  }

  String? insertTableRowsAt(String tableId, int atRow, int count) {
    if (count <= 0) return 'row count must be at least 1';
    if (atRow < 0) return 'row index $atRow out of range';
    checkpointCoalesced();
    try {
      _applyUpdatedTable(
        insertTableRows(
          tableId: tableId,
          atRow: BigInt.from(atRow),
          count: BigInt.from(count),
        ),
      );
      return null;
    } catch (e) {
      return _cleanError(e);
    }
  }

  String? deleteTableRowsAt(String tableId, List<int> indices) {
    final valid = indices.where((index) => index >= 0).toList();
    if (valid.isEmpty) return null;
    checkpointCoalesced();
    try {
      _applyUpdatedTable(
        deleteTableRows(tableId: tableId, indices: Uint64List.fromList(valid)),
      );
      return null;
    } catch (e) {
      return _cleanError(e);
    }
  }

  /// Selection after inserting a column at [atCol]: focus sticks to the same
  /// logical column, shifting right when insertion lands at or before it.
  static ({String tableId, int colIndex})? selectedColumnAfterColumnInsert(
    ({String tableId, int colIndex})? current,
    String tableId,
    int atCol,
  ) {
    if (current == null || current.tableId != tableId) return current;
    if (atCol > current.colIndex) return current;
    return (tableId: current.tableId, colIndex: current.colIndex + 1);
  }

  /// Selection after removing [indices]: clears when the focused column was
  /// removed, otherwise shifts left by the number of removed columns before it.
  static ({String tableId, int colIndex})? selectedColumnAfterColumnsRemoved(
    ({String tableId, int colIndex})? current,
    String tableId,
    Iterable<int> indices,
  ) {
    if (current == null || current.tableId != tableId) return current;
    final removed = indices.toSet();
    if (removed.contains(current.colIndex)) return null;
    var shift = 0;
    for (final index in removed) {
      if (index >= 0 && index < current.colIndex) shift++;
    }
    return (tableId: current.tableId, colIndex: current.colIndex - shift);
  }

  String? insertTableColumnAt(
    String tableId,
    int atCol,
    String name,
    DTOColumnRole role,
  ) {
    checkpointCoalesced();
    try {
      final updated = insertTableColumn(
        tableId: tableId,
        atCol: BigInt.from(atCol),
        name: name,
        role: columnRoleName(role),
      );
      _applyUpdatedTable(updated);
      selectedColumn.value = selectedColumnAfterColumnInsert(
        selectedColumn.value,
        tableId,
        atCol,
      );
      return null;
    } catch (e) {
      return _cleanError(e);
    }
  }

  String? removeTableColumnsAt(String tableId, List<int> indices) {
    if (indices.isEmpty) return null;
    checkpointCoalesced();
    try {
      final updated = removeTableColumns(
        tableId: tableId,
        indices: Uint64List.fromList(indices),
      );
      _applyUpdatedTable(updated);
      final current = selectedColumn.value;
      if (current != null && current.tableId == tableId) {
        final next = selectedColumnAfterColumnsRemoved(
          current,
          tableId,
          indices,
        );
        if (next == null ||
            next.colIndex < 0 ||
            next.colIndex >= updated.columns.length) {
          selectedColumn.value = null;
        } else {
          selectedColumn.value = next;
        }
      }
      return null;
    } catch (e) {
      return _cleanError(e);
    }
  }

  String? sortTableColumn(
    String tableId,
    int colIndex, {
    required bool ascending,
  }) {
    checkpointCoalesced();
    try {
      _applyUpdatedTable(
        sortTableByColumn(
          tableId: tableId,
          colIndex: BigInt.from(colIndex),
          ascending: ascending,
        ),
      );
      return null;
    } catch (e) {
      return _cleanError(e);
    }
  }

  String? addTableColumn(String tableId, String name, DTOColumnRole role) {
    checkpointCoalesced();
    try {
      return _applyColumnUpdate(
        addColumn(tableId: tableId, name: name, role: columnRoleName(role)),
      );
    } catch (e) {
      return e.toString().replaceFirst('Exception: ', '');
    }
  }

  String? removeTableColumn(String tableId, int colIndex) {
    checkpointCoalesced();
    String? err;
    try {
      err = _applyColumnUpdate(
        removeColumn(tableId: tableId, colIndex: BigInt.from(colIndex)),
      );
    } catch (e) {
      err = e.toString().replaceFirst('Exception: ', '');
    }
    if (err == null && selectedColumn.value?.tableId == tableId) {
      clearSelectedColumn(); // indices shifted; focus would dangle
    }
    return err;
  }

  String? renameTableColumn(String tableId, int colIndex, String newName) {
    checkpointCoalesced();
    try {
      return _applyColumnUpdate(
        renameColumn(
          tableId: tableId,
          colIndex: BigInt.from(colIndex),
          newName: newName,
        ),
      );
    } catch (e) {
      return e.toString().replaceFirst('Exception: ', '');
    }
  }

  String? setTableColumnRole(String tableId, int colIndex, DTOColumnRole role) {
    checkpointCoalesced();
    try {
      return _applyColumnUpdate(
        setColumnRole(
          tableId: tableId,
          colIndex: BigInt.from(colIndex),
          role: columnRoleName(role),
        ),
      );
    } catch (e) {
      return e.toString().replaceFirst('Exception: ', '');
    }
  }

  String? moveTableColumn(String tableId, int oldIndex, int newIndex) {
    checkpointCoalesced();
    String? err;
    try {
      err = _applyColumnUpdate(
        reorderColumn(
          tableId: tableId,
          oldIndex: BigInt.from(oldIndex),
          newIndex: BigInt.from(newIndex),
        ),
      );
    } catch (e) {
      err = e.toString().replaceFirst('Exception: ', '');
    }
    if (err == null && selectedColumn.value?.tableId == tableId) {
      clearSelectedColumn(); // indices shifted; focus would dangle
    }
    return err;
  }

  /// Appends `count` blank columns of `role` (single undo step).
  String? addTableColumns(String tableId, int count, DTOColumnRole role) {
    checkpointCoalesced();
    try {
      return _applyColumnUpdate(
        addColumns(
          tableId: tableId,
          count: BigInt.from(count),
          role: columnRoleName(role),
        ),
      );
    } catch (e) {
      return e.toString().replaceFirst('Exception: ', '');
    }
  }

  /// Appends `count` blank rows to every column (single undo step).
  String? addTableRows(String tableId, int count) {
    checkpointCoalesced();
    try {
      return _applyColumnUpdate(
        addRows(tableId: tableId, count: BigInt.from(count)),
      );
    } catch (e) {
      return e.toString().replaceFirst('Exception: ', '');
    }
  }

  /// Deep-copies a node beside the original and selects the copy.
  /// Returns null on success, error message otherwise.
  String? duplicateNodeWrapper(String nodeId) {
    checkpointCoalesced();
    try {
      final root0 = projectTree.value;
      final orig = root0 != null ? findNodeById(root0, nodeId) : null;
      final newTree = duplicateNode(nodeId: nodeId);
      projectTree.value = newTree;
      if (orig != null) {
        final parent = _findParentById(newTree, nodeId);
        ProjectNode? copy;
        if (parent != null) {
          for (final c in parent.children) {
            if (c.name == '${orig.name} copy') copy = c;
          }
        }
        if (copy != null) selectProjectNode(copy.id);
      }
      markDirty();
      return null;
    } catch (e) {
      return e.toString().replaceFirst('Exception: ', '');
    }
  }

  // ---------------------------------------------------------------------------
  // Column transforms (Step C): per-cell math on one column.
  // Each returns null on success, error message otherwise.
  // ---------------------------------------------------------------------------

  String? _applyTransform(DTODataTable Function() call) {
    // Snapshot BEFORE `call()` runs: argument evaluation would otherwise
    // mutate Rust first and checkpoint post-mutation state (silent no-op undo).
    checkpointCoalesced();
    try {
      return _applyColumnUpdate(call());
    } catch (e) {
      return e.toString().replaceFirst('Exception: ', '');
    }
  }

  String? addScalarToColumn(String tableId, int colIndex, double value) {
    return _applyTransform(
      () => tr.columnAddScalar(
        tableId: tableId,
        colIndex: BigInt.from(colIndex),
        value: value,
      ),
    );
  }

  String? multiplyColumn(String tableId, int colIndex, double value) {
    return _applyTransform(
      () => tr.columnMultiplyScalar(
        tableId: tableId,
        colIndex: BigInt.from(colIndex),
        value: value,
      ),
    );
  }

  String? normalizeColumn(String tableId, int colIndex) {
    return _applyTransform(
      () =>
          tr.columnNormalize(tableId: tableId, colIndex: BigInt.from(colIndex)),
    );
  }

  String? applyColumnExpression(String tableId, int colIndex, String expr) {
    return _applyTransform(
      () => tr.columnApplyExpression(
        tableId: tableId,
        colIndex: BigInt.from(colIndex),
        expr: expr,
      ),
    );
  }

  String? fillColumnLinspace(
    String tableId,
    int colIndex,
    double start,
    double end,
  ) {
    return _applyTransform(
      () => tr.columnFillLinspace(
        tableId: tableId,
        colIndex: BigInt.from(colIndex),
        start: start,
        end: end,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // File persistence flows (Stage 2B): save / open / new.
  // Rust remains SSOT; these only snapshot/restore + track path + dirty flag.
  // Returns null on success, error message otherwise (UI shows SnackBar).
  // ---------------------------------------------------------------------------

  /// Persists current Rust state to [path]. Sets path + clean on success.
  String? saveToPath(String path) {
    try {
      final version = appVersion.trim();
      persist.saveProject(path: path, appVersion: version);
      currentFilePath.value = path;
      savedAppVersion.value = version.isEmpty ? null : version;
      markClean();
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  /// Saves to the current path. Returns error string when no path is set
  /// (caller should fall back to Save As) or when Rust reports failure.
  String? saveToCurrentPath() {
    final p = currentFilePath.value;
    if (p == null || p.isEmpty) return 'No file path set (use Save As).';
    return saveToPath(p);
  }

  /// Loads bundle at [path], replacing all UI + Rust state.
  String? openFromPath(String path) {
    checkpointCoalesced();
    try {
      final loaded = persist.loadProject(path: path);
      final version = loaded.appVersion.trim();
      _applyRestoredTree(
        loaded.tree,
        path,
        savedVersion: version.isEmpty ? null : version,
      );
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  /// Resets to the canonical empty project (Workspace > Project > Graph).
  void createNew() {
    checkpointCoalesced();
    final tree = persist.newProject();
    _applyRestoredTree(tree, null);
  }

  void _applyRestoredTree(
    ProjectNode tree,
    String? path, {
    String? savedVersion,
  }) {
    projectTree.value = tree;
    currentFilePath.value = path;
    savedAppVersion.value = savedVersion;
    selectedProjectNodeId.value = null;
    clearSelectedColumn();
    _homeViews.clear();
    activeTables.value = [];
    activeTable.value = null;
    activeFolderProps.value = null;
    activeGraphProps.value = null;
    activeTableProps.value = null;
    activeFunctionProps.value = null;
    activeShapeProps.value = null;
    tableDisplayName.value = 'Table';
    markClean();
    // Auto-select the first graph so canvas + inspector populate.
    final firstGraphId = _findFirstGraphNode(tree);
    if (firstGraphId != null) {
      selectProjectNode(firstGraphId);
    } else {
      graphName.value = 'Graph';
      tableName.value = 'Table';
    }
  }
}
