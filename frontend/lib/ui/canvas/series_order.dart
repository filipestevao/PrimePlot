// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

import '../../src/rust/api/project.dart';

/// Kind of curve a Graph child contributes to the canvas.
enum GraphSeriesKind { table, function }

/// One canvas series in Graph child order.
class GraphSeriesRef {
  const GraphSeriesRef(this.id, this.kind);

  final String id;
  final GraphSeriesKind kind;
}

/// Graph children in tree order, filtered to known tables and optional
/// functions.
///
/// Folders (and any other container nodes) are traversed so their curve
/// children keep their position. Tables that are known but missing from the
/// tree are appended at the end, preserving the old "always plot" behavior.
List<GraphSeriesRef> orderedGraphSeries(
  ProjectNode? graph,
  Iterable<String> tableIds, {
  bool includeFunctions = true,
}) {
  final refs = <GraphSeriesRef>[];
  final knownTables = tableIds.toSet();
  final seen = <String>{};

  void visit(ProjectNode node) {
    switch (node.nodeType) {
      case NodeType.dataset:
        if (knownTables.contains(node.id)) {
          refs.add(GraphSeriesRef(node.id, GraphSeriesKind.table));
          seen.add(node.id);
        }
        break;
      case NodeType.function:
        if (includeFunctions) {
          refs.add(GraphSeriesRef(node.id, GraphSeriesKind.function));
          seen.add(node.id);
        }
        break;
      case NodeType.folder:
      case NodeType.plot:
      case NodeType.shape:
        for (final child in node.children) {
          visit(child);
        }
        break;
    }
  }

  if (graph != null) {
    for (final child in graph.children) {
      visit(child);
    }
  }
  for (final id in knownTables) {
    if (!seen.contains(id)) {
      refs.add(GraphSeriesRef(id, GraphSeriesKind.table));
    }
  }
  return refs;
}
