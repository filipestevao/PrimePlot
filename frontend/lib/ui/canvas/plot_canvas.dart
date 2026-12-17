// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../../core/latex_symbols.dart';
import '../../core/number_format.dart';
import '../../core/properties_ext.dart';
import '../../core/state.dart';
import '../../core/theme.dart';
import '../../src/rust/api/data.dart';
import '../../src/rust/api/functions.dart';
import '../../src/rust/api/palettes.dart';
import '../../src/rust/api/project.dart';
import '../../src/rust/api/properties.dart';
import '../../src/rust/api/transforms.dart';
import 'column_mapping.dart';
import 'plot_geometry.dart';
import 'plot_viewport.dart';
import 'series_order.dart';

/// Palette used when `piePalette` is empty or unknown (matches Rust Tab10).
const List<String> _fallbackPiePalette = [
  '#1F77B4',
  '#FF7F0E',
  '#2CA02C',
  '#D62728',
  '#9467BD',
  '#8C564B',
  '#E377C2',
  '#7F7F7F',
  '#BCBD22',
  '#17BECF',
];

/// Row count after trimming trailing rows whose every cell is empty
/// (`NaN` numeric or blank Text). Keeps partially filled starter tables from
/// rendering phantom bar categories / pie slices.
int _materializedRowCount(DTODataTable table) {
  var rowCount = 0;
  for (final col in table.columns) {
    rowCount = math.max(rowCount, col.data.length);
    rowCount = math.max(rowCount, col.textData.length);
  }
  while (rowCount > 0 && _rowIsEmpty(table, rowCount - 1)) {
    rowCount--;
  }
  return rowCount;
}

bool _rowIsEmpty(DTODataTable table, int row) {
  for (final col in table.columns) {
    if (row < col.data.length && !col.data[row].isNaN) return false;
    if (row < col.textData.length && col.textData[row].trim().isNotEmpty) {
      return false;
    }
  }
  return true;
}

TableProperties _tablePropertiesOrDefault(String nodeId, String tableName) {
  try {
    return getTableProperties(nodeId: nodeId);
  } catch (_) {
    return TableProperties(
      legendDisplayName: tableName,
      lineStyle: 'Full',
      lineThickness: 2.5,
      lineVisible: true,
      markerType: 'Circle',
      markerVisible: false,
      lineColor: '#1F77B4',
      markerColor: '#000000',
      markerSize: 4.0,
      legendLatex: false,
      showErrorBars: true,
      errorBarColor: null,
      seriesType: 'Auto',
      barBorderColor: null,
      barFillOpacity: 0.8,
      fillArea: false,
      fillOpacity: 0.25,
      fillColor: null,
      sliceColors: const <String>[],
      errorBindings: const <ErrorColumnBinding>[],
      ySeriesColors: const <SeriesColorOverride>[],
    );
  }
}

Color _parseColor(String value, Color fallback) {
  final trimmed = value.trim();
  final rgb = RegExp(
    r'^rgb\((\d{1,3}),\s*(\d{1,3}),\s*(\d{1,3})\)$',
    caseSensitive: false,
  ).firstMatch(trimmed);
  if (rgb != null) {
    return Color.fromARGB(
      255,
      int.parse(rgb.group(1)!).clamp(0, 255),
      int.parse(rgb.group(2)!).clamp(0, 255),
      int.parse(rgb.group(3)!).clamp(0, 255),
    );
  }

  var hex = trimmed.replaceFirst('#', '');
  if (hex.length == 3) {
    hex = hex.split('').map((c) => '$c$c').join();
  }
  if (hex.length == 6) hex = 'FF$hex';
  if (hex.length != 8) return fallback;

  try {
    return Color(int.parse(hex, radix: 16));
  } catch (_) {
    return fallback;
  }
}

/// Chart area (inner plot rect) background; default publication white.
Color _chartBackground(GraphProperties? gp) =>
    _parseColor(gp?.backgroundColor ?? '#FFFFFF', const Color(0xFFFFFFFF));

/// Unified axis label color (titles + tick numbers). An explicit override
/// wins; otherwise auto-contrast against the chart page: black on light
/// pages (the white default), white on dark pages.
Color _chartLabelColor(GraphProperties? gp) {
  final override = gp?.labelColor;
  if (override != null) return _parseColor(override, const Color(0xFF000000));
  return _chartBackground(gp).computeLuminance() > 0.5
      ? const Color(0xFF000000)
      : const Color(0xFFFFFFFF);
}

/// Legend text size in logical pixels (inspector range).
double _legendFontSize(GraphProperties? gp) =>
    (gp?.legendFontSize ?? 11.0).clamp(8.0, 24.0);

/// Legend box geometry for the current font size; shared by the painter
/// (drawing) and the canvas (outside-legend margin reservation) so the two
/// can never disagree.
class _LegendLayout {
  final double padding;
  final double rowHeight;
  final double swatchWidth;
  final double boxWidth;
  final double boxHeight;

  const _LegendLayout({
    required this.padding,
    required this.rowHeight,
    required this.swatchWidth,
    required this.boxWidth,
    required this.boxHeight,
  });
}

_LegendLayout _legendLayout(
  List<String> names,
  double fontSize, {
  bool bold = false,
}) {
  final padding = fontSize * 0.75;
  final rowHeight = fontSize * 1.8;
  final swatchWidth = fontSize * 2.5;
  var maxTextWidth = 0.0;
  final style = TextStyle(
    fontSize: fontSize,
    fontWeight: bold ? FontWeight.bold : FontWeight.normal,
  );
  for (final name in names) {
    final painter = TextPainter(
      text: TextSpan(text: name, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    maxTextWidth = math.max(maxTextWidth, painter.width);
  }
  return _LegendLayout(
    padding: padding,
    rowHeight: rowHeight,
    swatchWidth: swatchWidth,
    boxWidth: padding * 3 + swatchWidth + maxTextWidth,
    boxHeight: padding * 2 + rowHeight * names.length,
  );
}

bool _legendSeriesVisible(
  int index,
  List<List<double>> xSeries,
  TableProperties props,
) {
  if (index >= xSeries.length || xSeries[index].isEmpty) return false;
  return props.lineVisible || props.markerVisible;
}

String _legendSeriesName(
  int index,
  TableProperties props,
  List<String> tableNames,
  List<String> tableIds,
  Set<String> latexFields,
) {
  final rawName = props.legendDisplayName.trim();
  final tableName = index < tableNames.length
      ? tableNames[index]
      : 'Series ${index + 1}';
  var name = rawName.isEmpty || rawName == 'Series' ? tableName : rawName;
  if (index < tableIds.length &&
      latexFields.contains('legendDisplayName_${tableIds[index]}')) {
    name = substituteSymbols(name);
  }
  return name;
}

/// Right margin reserved by an `Outside Right` legend; 0 otherwise (and for
/// the in-plot positions). Must match the painter's reservation.
double _legendReservedRight(
  GraphProperties? gp,
  List<String> names,
  double fontSize,
) {
  if (!(gp?.showLegend ?? true)) return 0;
  if ((gp?.legendPosition ?? '').trim().toLowerCase() != 'outside right') {
    return 0;
  }
  if (names.isEmpty) return 0;
  final layout = _legendLayout(names, fontSize, bold: gp?.legendBold ?? false);
  return layout.boxWidth + layout.padding * 2;
}

/// One resolved Y column of a table: row-aligned values/errors for Bar and
/// compacted finite pairs/errors for XY, with its resolved series color.
class _ResolvedYColumn {
  const _ResolvedYColumn({
    required this.yColIndex,
    required this.name,
    required this.values,
    required this.xErrorsRaw,
    required this.yErrorsRaw,
    required this.xs,
    required this.ys,
    required this.xErrors,
    required this.yErrors,
    required this.colorHex,
  });

  final int yColIndex;
  final String name;
  final List<double> values;
  final List<double> xErrorsRaw;
  final List<double> yErrorsRaw;
  final List<double> xs;
  final List<double> ys;
  final List<double> xErrors;
  final List<double> yErrors;
  final String colorHex;
}

/// A Table child resolved to canvas-ready columns before the ordered pass.
class _ResolvedTable {
  const _ResolvedTable({
    required this.name,
    required this.props,
    required this.xs,
    required this.labels,
    required this.xRaw,
    required this.yColumns,
    required this.rowCount,
    required this.hasTextColumn,
  });

  final String name;
  final TableProperties props;

  /// Finite X values from every resolved Y series (function domain envelope).
  final List<double> xs;

  /// Row-aligned category labels (Text → formatted X → `"1..N"`).
  final List<String> labels;

  /// Row-aligned numeric X values (`NaN` for Text cells).
  final List<double> xRaw;

  /// Every resolved Y column with its own errors and series color.
  final List<_ResolvedYColumn> yColumns;

  final int rowCount;

  /// True when the table owns a Text column (categorical bar axis).
  final bool hasTextColumn;
}

/// One bar series: a Dataset's Y column with its resolved style.
class _BarSeries {
  const _BarSeries({
    required this.tableId,
    required this.name,
    required this.values,
    required this.errors,
    required this.colorHex,
    required this.borderColorHex,
    required this.borderWidth,
    required this.fillOpacity,
    required this.showValues,
    required this.showErrors,
    required this.errorColorHex,
  });

  final String tableId;
  final String name;

  /// Row-aligned values (`NaN` = missing cell).
  final List<double> values;

  /// Row-aligned error magnitudes (`0` = no bar); already matched to the
  /// active orientation (`±Y` vertical / `±X` horizontal).
  final List<double> errors;

  final String colorHex;
  final String? borderColorHex;
  final double borderWidth;
  final double fillOpacity;
  final bool showValues;
  final bool showErrors;
  final String? errorColorHex;
}

/// One canvas series in Graph child order. Bars and XY/Function curves share
/// a single back-to-front paint and legend sequence.
class _PlotSeriesRef {
  const _PlotSeriesRef.line(this.index) : isBar = false;
  const _PlotSeriesRef.bar(this.index) : isBar = true;

  final int index;
  final bool isBar;
}

/// One stacked/grouped bar segment in value-axis units.
class _BarSegment {
  final double start;
  final double end;

  /// Raw value (or normalized percentage in Stacked100 mode) shown by
  /// `barShowValues` labels.
  final double labelValue;

  const _BarSegment(this.start, this.end, this.labelValue);
}

class PlotCanvas extends StatelessWidget {
  const PlotCanvas({super.key});

  @override
  Widget build(BuildContext context) {
    // Canvas also tracks the project tree so newly added Function nodes
    // appear without requiring a reselection.
    return ListenableBuilder(
      listenable: Listenable.merge([
        ProjectState.instance.refreshCanvas,
        ProjectState.instance.projectTree,
        ProjectState.instance.exportTransparent,
        ProjectState.instance.exportingFigure,
        ProjectState.instance.isolateActiveCurve,
        ProjectState.instance.selectedProjectNodeId,
        ProjectState.instance.decimalSeparator,
        ProjectState.instance.useThousands,
        ProjectState.instance.hoveredPieSlice,
      ]),
      builder: (context, _) {
        final transparent = ProjectState.instance.exportTransparent.value;
        final exporting = ProjectState.instance.exportingFigure.value;
        // Locale fingerprint: forces painter repaint on separator/grouping
        // changes even when every data value is identical.
        final formatKey =
            '${ProjectState.instance.decimalSeparator.value}_${ProjectState.instance.useThousands.value}';
        return ValueListenableBuilder<List<DTODataTable>>(
          valueListenable: ProjectState.instance.activeTables,
          builder: (context, tables, child) {
            DTODataTable? primaryTable;
            if (tables.isEmpty) {
              primaryTable = ProjectState.instance.activeTable.value;
            } else {
              primaryTable = tables.firstWhere(
                (t) =>
                    t.columns.length >= 2 &&
                    t.columns.any(
                      (c) => c.data.isNotEmpty || c.textData.isNotEmpty,
                    ),
                orElse: () => tables.first,
              );
            }

            // Selection scope: every sibling curve of the graph stays
            // visible; a selected Table or Function is highlighted and the
            // rest are dimmed. Graph selection shows everything normally.
            final st = ProjectState.instance;
            final plotId = st.activePlotId;
            final root = st.projectTree.value;
            final selectedId = st.selectedProjectNodeId.value;
            final selectedNode = (root != null && selectedId != null)
                ? st.findNodeById(root, selectedId)
                : null;
            final selectDataset = selectedNode?.nodeType == NodeType.dataset;
            final selectFunction = selectedNode?.nodeType == NodeType.function;
            final selectSeries = selectDataset || selectFunction;
            final selectedSeriesId = exporting
                ? null
                : (selectSeries ? selectedId : null);
            final canIsolate = selectDataset;
            final plotNode = (root != null && plotId != null)
                ? st.findNodeById(root, plotId)
                : null;
            final isolating = selectDataset && st.isolateActiveCurve.value;

            final toPlotScoped = tables.isNotEmpty
                ? tables
                : (!selectFunction && primaryTable != null
                      ? [primaryTable]
                      : const <DTODataTable>[]);
            final seriesRefs = orderedGraphSeries(
              plotNode,
              toPlotScoped.map((t) => t.id),
              includeFunctions: !isolating,
            );
            final scopedHasTabular = toPlotScoped.any(
              (t) =>
                  t.columns.length >= 2 &&
                  t.columns.any(
                    (c) => c.data.isNotEmpty || c.textData.isNotEmpty,
                  ),
            );

            if (!scopedHasTabular &&
                !seriesRefs.any((r) => r.kind == GraphSeriesKind.function)) {
              return Center(
                child: Text(
                  'No data available to plot.',
                  style: TextStyle(color: PrimeTheme.textSecondary),
                ),
              );
            }

            return ValueListenableBuilder<GraphProperties?>(
              valueListenable: ProjectState.instance.activeGraphProps,
              builder: (context, graphProps, child) {
                final chartKind = normalizedChartType(graphProps?.chartType);
                if (chartKind == 'Pie') {
                  // Per-slice overrides live in TableProperties, so repaint
                  // the Pie canvas when the selected dataset's props change.
                  return ValueListenableBuilder<TableProperties?>(
                    valueListenable: ProjectState.instance.activeTableProps,
                    builder: (context, _, _) => _buildPieChart(
                      graphProps: graphProps,
                      tables: toPlotScoped,
                      seriesRefs: seriesRefs,
                      selectedDatasetId: selectDataset ? selectedId : null,
                      transparent: transparent,
                      exporting: exporting,
                      formatKey: formatKey,
                    ),
                  );
                }
                return ValueListenableBuilder<TableProperties?>(
                  valueListenable: ProjectState.instance.activeTableProps,
                  builder: (context, _, child) {
                    final seriesX = <List<double>>[];
                    final seriesY = <List<double>>[];
                    final xErrorSeries = <List<double>>[];
                    final yErrorSeries = <List<double>>[];
                    final tableProps = <TableProperties>[];
                    final tableNames = <String>[];
                    final resolvedTables = <String, _ResolvedTable>{};
                    for (final tableData in toPlotScoped) {
                      if (tableData.columns.isEmpty) continue;
                      final props = _tablePropertiesOrDefault(
                        tableData.id,
                        tableData.name,
                      );
                      final mappings = resolveTableSeriesMappings(
                        tableData,
                        props,
                        graphPalette: _fallbackPiePalette,
                      );
                      final xCol = mappings.xColIndex != null
                          ? tableData.columns[mappings.xColIndex!]
                          : tableData.columns[0];
                      final textCol = mappings.textColIndex != null
                          ? tableData.columns[mappings.textColIndex!]
                          : null;

                      // Ignore trailing all-empty rows so starter tables do
                      // not render blank bar categories.
                      final rowCount = _materializedRowCount(tableData);

                      final labels = <String>[];
                      final xRaw = <double>[];
                      for (var i = 0; i < rowCount; i++) {
                        final text =
                            textCol != null && i < textCol.textData.length
                            ? textCol.textData[i]
                            : '';
                        if (text.trim().isNotEmpty) {
                          labels.add(text);
                        } else if (i < xCol.data.length &&
                            xCol.data[i].isFinite) {
                          labels.add(
                            formatTickLabel(
                              xCol.data[i],
                              graphProps: graphProps,
                            ),
                          );
                        } else {
                          labels.add('${i + 1}');
                        }
                        xRaw.add(
                          i < xCol.data.length ? xCol.data[i] : double.nan,
                        );
                      }

                      List<double> aligned(DTODataColumn? col) {
                        if (col == null) return const <double>[];
                        return List<double>.generate(
                          rowCount,
                          (i) => i < col.data.length ? col.data[i] : double.nan,
                        );
                      }

                      final resolvedY = <_ResolvedYColumn>[];
                      final envelopeXs = <double>[];
                      for (final series in mappings.ySeries) {
                        final yCol = series.yColumn;
                        final xErrCol = series.xErrorColIndex != null
                            ? tableData.columns[series.xErrorColIndex!]
                            : null;
                        final yErrCol = series.yErrorColIndex != null
                            ? tableData.columns[series.yErrorColIndex!]
                            : null;
                        final values = aligned(yCol);
                        final xErrorsRaw = aligned(xErrCol);
                        final yErrorsRaw = aligned(yErrCol);

                        final xClean = <double>[];
                        final yClean = <double>[];
                        final xErrClean = <double>[];
                        final yErrClean = <double>[];
                        var hasXErr = false;
                        var hasYErr = false;
                        final len = math.min(
                          xCol.data.length,
                          yCol.data.length,
                        );
                        for (var i = 0; i < len; i++) {
                          if (!xCol.data[i].isNaN && !yCol.data[i].isNaN) {
                            xClean.add(xCol.data[i]);
                            yClean.add(yCol.data[i]);
                            final xErr = i < xErrorsRaw.length
                                ? xErrorsRaw[i]
                                : 0.0;
                            final yErr = i < yErrorsRaw.length
                                ? yErrorsRaw[i]
                                : 0.0;
                            final xErrValue = xErr.isFinite && xErr > 0
                                ? xErr
                                : 0.0;
                            final yErrValue = yErr.isFinite && yErr > 0
                                ? yErr
                                : 0.0;
                            xErrClean.add(xErrValue);
                            yErrClean.add(yErrValue);
                            if (xErrValue > 0) hasXErr = true;
                            if (yErrValue > 0) hasYErr = true;
                          }
                        }
                        envelopeXs.addAll(xClean);
                        resolvedY.add(
                          _ResolvedYColumn(
                            yColIndex: series.yColIndex,
                            name: yCol.name,
                            values: values,
                            xErrorsRaw: xErrorsRaw,
                            yErrorsRaw: yErrorsRaw,
                            xs: xClean,
                            ys: yClean,
                            xErrors: hasXErr ? xErrClean : const <double>[],
                            yErrors: hasYErr ? yErrClean : const <double>[],
                            colorHex: series.seriesColorHex,
                          ),
                        );
                      }

                      resolvedTables[tableData.id] = _ResolvedTable(
                        name: tableData.name,
                        props: props,
                        xs: envelopeXs,
                        labels: labels,
                        xRaw: xRaw,
                        yColumns: resolvedY,
                        rowCount: rowCount,
                        hasTextColumn: textCol != null,
                      );
                    }

                    // Analytical `f(x)` curves, sampled live over the view
                    // range (explicit graph limits, else tabular envelope,
                    // else [-10, 10]). Local per-function domain overrides
                    // apply inside Rust. Broken equations are skipped here;
                    // the Function inspector surfaces the error.
                    var lo = -10.0;
                    var hi = 10.0;
                    var fMin = double.infinity;
                    var fMax = double.negativeInfinity;
                    for (final table in resolvedTables.values) {
                      for (final x in table.xs) {
                        if (x.isFinite) {
                          if (x < fMin) fMin = x;
                          if (x > fMax) fMax = x;
                        }
                      }
                    }
                    if (fMin.isFinite && fMax.isFinite && fMax > fMin) {
                      lo = fMin;
                      hi = fMax;
                    }
                    final gxMin = graphProps?.xMin;
                    final gxMax = graphProps?.xMax;
                    if (gxMin != null &&
                        gxMax != null &&
                        gxMin.isFinite &&
                        gxMax.isFinite &&
                        gxMax > gxMin) {
                      lo = gxMin;
                      hi = gxMax;
                    }

                    final tableIds = <String>[];
                    final barSeries = <_BarSeries>[];
                    final paintOrder = <_PlotSeriesRef>[];
                    final barOrientation = parseBarOrientation(
                      graphProps?.barOrientation,
                    );
                    final barMode = parseBarMode(graphProps?.barMode);
                    final barWidth = (graphProps?.barWidth ?? 0.72).clamp(
                      0.1,
                      1.0,
                    );
                    final barBorderWidth = (graphProps?.barBorderWidth ?? 0.0)
                        .clamp(0.0, 12.0);
                    final barShowValues = graphProps?.barShowValues ?? false;
                    var barLabels = <String>[];
                    var barNumericCenters = <double>[];
                    var barBasisSet = false;

                    for (final ref in seriesRefs) {
                      if (ref.kind == GraphSeriesKind.table) {
                        final table = resolvedTables[ref.id];
                        if (table == null) continue;
                        final props = table.props;

                        if (effectiveSeriesType(props, graphProps) == 'Bar') {
                          if (!barBasisSet) {
                            barBasisSet = true;
                            barLabels =
                                barOrientation == BarOrientation.horizontal ||
                                    table.hasTextColumn
                                ? table.labels
                                : const <String>[];
                            barNumericCenters = table.xRaw;
                          }
                          final singleY = table.yColumns.length == 1;
                          var baseName = props.legendDisplayName.trim();
                          if (baseName.isEmpty || baseName == 'Series') {
                            baseName = table.name;
                          }
                          if (ProjectState.instance.getLatexMode(
                            ref.id,
                            'legendDisplayName',
                          )) {
                            baseName = substituteSymbols(baseName);
                          }
                          for (final yColumn in table.yColumns) {
                            final errors =
                                barOrientation == BarOrientation.vertical
                                ? yColumn.yErrorsRaw
                                : yColumn.xErrorsRaw;
                            barSeries.add(
                              _BarSeries(
                                tableId: ref.id,
                                name: singleY
                                    ? baseName
                                    : '$baseName · ${yColumn.name}',
                                values: yColumn.values,
                                errors: errors,
                                colorHex: yColumn.colorHex,
                                borderColorHex: props.barBorderColor,
                                borderWidth: barBorderWidth,
                                fillOpacity: props.barFillOpacity,
                                showValues: barShowValues,
                                showErrors: props.showErrorBars,
                                errorColorHex: props.errorBarColor,
                              ),
                            );
                            paintOrder.add(
                              _PlotSeriesRef.bar(barSeries.length - 1),
                            );
                          }
                          continue;
                        }

                        final singleY = table.yColumns.length == 1;
                        final rawBase = props.legendDisplayName.trim();
                        final baseName = rawBase.isEmpty || rawBase == 'Series'
                            ? table.name
                            : rawBase;
                        for (final yColumn in table.yColumns) {
                          final seriesProps = singleY
                              ? props
                              : props.copyWith(
                                  lineColor: yColumn.colorHex,
                                  legendDisplayName:
                                      '$baseName · ${yColumn.name}',
                                );
                          seriesX.add(yColumn.xs);
                          seriesY.add(yColumn.ys);
                          xErrorSeries.add(yColumn.xErrors);
                          yErrorSeries.add(yColumn.yErrors);
                          tableNames.add(
                            singleY
                                ? table.name
                                : '$baseName · ${yColumn.name}',
                          );
                          tableIds.add(ref.id);
                          tableProps.add(seriesProps);
                          paintOrder.add(
                            _PlotSeriesRef.line(seriesX.length - 1),
                          );
                        }
                      } else {
                        final fn = plotNode == null
                            ? null
                            : st.findNodeById(plotNode, ref.id);
                        FunctionProperties fprops;
                        try {
                          fprops = getFunctionProperties(nodeId: ref.id);
                        } catch (_) {
                          continue;
                        }
                        List<Point2D> pts;
                        try {
                          pts = getFunctionCurveData(
                            nodeId: ref.id,
                            viewportXMin: lo,
                            viewportXMax: hi,
                          );
                        } catch (_) {
                          continue;
                        }
                        if (pts.isEmpty) continue;
                        seriesX.add([for (final p in pts) p.x]);
                        seriesY.add([for (final p in pts) p.y]);
                        xErrorSeries.add(const <double>[]);
                        yErrorSeries.add(const <double>[]);
                        tableIds.add(ref.id);
                        tableProps.add(
                          TableProperties(
                            // Empty/"Series" falls back to the node name in
                            // the legend, mirroring Table curves.
                            legendDisplayName: fprops.legendDisplayName,
                            lineStyle: fprops.lineStyle,
                            lineThickness: fprops.lineThickness,
                            lineVisible: true,
                            markerType: 'None',
                            markerVisible: false,
                            lineColor: fprops.lineColor,
                            markerColor: '#000000',
                            markerSize: 4.0,
                            legendLatex: fprops.legendLatex,
                            showErrorBars: true,
                            errorBarColor: null,
                            seriesType: 'Auto',
                            barBorderColor: null,
                            barFillOpacity: 0.8,
                            fillArea: fprops.fillArea,
                            fillOpacity: fprops.fillOpacity,
                            fillColor: fprops.fillColor,
                            sliceColors: const <String>[],
                            errorBindings: const <ErrorColumnBinding>[],
                            ySeriesColors: const <SeriesColorOverride>[],
                          ),
                        );
                        tableNames.add(fn?.name ?? 'Series');
                        paintOrder.add(_PlotSeriesRef.line(seriesX.length - 1));
                      }
                    }

                    final valueScale = barOrientation == BarOrientation.vertical
                        ? plotAxisScale(graphProps?.yScale)
                        : plotAxisScale(graphProps?.xScale);
                    final barBounds = barSeries.isEmpty
                        ? null
                        : computeBarBounds(
                            seriesValues: [
                              for (final bar in barSeries) bar.values,
                            ],
                            orientation: barOrientation,
                            mode: barMode,
                            labels: barLabels,
                            numericCenters: barNumericCenters,
                            barWidth: barWidth,
                            logValueScale:
                                barMode != BarGroupMode.stacked100 &&
                                valueScale == PlotAxisScale.log,
                          );
                    final latexFields = <String>{};
                    final s = ProjectState.instance;
                    final graphNodeId = plotId;
                    if (graphNodeId != null && graphProps != null) {
                      if (s.getLatexMode(graphNodeId, 'xLabel')) {
                        latexFields.add('xLabel');
                      }
                      if (s.getLatexMode(graphNodeId, 'yLabel')) {
                        latexFields.add('yLabel');
                      }
                    }
                    for (final tid in tableIds) {
                      if (s.getLatexMode(tid, 'legendDisplayName')) {
                        latexFields.add('legendDisplayName_$tid');
                      }
                    }
                    final hasLatexLabels =
                        latexFields.contains('xLabel') ||
                        latexFields.contains('yLabel');
                    final legendNames = <String>[];
                    for (final ref in paintOrder) {
                      if (ref.isBar) {
                        final bar = barSeries[ref.index];
                        if (bar.values.any((value) => value.isFinite)) {
                          legendNames.add(bar.name);
                        }
                      } else {
                        final i = ref.index;
                        if (_legendSeriesVisible(i, seriesX, tableProps[i])) {
                          legendNames.add(
                            _legendSeriesName(
                              i,
                              tableProps[i],
                              tableNames,
                              tableIds,
                              latexFields,
                            ),
                          );
                        }
                      }
                    }
                    final legendReserved = _legendReservedRight(
                      graphProps,
                      legendNames,
                      _legendFontSize(graphProps),
                    );

                    Widget baseCanvas;
                    if (hasLatexLabels && graphProps != null) {
                      final gp = graphProps;
                      baseCanvas = LayoutBuilder(
                        builder: (context, constraints) {
                          final size = Size(
                            constraints.maxWidth,
                            constraints.maxHeight,
                          );
                          final margins =
                              resolvePlotView(
                                xSeries: seriesX,
                                ySeries: seriesY,
                                graphProps: gp,
                                legendReservedRight: legendReserved,
                                barBounds: barBounds,
                                canvasWidth: size.width,
                              )?.margins ??
                              PlotMargins.fallback;
                          return Stack(
                            clipBehavior: Clip.none,
                            children: [
                              CustomPaint(
                                painter: _MultiSeriesPlotPainter(
                                  xSeries: seriesX,
                                  ySeries: seriesY,
                                  xErrorSeries: xErrorSeries,
                                  yErrorSeries: yErrorSeries,
                                  graphProps: gp,
                                  tableProps: tableProps,
                                  tableNames: tableNames,
                                  latexFields: latexFields,
                                  tableIds: tableIds,
                                  formatKey: formatKey,
                                  transparentBackground: transparent,
                                  selectedSeriesId: selectedSeriesId,
                                  legendReservedRight: legendReserved,
                                  barSeries: barSeries,
                                  barBounds: barBounds,
                                  paintOrder: paintOrder,
                                ),
                                child: Container(),
                              ),
                              ..._buildLatexOverlays(
                                gp,
                                size,
                                latexFields,
                                margins,
                              ),
                            ],
                          );
                        },
                      );
                    } else {
                      baseCanvas = CustomPaint(
                        painter: _MultiSeriesPlotPainter(
                          xSeries: seriesX,
                          ySeries: seriesY,
                          xErrorSeries: xErrorSeries,
                          yErrorSeries: yErrorSeries,
                          graphProps: graphProps,
                          tableProps: tableProps,
                          tableNames: tableNames,
                          latexFields: latexFields,
                          tableIds: tableIds,
                          formatKey: formatKey,
                          transparentBackground: transparent,
                          selectedSeriesId: selectedSeriesId,
                          legendReservedRight: legendReserved,
                          barSeries: barSeries,
                          barBounds: barBounds,
                          paintOrder: paintOrder,
                        ),
                        child: Container(),
                      );
                    }

                    Widget canvas = PlotViewport(
                      xSeries: seriesX,
                      ySeries: seriesY,
                      graphProps: graphProps,
                      plotId: ProjectState.instance.activePlotId,
                      legendReservedRight: legendReserved,
                      barBounds: barBounds,
                      child: RepaintBoundary(
                        key: ProjectState.instance.canvasCaptureKey,
                        child: baseCanvas,
                      ),
                    );

                    if (graphProps?.aspectRatio != null) {
                      canvas = Center(
                        child: AspectRatio(
                          aspectRatio: graphProps!.aspectRatio!,
                          child: canvas,
                        ),
                      );
                    }

                    return ClipRRect(
                      child: Stack(
                        children: [
                          canvas,
                          // Curve visibility toggle — dataset-only (it targets
                          // that curve and hides Functions while isolating).
                          if (canIsolate && selectedId != null)
                            Positioned(
                              top: 6,
                              right: 38,
                              child: ValueListenableBuilder<bool>(
                                valueListenable:
                                    ProjectState.instance.isolateActiveCurve,
                                builder: (context, isolate, _) {
                                  return Tooltip(
                                    message: isolate
                                        ? 'Show all curves (highlight selected)'
                                        : 'Isolate selected curve',
                                    child: InkWell(
                                      onTap: () => ProjectState.instance
                                          .toggleIsolateActiveCurve(),
                                      borderRadius: BorderRadius.circular(4),
                                      child: Container(
                                        width: 26,
                                        height: 26,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: PrimeTheme.panelBackground
                                              .withValues(alpha: 0.9),
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                          border: Border.all(
                                            color: isolate
                                                ? PrimeTheme.primaryAccent
                                                : PrimeTheme.borderSide,
                                          ),
                                        ),
                                        child: Icon(
                                          isolate
                                              ? Icons.filter_1
                                              : Icons.layers,
                                          size: 14,
                                          color: isolate
                                              ? PrimeTheme.primaryAccent
                                              : PrimeTheme.textSecondary,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          // Statistics toggle (σ button + Ctrl+H). Export
                          // lives in the Graph header ··· menu.
                          Positioned(
                            top: 6,
                            right: 6,
                            child: ValueListenableBuilder<bool>(
                              valueListenable:
                                  ProjectState.instance.showStatsHud,
                              builder: (context, show, _) {
                                return Tooltip(
                                  message: show
                                      ? 'Hide series statistics (Ctrl+H)'
                                      : 'Show series statistics (Ctrl+H)',
                                  child: InkWell(
                                    onTap: () =>
                                        ProjectState
                                                .instance
                                                .showStatsHud
                                                .value =
                                            !show,
                                    borderRadius: BorderRadius.circular(4),
                                    child: Container(
                                      width: 26,
                                      height: 26,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: PrimeTheme.panelBackground
                                            .withValues(alpha: 0.9),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(
                                          color: show
                                              ? PrimeTheme.primaryAccent
                                              : PrimeTheme.borderSide,
                                        ),
                                      ),
                                      child: Text(
                                        'σ',
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: show
                                              ? PrimeTheme.primaryAccent
                                              : PrimeTheme.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                          ValueListenableBuilder<bool>(
                            valueListenable: ProjectState.instance.showStatsHud,
                            builder: (context, show, _) {
                              if (!show) {
                                return const SizedBox.shrink();
                              }
                              return Positioned(
                                top: 38,
                                right: 6,
                                child: _StatsPanel(
                                  graphId: ProjectState.instance.activePlotId,
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  /// Pie/Donut branch: one target dataset, positive finite rows only.
  /// Honors a selected child Dataset, otherwise the first Dataset in graph
  /// tree order (Functions are ignored).
  Widget _buildPieChart({
    required GraphProperties? graphProps,
    required List<DTODataTable> tables,
    required List<GraphSeriesRef> seriesRefs,
    required String? selectedDatasetId,
    required bool transparent,
    required bool exporting,
    required String formatKey,
  }) {
    final byId = {for (final table in tables) table.id: table};
    DTODataTable? pieTable;
    if (selectedDatasetId != null) {
      for (final ref in seriesRefs) {
        if (ref.kind != GraphSeriesKind.table) continue;
        if (ref.id == selectedDatasetId) {
          pieTable = byId[ref.id];
          break;
        }
      }
    }
    if (pieTable == null) {
      for (final ref in seriesRefs) {
        if (ref.kind != GraphSeriesKind.table) continue;
        final candidate = byId[ref.id];
        if (candidate != null && candidate.columns.isNotEmpty) {
          pieTable = candidate;
          break;
        }
      }
    }
    if (pieTable == null) {
      return _piePlaceholder(
        'No positive values to plot.',
        graphProps,
        transparent,
      );
    }

    final slices = _pieSlices(pieTable, graphProps);
    if (slices.isEmpty) {
      return _piePlaceholder(
        'No positive values to plot.',
        graphProps,
        transparent,
      );
    }

    final legendNames = [for (final slice in slices) slice.label];
    final legendReserved = _legendReservedRight(
      graphProps,
      legendNames,
      _legendFontSize(graphProps),
    );

    Widget canvas = PlotViewport(
      xSeries: const [],
      ySeries: const [],
      graphProps: graphProps,
      plotId: ProjectState.instance.activePlotId,
      legendReservedRight: legendReserved,
      pieSlices: slices,
      child: RepaintBoundary(
        key: ProjectState.instance.canvasCaptureKey,
        child: CustomPaint(
          painter: _PiePlotPainter(
            slices: slices,
            graphProps: graphProps,
            transparentBackground: transparent,
            formatKey: formatKey,
            legendReservedRight: legendReserved,
            hoveredSliceIndex: exporting
                ? null
                : ProjectState.instance.hoveredPieSlice.value,
          ),
          child: Container(),
        ),
      ),
    );

    if (graphProps?.aspectRatio != null) {
      canvas = Center(
        child: AspectRatio(
          aspectRatio: graphProps!.aspectRatio!,
          child: canvas,
        ),
      );
    }
    return canvas;
  }

  Widget _piePlaceholder(
    String message,
    GraphProperties? graphProps,
    bool transparent,
  ) {
    return Container(
      color: transparent ? Colors.transparent : _chartBackground(graphProps),
      alignment: Alignment.center,
      child: Text(
        message,
        style: TextStyle(color: _chartLabelColor(graphProps)),
      ),
    );
  }

  /// Resolves the target table's first Text / X / Y columns into positive
  /// slices. Labels fall back to formatted X, then `"Slice N"`.
  List<PieSlice> _pieSlices(DTODataTable table, GraphProperties? graphProps) {
    if (table.columns.isEmpty) return const <PieSlice>[];

    DTODataColumn? xCol;
    DTODataColumn? yCol;
    DTODataColumn? textCol;
    for (final col in table.columns) {
      if (col.role == DTOColumnRole.x && xCol == null) xCol = col;
      if (col.role == DTOColumnRole.y && yCol == null) yCol = col;
      if (col.role == DTOColumnRole.text && textCol == null) textCol = col;
    }
    if (yCol == null) {
      final numeric = [
        for (final col in table.columns)
          if (col.role != DTOColumnRole.text) col,
      ];
      if (numeric.length > 1) {
        yCol = numeric[1];
      } else if (numeric.isNotEmpty) {
        yCol = numeric.first;
      }
    }
    if (yCol == null) return const <PieSlice>[];

    var palette = _fallbackPiePalette;
    try {
      final resolved = paletteColors(
        palette: (graphProps?.piePalette ?? 'Tab10').trim(),
      );
      if (resolved.isNotEmpty) palette = resolved;
    } catch (_) {
      // Unknown palette (e.g. deleted custom): keep the Tab10 fallback.
    }

    var overrides = const <String>[];
    try {
      overrides = getTableProperties(nodeId: table.id).sliceColors;
    } catch (_) {
      overrides = const <String>[];
    }

    // Trim trailing blank cells so partially filled category tables render
    // only real slices.
    final rowCount = _materializedRowCount(table);

    final slices = <PieSlice>[];
    for (var row = 0; row < rowCount; row++) {
      final value = row < yCol.data.length ? yCol.data[row] : double.nan;
      if (!value.isFinite || value <= 0) continue;

      final text = textCol != null && row < textCol.textData.length
          ? textCol.textData[row].trim()
          : '';
      final String label;
      if (text.isNotEmpty) {
        label = text;
      } else if (xCol != null &&
          row < xCol.data.length &&
          xCol.data[row].isFinite) {
        label = formatTickLabel(xCol.data[row], graphProps: graphProps);
      } else {
        label = 'Slice ${row + 1}';
      }

      final override = row < overrides.length ? overrides[row].trim() : '';
      final color = override.isNotEmpty
          ? override
          : palette[row % palette.length];
      slices.add(PieSlice(label: label, value: value, colorHex: color));
    }
    return slices;
  }

  List<Widget> _buildLatexOverlays(
    GraphProperties graphProps,
    Size size,
    Set<String> latexFields,
    PlotMargins margins,
  ) {
    // Identical style AND metrics to the painter's titles: the overlay box
    // coincides exactly with the painted text box, so `$` toggles glyphs
    // without moving them.
    final labelStyle = TextStyle(
      fontSize: axisTitleSize(graphProps),
      fontWeight: FontWeight.bold,
      color: _chartLabelColor(graphProps),
    );
    final textH = TextPainter(
      text: TextSpan(text: 'Hg', style: labelStyle),
      textDirection: TextDirection.ltr,
    )..layout();

    final overlays = <Widget>[];

    if (latexFields.contains('xLabel')) {
      overlays.add(
        Positioned(
          left: margins.left,
          right: margins.right,
          top: size.height - margins.bottom + margins.xTitleTop,
          height: textH.height,
          child: Center(
            // RichText gets unbounded width inside the (possibly narrow)
            // overlay strip so a title never wraps; it paints outside the
            // box instead.
            child: OverflowBox(
              maxWidth: double.infinity,
              maxHeight: double.infinity,
              alignment: Alignment.center,
              child: RichText(
                textAlign: TextAlign.center,
                text: TextSpan(
                  children: buildLatexSpans(
                    graphProps.xLabel,
                    style: labelStyle,
                    forceLatex: true,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (latexFields.contains('yLabel')) {
      overlays.add(
        Positioned(
          // Same strip as the painter's rotated title: [axis - gap - lineH].
          left: margins.left - margins.yTitleFromAxis,
          width: textH.height,
          top: margins.top,
          bottom: margins.bottom,
          child: Center(
            child: Transform.rotate(
              angle: -math.pi / 2,
              child: OverflowBox(
                maxWidth: double.infinity,
                maxHeight: double.infinity,
                alignment: Alignment.center,
                child: RichText(
                  text: TextSpan(
                    children: buildLatexSpans(
                      graphProps.yLabel,
                      style: labelStyle,
                      forceLatex: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return overlays;
  }
}

class _MultiSeriesPlotPainter extends CustomPainter {
  final List<List<double>> xSeries;
  final List<List<double>> ySeries;
  final List<List<double>> xErrorSeries;
  final List<List<double>> yErrorSeries;
  final GraphProperties? graphProps;
  final List<TableProperties> tableProps;
  final List<String> tableNames;
  final Set<String> latexFields;
  final List<String> tableIds;

  /// Locale fingerprint (`<sep>_<grouping>`): forces repaint when number
  /// formatting changes even if all data is identical.
  final String formatKey;

  /// True skips the page fill (transparent figure export).
  final bool transparentBackground;

  /// Selected Table or Function id: its curve is highlighted (full color,
  /// +0.75px stroke) and siblings are dimmed to 45% alpha for preview.
  /// Null = render everything normally.
  final String? selectedSeriesId;

  /// Right-margin space reserved for an `Outside Right` legend; computed by
  /// the canvas from the same layout helper the legend drawing uses.
  final double legendReservedRight;

  /// Bar series (datasets whose effective series type is Bar) and their
  /// shared data-space layout.
  final List<_BarSeries> barSeries;
  final BarBounds? barBounds;

  /// Mixed Bar/XY series in Graph child order. First item paints last (top).
  final List<_PlotSeriesRef> paintOrder;

  _MultiSeriesPlotPainter({
    required this.xSeries,
    required this.ySeries,
    required this.xErrorSeries,
    required this.yErrorSeries,
    required this.graphProps,
    required this.tableProps,
    required this.tableNames,
    this.latexFields = const {},
    this.tableIds = const [],
    this.formatKey = '._false',
    this.transparentBackground = false,
    this.selectedSeriesId,
    this.legendReservedRight = 0.0,
    this.barSeries = const [],
    this.barBounds,
    this.paintOrder = const [],
  });

  @override
  void paint(Canvas canvas, Size size) {
    final hasBars = barBounds != null && barSeries.isNotEmpty;
    if ((xSeries.isEmpty || ySeries.isEmpty) && !hasBars) return;

    // Limits resolved in transformed space (shared with viewport gestures).
    final resolved = resolvePlotView(
      xSeries: xSeries,
      ySeries: ySeries,
      graphProps: graphProps,
      legendReservedRight: legendReservedRight,
      barBounds: barBounds,
      canvasWidth: size.width,
    );
    if (resolved == null) return;

    final xScale = resolved.xScale;
    final yScale = resolved.yScale;
    var minX = resolved.minX;
    var maxX = resolved.maxX;
    var minY = resolved.minY;
    var maxY = resolved.maxY;

    final margins = resolved.margins;
    final marginLeft = margins.left;
    final marginBottom = margins.bottom;
    final marginTop = margins.top;
    final marginRight = margins.right;
    final plotWidth = size.width - marginLeft - marginRight;
    final plotHeight = size.height - marginTop - marginBottom;
    if (plotWidth <= 0 || plotHeight <= 0) return;

    // Chart page: the whole canvas area (plot rect + axis/title margins)
    // shares one background — white by default. Transparent exports skip
    // the fill entirely.
    if (!transparentBackground) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()..color = _chartBackground(graphProps),
      );
    }

    final showGrid = graphProps?.showGrid ?? true;
    final showXAxis = graphProps?.xVisible ?? true;
    final showYAxis = graphProps?.yVisible ?? true;
    final titleSize = axisTitleSize(graphProps);
    final tickSize = axisTickSize(graphProps);
    final axisBase = PrimeTheme.canvasAxis;
    final gridBase = PrimeTheme.canvasGrid;
    final axisOverride = graphProps?.axisColor;
    final gridOverride = graphProps?.gridColor;
    final paintAxis = Paint()
      ..color = axisOverride != null
          ? _parseColor(axisOverride, axisBase)
          : axisBase
      ..strokeWidth = 1.5;
    final paintGrid = Paint()
      ..color = gridOverride != null
          ? _parseColor(gridOverride, gridBase)
          : gridBase
      ..strokeWidth = 1.0;
    final paintMinorGrid = Paint()
      ..color = paintGrid.color.withValues(alpha: paintGrid.color.a * 0.5)
      ..strokeWidth = 1.0;

    Offset? mapToScreen(double x, double y) {
      final tx = transformValue(x, xScale);
      final ty = transformValue(y, yScale);
      if (tx == null || ty == null) return null;
      final screenX = marginLeft + ((tx - minX) / (maxX - minX)) * plotWidth;
      final screenY =
          marginTop + plotHeight - (((ty - minY) / (maxY - minY)) * plotHeight);
      if (!screenX.isFinite || !screenY.isFinite) return null;
      return Offset(screenX, screenY);
    }

    double? screenXForRaw(double raw) {
      final t = transformValue(raw, xScale);
      if (t == null || !t.isFinite) return null;
      final screen = marginLeft + ((t - minX) / (maxX - minX)) * plotWidth;
      return screen.isFinite ? screen : null;
    }

    double? screenYForRaw(double raw) {
      final t = transformValue(raw, yScale);
      if (t == null || !t.isFinite) return null;
      final screen =
          marginTop + plotHeight - (((t - minY) / (maxY - minY)) * plotHeight);
      return screen.isFinite ? screen : null;
    }

    void drawAxisAndGrid() {
      final labelColor = _chartLabelColor(graphProps);
      final textStyle = TextStyle(color: labelColor, fontSize: tickSize);
      final bottom = size.height - marginBottom;
      final right = size.width - marginRight;
      final showMinorGrid = graphProps?.showMinorGrid ?? false;
      final categoricalBars = barBounds?.hasCategories ?? false;
      final verticalBars = barBounds?.orientation == BarOrientation.vertical;
      final horizontalBars =
          barBounds?.orientation == BarOrientation.horizontal;
      final verticalCategory = categoricalBars && verticalBars;
      final horizontalCategory = categoricalBars && horizontalBars;
      final percentBars = barBounds?.mode == BarGroupMode.stacked100;
      final xTicks = <({double screen, double raw})>[];
      final yTicks = <({double screen, double raw})>[];

      String valueLabel(double raw) {
        final formatted = formatTickLabel(raw, graphProps: graphProps);
        return percentBars ? '$formatted %' : formatted;
      }

      String axisScaleName(PlotAxisScale scale) {
        if (scale == PlotAxisScale.log) return 'Log';
        if (scale == PlotAxisScale.sqrt) return 'Sqrt';
        return 'Linear';
      }

      final rawMinX = inverseTransformValue(minX, xScale);
      final rawMaxX = inverseTransformValue(maxX, xScale);
      if (!verticalCategory) {
        for (final rawX in computeNiceTicks(
          rawMinX,
          rawMaxX,
          targetIntervals: axisIntervalCount(graphProps?.xDivisions),
          scale: axisScaleName(xScale),
        )) {
          final t = transformValue(rawX, xScale);
          if (t == null) continue;
          xTicks.add((
            screen: marginLeft + ((t - minX) / (maxX - minX)) * plotWidth,
            raw: rawX,
          ));
        }
      }

      final rawMinY = inverseTransformValue(minY, yScale);
      final rawMaxY = inverseTransformValue(maxY, yScale);
      if (!horizontalCategory) {
        for (final rawY in computeNiceTicks(
          rawMinY,
          rawMaxY,
          targetIntervals: axisIntervalCount(graphProps?.yDivisions),
          scale: axisScaleName(yScale),
        )) {
          final t = transformValue(rawY, yScale);
          if (t == null) continue;
          yTicks.add((
            screen:
                marginTop +
                plotHeight -
                ((t - minY) / (maxY - minY)) * plotHeight,
            raw: rawY,
          ));
        }
      }

      for (final tick in xTicks) {
        final screenX = tick.screen;
        if (showGrid) {
          canvas.drawLine(
            Offset(screenX, bottom),
            Offset(screenX, marginTop),
            paintGrid,
          );
        }

        if (showXAxis) {
          canvas.drawLine(
            Offset(screenX, bottom),
            Offset(screenX, bottom + 5),
            paintAxis,
          );
          final label = TextPainter(
            text: TextSpan(
              text: horizontalBars
                  ? valueLabel(tick.raw)
                  : formatTickLabel(tick.raw, graphProps: graphProps),
              style: textStyle,
            ),
            textDirection: TextDirection.ltr,
          );
          label.layout();
          label.paint(
            canvas,
            Offset(screenX - label.width / 2, bottom + kAxisLabelGap),
          );
        }
      }

      // Categorical X axis (Vertical bars): one tick per table row.
      final categoryBounds = barBounds;
      if (verticalCategory && categoryBounds != null) {
        for (var i = 0; i < categoryBounds.labels.length; i++) {
          final screenX = screenXForRaw(categoryBounds.centers[i]);
          if (screenX == null || screenX < marginLeft || screenX > right) {
            continue;
          }
          if (!showXAxis) continue;
          canvas.drawLine(
            Offset(screenX, bottom),
            Offset(screenX, bottom + 5),
            paintAxis,
          );
          final label = TextPainter(
            text: TextSpan(text: categoryBounds.labels[i], style: textStyle),
            textDirection: TextDirection.ltr,
          );
          label.layout();
          if (margins.rotateCategoryLabels) {
            canvas.save();
            canvas.translate(screenX + 2, bottom + kAxisLabelGap);
            canvas.rotate(-35 * math.pi / 180);
            label.paint(canvas, Offset(-label.width, 0));
            canvas.restore();
          } else {
            label.paint(
              canvas,
              Offset(screenX - label.width / 2, bottom + kAxisLabelGap),
            );
          }
        }
      }

      final xSubdivisions = graphProps?.xSubdivisions;
      if (xSubdivisions != null && xSubdivisions > 1) {
        final minor = <double>[];
        if (xScale == PlotAxisScale.log) {
          for (final raw in computeMinorTicksLog(
            xTicks.map((tick) => tick.raw).toList(),
            xSubdivisions,
            start: rawMinX,
            end: rawMaxX,
          )) {
            final screen = screenXForRaw(raw);
            if (screen != null && screen >= marginLeft && screen <= right) {
              minor.add(screen);
            }
          }
        } else {
          minor.addAll(
            computeMinorTicks(
              xTicks.map((tick) => tick.screen).toList(),
              xSubdivisions,
              start: marginLeft,
              end: right,
            ),
          );
        }
        for (final screenX in minor) {
          if (showGrid && showMinorGrid) {
            canvas.drawLine(
              Offset(screenX, bottom),
              Offset(screenX, marginTop),
              paintMinorGrid,
            );
          }
          if (showXAxis) {
            canvas.drawLine(
              Offset(screenX, bottom),
              Offset(screenX, bottom + 2.5),
              paintAxis,
            );
          }
        }
      }

      for (final tick in yTicks) {
        final screenY = tick.screen;
        if (showGrid) {
          canvas.drawLine(
            Offset(marginLeft, screenY),
            Offset(right, screenY),
            paintGrid,
          );
        }

        if (showYAxis) {
          canvas.drawLine(
            Offset(marginLeft - 5, screenY),
            Offset(marginLeft, screenY),
            paintAxis,
          );
          final label = TextPainter(
            text: TextSpan(
              text: verticalBars
                  ? valueLabel(tick.raw)
                  : formatTickLabel(tick.raw, graphProps: graphProps),
              style: textStyle,
            ),
            textDirection: TextDirection.ltr,
          );
          label.layout();
          label.paint(
            canvas,
            Offset(
              marginLeft - label.width - kAxisLabelGap,
              screenY - label.height / 2,
            ),
          );
        }
      }

      // Categorical Y axis (Horizontal bars): row 0 sits at the top.
      if (horizontalCategory && categoryBounds != null) {
        for (var i = 0; i < categoryBounds.labels.length; i++) {
          final screenY = screenYForRaw(categoryBounds.centers[i]);
          if (screenY == null || screenY < marginTop || screenY > bottom) {
            continue;
          }
          if (!showYAxis) continue;
          canvas.drawLine(
            Offset(marginLeft - 5, screenY),
            Offset(marginLeft, screenY),
            paintAxis,
          );
          final label = TextPainter(
            text: TextSpan(text: categoryBounds.labels[i], style: textStyle),
            textDirection: TextDirection.ltr,
          );
          label.layout();
          label.paint(
            canvas,
            Offset(
              marginLeft - label.width - kAxisLabelGap,
              screenY - label.height / 2,
            ),
          );
        }
      }

      final ySubdivisions = graphProps?.ySubdivisions;
      if (ySubdivisions != null && ySubdivisions > 1) {
        final minor = <double>[];
        if (yScale == PlotAxisScale.log) {
          for (final raw in computeMinorTicksLog(
            yTicks.map((tick) => tick.raw).toList(),
            ySubdivisions,
            start: rawMinY,
            end: rawMaxY,
          )) {
            final screen = screenYForRaw(raw);
            if (screen != null && screen >= marginTop && screen <= bottom) {
              minor.add(screen);
            }
          }
        } else {
          minor.addAll(
            computeMinorTicks(
              yTicks.map((tick) => tick.screen).toList(),
              ySubdivisions,
              start: marginTop,
              end: bottom,
            ),
          );
        }
        for (final screenY in minor) {
          if (showGrid && showMinorGrid) {
            canvas.drawLine(
              Offset(marginLeft, screenY),
              Offset(right, screenY),
              paintMinorGrid,
            );
          }
          if (showYAxis) {
            canvas.drawLine(
              Offset(marginLeft - 2.5, screenY),
              Offset(marginLeft, screenY),
              paintAxis,
            );
          }
        }
      }

      if (showYAxis) {
        canvas.drawLine(
          Offset(marginLeft, marginTop),
          Offset(marginLeft, bottom),
          paintAxis,
        );
      }
      if (showXAxis) {
        canvas.drawLine(
          Offset(marginLeft, bottom),
          Offset(right, bottom),
          paintAxis,
        );
      }
      if (graphProps?.showBorder ?? false) {
        canvas.drawRect(
          Rect.fromLTWH(marginLeft, marginTop, plotWidth, plotHeight),
          Paint()
            ..color = paintAxis.color
            ..strokeWidth = 1.5
            ..style = PaintingStyle.stroke,
        );
      }

      if (showXAxis && !latexFields.contains('xLabel')) {
        final title = TextPainter(
          text: TextSpan(
            text: graphProps?.xLabel ?? 'X',
            style: TextStyle(
              color: labelColor,
              fontSize: titleSize,
              fontWeight: FontWeight.bold,
            ),
          ),
          textDirection: TextDirection.ltr,
        );
        title.layout();
        title.paint(
          canvas,
          Offset(
            marginLeft + plotWidth / 2 - title.width / 2,
            size.height - marginBottom + margins.xTitleTop,
          ),
        );
      }

      if (showYAxis && !latexFields.contains('yLabel')) {
        final title = TextPainter(
          text: TextSpan(
            text: graphProps?.yLabel ?? 'Y',
            style: TextStyle(
              color: labelColor,
              fontSize: titleSize,
              fontWeight: FontWeight.bold,
            ),
          ),
          textDirection: TextDirection.ltr,
        );
        title.layout();
        canvas.save();
        canvas.translate(
          marginLeft - margins.yTitleFromAxis,
          marginTop + plotHeight / 2 + title.width / 2,
        );
        canvas.rotate(-math.pi / 2);
        title.paint(canvas, Offset.zero);
        canvas.restore();
      }
    }

    drawAxisAndGrid();

    // Axes act as boundaries: curves/markers never paint outside the plot.
    canvas.save();
    canvas.clipRect(
      Rect.fromLTWH(marginLeft, marginTop, plotWidth, plotHeight),
    );

    // Paint back-to-front by Graph child order: the last child is drawn
    // first, so the first child ends up on top. A mixed chart's area fill,
    // bars, lines, error bars, and markers therefore keep their node order.
    final plotBottom = marginTop + plotHeight;
    final fillBaseline = yScale == PlotAxisScale.log
        ? plotBottom
        : (screenYForRaw(0.0) ?? plotBottom).clamp(marginTop, plotBottom);
    final plotRect = Rect.fromLTWH(
      marginLeft,
      marginTop,
      plotWidth,
      plotHeight,
    );
    final barValueScale = barBounds?.orientation == BarOrientation.horizontal
        ? xScale
        : yScale;
    final barSegments = barBounds == null
        ? null
        : _computeBarSegments(bounds: barBounds!, valueScale: barValueScale);
    final plotOrder = paintOrder.isNotEmpty
        ? paintOrder
        : <_PlotSeriesRef>[
            for (var s = 0; s < xSeries.length; s++) _PlotSeriesRef.line(s),
            for (var b = 0; b < barSeries.length; b++) _PlotSeriesRef.bar(b),
          ];
    // XY-only charts keep their existing layering: all area fills sit below
    // every stroke. Mixed Bar/XY charts paint each child in tree order.
    final barFree = barSeries.isEmpty;
    if (barFree) {
      for (final ref in plotOrder.reversed) {
        if (ref.isBar) continue;
        final s = ref.index;
        if (s >= xSeries.length || s >= tableProps.length) continue;
        final props = tableProps[s];
        if (!props.fillArea) continue;
        final xs = xSeries[s];
        final ys = ySeries[s];
        if (xs.isEmpty || ys.isEmpty) continue;
        final seriesId = s < tableIds.length ? tableIds[s] : null;
        final dimmed = selectedSeriesId != null && seriesId != selectedSeriesId;
        _drawAreaFill(
          canvas,
          xs,
          ys,
          props,
          mapToScreen,
          baselineY: fillBaseline,
          dimmed: dimmed,
        );
      }
    }

    var pendingBars = <int>{};
    void flushBars() {
      if (pendingBars.isEmpty || barSegments == null) {
        pendingBars = <int>{};
        return;
      }
      _drawBars(
        canvas,
        screenXForRaw: screenXForRaw,
        screenYForRaw: screenYForRaw,
        valueScale: barValueScale,
        plotRect: plotRect,
        segments: barSegments,
        onlySeries: pendingBars,
      );
      pendingBars = <int>{};
    }

    for (final ref in plotOrder.reversed) {
      if (ref.isBar) {
        pendingBars.add(ref.index);
        continue;
      }
      flushBars();

      final s = ref.index;
      if (s >= xSeries.length) continue;
      final xs = xSeries[s];
      final ys = ySeries[s];
      if (xs.isEmpty || ys.isEmpty) continue;

      final props = s < tableProps.length ? tableProps[s] : null;
      // Selection highlight: with a Table or Function selected, its curve
      // draws prominently; the previewed siblings recede to 45% alpha.
      final seriesId = s < tableIds.length ? tableIds[s] : null;
      final dimmed = selectedSeriesId != null && seriesId != selectedSeriesId;

      if (!barFree && (props?.fillArea ?? false)) {
        _drawAreaFill(
          canvas,
          xs,
          ys,
          props!,
          mapToScreen,
          baselineY: fillBaseline,
          dimmed: dimmed,
        );
      }

      final lineColor = props != null
          ? _parseColor(props.lineColor, const Color(0xFF1F77B4))
          : const Color(0xFF1F77B4);
      final markerColor = props != null
          ? _parseColor(props.markerColor, Colors.black)
          : Colors.black;
      final linePaint = Paint()
        ..color = dimmed ? lineColor.withValues(alpha: 0.45) : lineColor
        ..strokeWidth = props?.lineThickness ?? 2.5
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..isAntiAlias = true;

      final len = math.min(xs.length, ys.length);
      if (props?.lineVisible ?? true) {
        final lineStyle = props?.lineStyle ?? 'Full';
        void drawSegment(List<Offset> segment) {
          _drawStyledPath(canvas, segment, linePaint, lineStyle);
        }

        var segment = <Offset>[];
        for (var i = 0; i < len; i++) {
          final point = mapToScreen(xs[i], ys[i]);
          if (point == null) {
            drawSegment(segment);
            segment = <Offset>[];
          } else {
            segment.add(point);
          }
        }
        drawSegment(segment);
      }

      _drawErrorBars(
        canvas,
        xs,
        ys,
        s < xErrorSeries.length ? xErrorSeries[s] : const <double>[],
        s < yErrorSeries.length ? yErrorSeries[s] : const <double>[],
        props,
        mapToScreen,
        dimmed: dimmed,
      );

      if (props?.markerVisible ?? false) {
        final markerPaint = Paint()
          ..color = dimmed ? markerColor.withValues(alpha: 0.45) : markerColor
          ..style = PaintingStyle.fill
          ..isAntiAlias = true;
        final markerStroke = Paint()
          ..color = dimmed ? markerColor.withValues(alpha: 0.45) : markerColor
          ..strokeWidth = 2
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..isAntiAlias = true;
        final markerRadius = (props?.markerSize ?? 4.0)
            .clamp(1.0, 20.0)
            .toDouble();
        for (var i = 0; i < len; i++) {
          final point = mapToScreen(xs[i], ys[i]);
          if (point != null) {
            _drawMarker(
              canvas,
              point,
              props?.markerType ?? 'Circle',
              markerPaint,
              markerStroke,
              radius: markerRadius,
            );
          }
        }
      }
    }
    flushBars();

    canvas.restore();

    _drawLegend(canvas, size, margins);
  }

  /// Fills each contiguous finite curve segment down to [baselineY],
  /// preserving NaN gaps instead of bridging them.
  void _drawAreaFill(
    Canvas canvas,
    List<double> xs,
    List<double> ys,
    TableProperties props,
    Offset? Function(double x, double y) mapToScreen, {
    required double baselineY,
    required bool dimmed,
  }) {
    final lineColor = _parseColor(props.lineColor, const Color(0xFF1F77B4));
    final fillColor = props.fillColor != null
        ? _parseColor(props.fillColor!, lineColor)
        : lineColor;
    final opacity =
        (props.fillOpacity.clamp(0.05, 1.0)) * (dimmed ? 0.45 : 1.0);
    final paint = Paint()
      ..color = fillColor.withValues(alpha: opacity)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final len = math.min(xs.length, ys.length);
    var segment = <Offset>[];
    void flush() {
      if (segment.isEmpty) return;
      final path = Path()..moveTo(segment.first.dx, baselineY);
      for (final point in segment) {
        path.lineTo(point.dx, point.dy);
      }
      path.lineTo(segment.last.dx, baselineY);
      path.close();
      canvas.drawPath(path, paint);
      segment = <Offset>[];
    }

    for (var i = 0; i < len; i++) {
      final point = mapToScreen(xs[i], ys[i]);
      if (point == null) {
        flush();
      } else {
        segment.add(point);
      }
    }
    flush();
  }

  /// Segment extents in forward series order, so stacking and 100%
  /// normalization are independent of the back-to-front paint order.
  List<List<_BarSegment?>> _computeBarSegments({
    required BarBounds bounds,
    required PlotAxisScale valueScale,
  }) {
    final rowCount = bounds.centers.length;
    final seriesCount = barSeries.length;
    final mode = bounds.mode;
    final logValue = valueScale == PlotAxisScale.log;
    final segments = List.generate(
      seriesCount,
      (_) => List<_BarSegment?>.filled(rowCount, null),
    );

    if (mode == BarGroupMode.grouped) {
      // Log bars start at the axis floor: raw zero is unmappable, so the
      // segment start stays 0 and the painter falls back to the plot edge.
      const start = 0.0;
      for (var s = 0; s < seriesCount; s++) {
        final values = barSeries[s].values;
        for (var i = 0; i < rowCount; i++) {
          final value = i < values.length ? values[i] : double.nan;
          if (!value.isFinite) continue;
          if (logValue && value <= 0) continue;
          segments[s][i] = _BarSegment(start, value, value);
        }
      }
    } else if (mode == BarGroupMode.stacked) {
      // Log stacking also starts at zero; the painter clamps the first
      // segment to the axis floor.
      final positive = List<double>.filled(rowCount, 0.0);
      final negative = List<double>.filled(rowCount, 0.0);
      for (var s = 0; s < seriesCount; s++) {
        final values = barSeries[s].values;
        for (var i = 0; i < rowCount; i++) {
          final value = i < values.length ? values[i] : double.nan;
          if (!value.isFinite) continue;
          if (value >= 0) {
            if (logValue && value <= 0) continue;
            final start = positive[i];
            positive[i] = start + value;
            segments[s][i] = _BarSegment(start, positive[i], value);
          } else {
            if (logValue) continue;
            final start = negative[i];
            negative[i] = start + value;
            segments[s][i] = _BarSegment(start, negative[i], value);
          }
        }
      }
    } else {
      final totals = List<double>.filled(rowCount, 0.0);
      for (final series in barSeries) {
        for (var i = 0; i < rowCount; i++) {
          final value = i < series.values.length
              ? series.values[i]
              : double.nan;
          if (value.isFinite && value > 0) totals[i] += value;
        }
      }
      final cumulative = List<double>.filled(rowCount, 0.0);
      for (var s = 0; s < seriesCount; s++) {
        final values = barSeries[s].values;
        for (var i = 0; i < rowCount; i++) {
          final value = i < values.length ? values[i] : double.nan;
          if (!value.isFinite || value <= 0) continue;
          final total = totals[i];
          if (total <= 0) continue;
          final percentValue = 100.0 * value / total;
          final start = cumulative[i];
          cumulative[i] = start + percentValue;
          segments[s][i] = _BarSegment(start, cumulative[i], percentValue);
        }
      }
    }

    return segments;
  }

  /// Paints Grouped / Stacked / Stacked100 bars for both orientations.
  void _drawBars(
    Canvas canvas, {
    required double? Function(double raw) screenXForRaw,
    required double? Function(double raw) screenYForRaw,
    required PlotAxisScale valueScale,
    required Rect plotRect,
    List<List<_BarSegment?>>? segments,
    Set<int>? onlySeries,
  }) {
    final bounds = barBounds;
    if (bounds == null || barSeries.isEmpty) return;

    final vertical = bounds.orientation == BarOrientation.vertical;
    final mode = bounds.mode;
    final rowCount = bounds.centers.length;
    final seriesCount = barSeries.length;
    final labelColor = _chartLabelColor(graphProps);
    final valueFontSize = (axisTickSize(graphProps) * 0.85).clamp(8.0, 18.0);
    final percent = mode == BarGroupMode.stacked100;
    final barSegments =
        segments ?? _computeBarSegments(bounds: bounds, valueScale: valueScale);

    for (var s = seriesCount - 1; s >= 0; s--) {
      if (onlySeries != null && !onlySeries.contains(s)) continue;
      final series = barSeries[s];
      final dimmed =
          selectedSeriesId != null && series.tableId != selectedSeriesId;
      final color = _parseColor(series.colorHex, const Color(0xFF1F77B4));
      final fillAlpha =
          series.fillOpacity.clamp(0.05, 1.0) * (dimmed ? 0.45 : 1.0);
      final fillPaint = Paint()
        ..color = color.withValues(alpha: fillAlpha)
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      final borderColor = series.borderColorHex != null
          ? _parseColor(series.borderColorHex!, labelColor)
          : labelColor.withValues(alpha: 0.8);
      final borderPaint = Paint()
        ..color = dimmed ? borderColor.withValues(alpha: 0.45) : borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = series.borderWidth
        ..isAntiAlias = true;

      for (var i = 0; i < rowCount; i++) {
        final segment = barSegments[s][i];
        if (segment == null) continue;
        final center = bounds.centers[i];
        if (!center.isFinite) continue;

        var barCenter = center;
        var barSpan = bounds.slotWidth;
        if (mode == BarGroupMode.grouped && seriesCount > 1) {
          final each = bounds.slotWidth / seriesCount;
          barCenter = center - bounds.slotWidth / 2 + each * (s + 0.5);
          barSpan = each;
        }
        final half = barSpan / 2;

        final Rect rect;
        if (vertical) {
          final x1 = screenXForRaw(barCenter - half);
          final x2 = screenXForRaw(barCenter + half);
          var y1 = screenYForRaw(segment.start);
          final y2 = screenYForRaw(segment.end);
          if (x1 == null || x2 == null || y2 == null) continue;
          // Log bars start at the axis floor; raw zero is unmappable.
          if (y1 == null) y1 = plotRect.bottom;
          rect = Rect.fromLTRB(
            math.min(x1, x2),
            math.min(y1, y2),
            math.max(x1, x2),
            math.max(y1, y2),
          );
        } else {
          final y1 = screenYForRaw(barCenter - half);
          final y2 = screenYForRaw(barCenter + half);
          var x1 = screenXForRaw(segment.start);
          final x2 = screenXForRaw(segment.end);
          if (y1 == null || y2 == null || x2 == null) continue;
          if (x1 == null) x1 = plotRect.left;
          rect = Rect.fromLTRB(
            math.min(x1, x2),
            math.min(y1, y2),
            math.max(x1, x2),
            math.max(y1, y2),
          );
        }

        canvas.drawRect(rect, fillPaint);
        if (series.borderWidth > 0) {
          canvas.drawRect(rect, borderPaint);
        }

        if (series.showValues) {
          final label = TextPainter(
            text: TextSpan(
              text: percent
                  ? '${formatTickLabel(segment.labelValue, graphProps: graphProps)}%'
                  : formatTickLabel(segment.labelValue, graphProps: graphProps),
              style: TextStyle(
                color: dimmed ? labelColor.withValues(alpha: 0.45) : labelColor,
                fontSize: valueFontSize,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          if (vertical) {
            final above = segment.end >= segment.start;
            final labelY = above
                ? rect.top - label.height - 3
                : rect.bottom + 3;
            label.paint(
              canvas,
              Offset(rect.center.dx - label.width / 2, labelY),
            );
          } else {
            final positive = segment.end >= segment.start;
            final labelX = positive
                ? rect.right + 4
                : rect.left - label.width - 4;
            label.paint(
              canvas,
              Offset(labelX, rect.center.dy - label.height / 2),
            );
          }
        }

        if (mode == BarGroupMode.grouped &&
            series.showErrors &&
            series.errors.isNotEmpty) {
          final error = i < series.errors.length ? series.errors[i] : 0.0;
          if (error.isFinite && error > 0) {
            final errorColor = series.errorColorHex != null
                ? _parseColor(series.errorColorHex!, color)
                : color;
            final errorPaint = Paint()
              ..color = dimmed ? errorColor.withValues(alpha: 0.45) : errorColor
              ..strokeWidth = 1.5
              ..style = PaintingStyle.stroke
              ..strokeCap = StrokeCap.round
              ..isAntiAlias = true;
            const cap = 3.0;
            if (vertical) {
              final high = screenYForRaw(segment.end + error);
              final low = screenYForRaw(segment.end - error);
              if (high != null && low != null) {
                final x = rect.center.dx;
                canvas.drawLine(Offset(x, high), Offset(x, low), errorPaint);
                canvas.drawLine(
                  Offset(x - cap, high),
                  Offset(x + cap, high),
                  errorPaint,
                );
                canvas.drawLine(
                  Offset(x - cap, low),
                  Offset(x + cap, low),
                  errorPaint,
                );
              }
            } else {
              final left = screenXForRaw(segment.end - error);
              final right = screenXForRaw(segment.end + error);
              if (left != null && right != null) {
                final y = rect.center.dy;
                canvas.drawLine(Offset(left, y), Offset(right, y), errorPaint);
                canvas.drawLine(
                  Offset(left, y - cap),
                  Offset(left, y + cap),
                  errorPaint,
                );
                canvas.drawLine(
                  Offset(right, y - cap),
                  Offset(right, y + cap),
                  errorPaint,
                );
              }
            }
          }
        }
      }
    }
  }

  /// Capped X/Y error bars, drawn above the curve and below markers.
  void _drawErrorBars(
    Canvas canvas,
    List<double> xData,
    List<double> yData,
    List<double> xErr,
    List<double> yErr,
    TableProperties? props,
    Offset? Function(double x, double y) mapToScreen, {
    bool dimmed = false,
  }) {
    if (!(props?.showErrorBars ?? true)) return;
    if (xErr.isEmpty && yErr.isEmpty) return;

    final lineColor = props != null
        ? _parseColor(props.lineColor, const Color(0xFF1F77B4))
        : const Color(0xFF1F77B4);
    final override = props?.errorBarColor;
    final color = override != null
        ? _parseColor(override, lineColor)
        : lineColor;
    final paint = Paint()
      ..color = dimmed ? color.withValues(alpha: 0.45) : color
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    const capHalf = 3.0;

    final len = math.min(xData.length, yData.length);
    for (var i = 0; i < len; i++) {
      final center = mapToScreen(xData[i], yData[i]);
      if (center == null) continue;

      if (i < yErr.length && yErr[i].isFinite && yErr[i] > 0) {
        final top = mapToScreen(xData[i], yData[i] + yErr[i]);
        final bottom = mapToScreen(xData[i], yData[i] - yErr[i]);
        if (top != null && bottom != null) {
          canvas.drawLine(top, bottom, paint);
          canvas.drawLine(
            Offset(top.dx - capHalf, top.dy),
            Offset(top.dx + capHalf, top.dy),
            paint,
          );
          canvas.drawLine(
            Offset(bottom.dx - capHalf, bottom.dy),
            Offset(bottom.dx + capHalf, bottom.dy),
            paint,
          );
        }
      }

      if (i < xErr.length && xErr[i].isFinite && xErr[i] > 0) {
        final left = mapToScreen(xData[i] - xErr[i], yData[i]);
        final right = mapToScreen(xData[i] + xErr[i], yData[i]);
        if (left != null && right != null) {
          canvas.drawLine(left, right, paint);
          canvas.drawLine(
            Offset(left.dx, left.dy - capHalf),
            Offset(left.dx, left.dy + capHalf),
            paint,
          );
          canvas.drawLine(
            Offset(right.dx, right.dy - capHalf),
            Offset(right.dx, right.dy + capHalf),
            paint,
          );
        }
      }
    }
  }

  void _drawStyledPath(
    Canvas canvas,
    List<Offset> points,
    Paint paint,
    String style,
  ) {
    if (points.length < 2) return;
    final normalized = style.toLowerCase();
    if (normalized == 'full' || normalized == 'solid') {
      final path = Path()..moveTo(points.first.dx, points.first.dy);
      for (var i = 1; i < points.length; i++) {
        path.lineTo(points[i].dx, points[i].dy);
      }
      canvas.drawPath(path, paint);
      return;
    }

    final pattern = normalized.contains('dot') && normalized.contains('dash')
        ? const [12.0, 6.0, 2.0, 6.0]
        : normalized.contains('dot')
        ? const [2.0, 6.0]
        : const [12.0, 8.0];

    for (var i = 0; i < points.length - 1; i++) {
      _drawPatternSegment(canvas, points[i], points[i + 1], paint, pattern);
    }
  }

  void _drawPatternSegment(
    Canvas canvas,
    Offset start,
    Offset end,
    Paint paint,
    List<double> pattern,
  ) {
    final delta = end - start;
    final distance = delta.distance;
    if (distance == 0) return;
    final direction = delta / distance;
    var travelled = 0.0;
    var patternIndex = 0;
    var draw = true;

    while (travelled < distance) {
      final length = pattern[patternIndex % pattern.length];
      final next = math.min(travelled + length, distance);
      if (draw) {
        canvas.drawLine(
          start + direction * travelled,
          start + direction * next,
          paint,
        );
      }
      travelled = next;
      patternIndex++;
      draw = !draw;
    }
  }

  void _drawMarker(
    Canvas canvas,
    Offset point,
    String type,
    Paint fill,
    Paint stroke, {
    double radius = 4.0,
  }) {
    final normalized = type.toLowerCase();
    if (normalized == 'none') return;

    if (normalized.contains('square')) {
      canvas.drawRect(
        Rect.fromCenter(center: point, width: radius * 2, height: radius * 2),
        fill,
      );
      return;
    }
    if (normalized == 'cross') {
      canvas.drawLine(
        point.translate(-radius, 0),
        point.translate(radius, 0),
        stroke,
      );
      canvas.drawLine(
        point.translate(0, -radius),
        point.translate(0, radius),
        stroke,
      );
      return;
    }
    if (normalized == 'x') {
      canvas.drawLine(
        point.translate(-radius, -radius),
        point.translate(radius, radius),
        stroke,
      );
      canvas.drawLine(
        point.translate(-radius, radius),
        point.translate(radius, -radius),
        stroke,
      );
      return;
    }
    if (normalized.contains('triangle')) {
      final down = normalized.contains('down');
      final path = Path()
        ..moveTo(point.dx, point.dy + (down ? radius : -radius))
        ..lineTo(point.dx - radius, point.dy + (down ? -radius : radius))
        ..lineTo(point.dx + radius, point.dy + (down ? -radius : radius))
        ..close();
      canvas.drawPath(path, fill);
      return;
    }

    canvas.drawCircle(point, radius, fill);
  }

  void _drawLegend(Canvas canvas, Size size, PlotMargins margins) {
    if (!(graphProps?.showLegend ?? true)) return;

    final entries = <_LegendEntry>[];
    final order = paintOrder.isNotEmpty
        ? paintOrder
        : <_PlotSeriesRef>[
            for (var s = 0; s < tableProps.length; s++) _PlotSeriesRef.line(s),
            for (var b = 0; b < barSeries.length; b++) _PlotSeriesRef.bar(b),
          ];
    for (final ref in order) {
      if (ref.isBar) {
        if (ref.index >= barSeries.length) continue;
        final bar = barSeries[ref.index];
        if (!bar.values.any((value) => value.isFinite)) continue;
        final color = _parseColor(bar.colorHex, const Color(0xFF1F77B4));
        entries.add(
          _LegendEntry(
            name: bar.name,
            lineColor: color,
            markerColor: color,
            lineStyle: 'Full',
            markerType: 'None',
            showLine: false,
            showMarker: false,
            isBar: true,
            barOpacity: bar.fillOpacity,
            barBorderColor: bar.borderColorHex != null
                ? _parseColor(bar.borderColorHex!, color)
                : color,
            barBorderWidth: bar.borderWidth,
          ),
        );
        continue;
      }

      final i = ref.index;
      if (i >= tableProps.length) continue;
      if (!_legendSeriesVisible(i, xSeries, tableProps[i])) continue;
      final props = tableProps[i];
      entries.add(
        _LegendEntry(
          name: _legendSeriesName(i, props, tableNames, tableIds, latexFields),
          lineColor: _parseColor(props.lineColor, const Color(0xFF1F77B4)),
          markerColor: _parseColor(props.markerColor, Colors.black),
          lineStyle: props.lineStyle,
          markerType: props.markerType,
          showLine: props.lineVisible,
          showMarker: props.markerVisible,
          isArea: props.fillArea,
          areaColor: props.fillColor != null
              ? _parseColor(
                  props.fillColor!,
                  _parseColor(props.lineColor, const Color(0xFF1F77B4)),
                )
              : _parseColor(props.lineColor, const Color(0xFF1F77B4)),
          areaOpacity: props.fillOpacity,
        ),
      );
    }
    if (entries.isEmpty) return;

    final fontSize = _legendFontSize(graphProps);
    final bold = graphProps?.legendBold ?? false;
    final layout = _legendLayout(
      [for (final e in entries) e.name],
      fontSize,
      bold: bold,
    );
    final padding = layout.padding;
    final rowHeight = layout.rowHeight;
    final swatchWidth = layout.swatchWidth;
    final legendWidth = layout.boxWidth;
    final legendHeight = layout.boxHeight;

    final position = (graphProps?.legendPosition ?? 'Top Right')
        .trim()
        .toLowerCase();
    final outside = position.contains('outside');
    // Inside legends keep a breathing gap from the plot spines: 12px
    // horizontally (matching the left margin), 8px from the top spine.
    const horizontalInset = 12.0;
    const topInset = 8.0;
    final double left;
    final double top;
    if (outside) {
      // Painted in the right margin strip reserved by `legendReservedRight`.
      left = size.width - padding - legendWidth;
      top = margins.top;
    } else {
      left = position.contains('left')
          ? margins.left + horizontalInset
          : size.width - margins.right - legendWidth - horizontalInset;
      top = position.contains('bottom')
          ? size.height - margins.bottom - horizontalInset - legendHeight
          : margins.top + topInset;
    }
    final rect = Rect.fromLTWH(left, top, legendWidth, legendHeight);

    // Background fill: theme panel by default. Opacity 0 (or an alpha-zero
    // override such as #00000000) skips the fill so curves show through.
    final opacity = (graphProps?.legendOpacity ?? 0.9).clamp(0.0, 1.0);
    final bgOverride = graphProps?.legendBackgroundColor;
    final bgColor = bgOverride != null
        ? _parseColor(bgOverride, PrimeTheme.panelBackground)
        : PrimeTheme.panelBackground;
    final fillAlpha = opacity * bgColor.a;
    if (fillAlpha > 0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(6)),
        Paint()..color = bgColor.withValues(alpha: fillAlpha),
      );
    }

    if (graphProps?.legendShowBorder ?? true) {
      final borderOverride = graphProps?.legendBorderColor;
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(6)),
        Paint()
          ..color = borderOverride != null
              ? _parseColor(borderOverride, PrimeTheme.borderSide)
              : PrimeTheme.borderSide
          ..style = PaintingStyle.stroke,
      );
    }

    // Text contrasts with whatever is actually behind it: the panel/override
    // color when the fill is visible, the chart page when it is not.
    final Color textColor;
    if (fillAlpha > 0) {
      textColor = bgOverride != null
          ? (bgColor.computeLuminance() > 0.5
                ? const Color(0xFF000000)
                : const Color(0xFFFFFFFF))
          : PrimeTheme.textPrimary;
    } else {
      textColor = _chartLabelColor(graphProps);
    }
    final textStyle = TextStyle(
      color: textColor,
      fontSize: fontSize,
      fontWeight: bold ? FontWeight.bold : FontWeight.normal,
    );

    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      final y = top + padding + rowHeight * i + rowHeight / 2;
      final swatchHeight = math.max(6.0, fontSize * 0.62);
      if (entry.isArea) {
        canvas.drawRect(
          Rect.fromLTWH(
            left + padding,
            y - swatchHeight / 2,
            swatchWidth,
            swatchHeight,
          ),
          Paint()
            ..color = entry.areaColor.withValues(
              alpha: entry.areaOpacity.clamp(0.05, 1.0),
            )
            ..isAntiAlias = true,
        );
      }
      if (entry.isBar) {
        final barRect = Rect.fromLTWH(
          left + padding,
          y - swatchHeight / 2,
          swatchWidth,
          swatchHeight,
        );
        canvas.drawRect(
          barRect,
          Paint()
            ..color = entry.lineColor.withValues(
              alpha: entry.barOpacity.clamp(0.05, 1.0),
            )
            ..isAntiAlias = true,
        );
        if (entry.barBorderWidth > 0) {
          canvas.drawRect(
            barRect,
            Paint()
              ..color = entry.barBorderColor
              ..style = PaintingStyle.stroke
              ..strokeWidth = entry.barBorderWidth
              ..isAntiAlias = true,
          );
        }
        final barText = TextPainter(
          text: TextSpan(text: entry.name, style: textStyle),
          textDirection: TextDirection.ltr,
        )..layout();
        barText.paint(
          canvas,
          Offset(left + padding * 2 + swatchWidth, y - barText.height / 2),
        );
        continue;
      }
      final linePaint = Paint()
        ..color = entry.lineColor
        ..strokeWidth = math.max(1.5, fontSize * 0.18)
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..isAntiAlias = true;
      if (entry.showLine) {
        _drawStyledPath(
          canvas,
          [Offset(left + padding, y), Offset(left + padding + swatchWidth, y)],
          linePaint,
          entry.lineStyle,
        );
      }
      if (entry.showMarker) {
        final markerPaint = Paint()
          ..color = entry.markerColor
          ..style = PaintingStyle.fill
          ..isAntiAlias = true;
        final markerStroke = Paint()
          ..color = entry.markerColor
          ..strokeWidth = 2
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..isAntiAlias = true;
        _drawMarker(
          canvas,
          Offset(left + padding + swatchWidth / 2, y),
          entry.markerType,
          markerPaint,
          markerStroke,
        );
      }
      final text = TextPainter(
        text: TextSpan(text: entry.name, style: textStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(
        canvas,
        Offset(left + padding * 2 + swatchWidth, y - text.height / 2),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MultiSeriesPlotPainter oldDelegate) {
    if (graphProps != oldDelegate.graphProps) return true;
    if (formatKey != oldDelegate.formatKey) return true;
    if (transparentBackground != oldDelegate.transparentBackground) {
      return true;
    }
    if (selectedSeriesId != oldDelegate.selectedSeriesId) return true;
    if (tableProps.length != oldDelegate.tableProps.length) return true;
    if (tableNames.length != oldDelegate.tableNames.length) return true;
    for (var i = 0; i < tableProps.length; i++) {
      if (tableProps[i] != oldDelegate.tableProps[i]) return true;
    }
    for (var i = 0; i < tableNames.length; i++) {
      if (tableNames[i] != oldDelegate.tableNames[i]) return true;
    }
    if (xSeries.length != oldDelegate.xSeries.length) return true;
    for (var s = 0; s < xSeries.length; s++) {
      final xs = xSeries[s];
      final ys = ySeries[s];
      final oxs = oldDelegate.xSeries[s];
      final oys = oldDelegate.ySeries[s];
      if (xs.length != oxs.length || ys.length != oys.length) return true;
      for (var i = 0; i < xs.length; i++) {
        if (xs[i] != oxs[i] || ys[i] != oys[i]) return true;
      }
    }
    if (xErrorSeries.length != oldDelegate.xErrorSeries.length) return true;
    if (yErrorSeries.length != oldDelegate.yErrorSeries.length) return true;
    for (var s = 0; s < xErrorSeries.length; s++) {
      final xs = xErrorSeries[s];
      final ys = yErrorSeries[s];
      final oxs = oldDelegate.xErrorSeries[s];
      final oys = oldDelegate.yErrorSeries[s];
      if (xs.length != oxs.length || ys.length != oys.length) return true;
      for (var i = 0; i < xs.length; i++) {
        if (xs[i] != oxs[i] || ys[i] != oys[i]) return true;
      }
    }
    if (latexFields.length != oldDelegate.latexFields.length) return true;
    if (!latexFields.containsAll(oldDelegate.latexFields)) return true;
    if (tableIds.length != oldDelegate.tableIds.length) return true;
    for (var i = 0; i < tableIds.length; i++) {
      if (tableIds[i] != oldDelegate.tableIds[i]) return true;
    }
    final bars = barBounds;
    final oldBars = oldDelegate.barBounds;
    if ((bars == null) != (oldBars == null)) return true;
    if (bars != null && oldBars != null) {
      if (bars.orientation != oldBars.orientation ||
          bars.mode != oldBars.mode ||
          bars.categoryMin != oldBars.categoryMin ||
          bars.categoryMax != oldBars.categoryMax ||
          bars.valueMin != oldBars.valueMin ||
          bars.valueMax != oldBars.valueMax ||
          bars.slotWidth != oldBars.slotWidth ||
          !listEquals(bars.labels, oldBars.labels) ||
          !listEquals(bars.centers, oldBars.centers)) {
        return true;
      }
    }
    if (barSeries.length != oldDelegate.barSeries.length) return true;
    for (var i = 0; i < barSeries.length; i++) {
      final bar = barSeries[i];
      final old = oldDelegate.barSeries[i];
      if (bar.name != old.name ||
          bar.tableId != old.tableId ||
          bar.colorHex != old.colorHex ||
          bar.borderColorHex != old.borderColorHex ||
          bar.borderWidth != old.borderWidth ||
          bar.fillOpacity != old.fillOpacity ||
          bar.showValues != old.showValues ||
          bar.showErrors != old.showErrors ||
          bar.errorColorHex != old.errorColorHex ||
          !listEquals(bar.values, old.values) ||
          !listEquals(bar.errors, old.errors)) {
        return true;
      }
    }
    if (paintOrder.length != oldDelegate.paintOrder.length) return true;
    for (var i = 0; i < paintOrder.length; i++) {
      final ref = paintOrder[i];
      final old = oldDelegate.paintOrder[i];
      if (ref.index != old.index || ref.isBar != old.isBar) return true;
    }
    return false;
  }
}

/// Pie/Donut painter: annular slice paths (true transparent hole), optional
/// separators, five label modes, category legend, and hover pop-out.
class _PiePlotPainter extends CustomPainter {
  final List<PieSlice> slices;
  final GraphProperties? graphProps;
  final bool transparentBackground;
  final String formatKey;
  final double legendReservedRight;
  final int? hoveredSliceIndex;

  const _PiePlotPainter({
    required this.slices,
    required this.graphProps,
    required this.transparentBackground,
    required this.formatKey,
    required this.legendReservedRight,
    required this.hoveredSliceIndex,
  });

  double get _total => slices.fold(
    0.0,
    (sum, slice) =>
        sum + (slice.value.isFinite && slice.value > 0 ? slice.value : 0.0),
  );

  static const double _popOut = 6.0;

  Offset _sliceOffset(PieChartGeometry geometry, int index) {
    if (hoveredSliceIndex != index) return Offset.zero;
    final mid = geometry.midAngle(index);
    return Offset(math.cos(mid), math.sin(mid)) * _popOut;
  }

  Path _slicePath(PieChartGeometry geometry, int index) {
    final offset = _sliceOffset(geometry, index);
    final center = geometry.center + offset;
    final outerRect = Rect.fromCircle(
      center: center,
      radius: geometry.outerRadius,
    );
    final innerRadius = geometry.innerRadius;

    // A single 100% slice has no meaningful arc endpoints; use two ovals
    // with even-odd fill so the donut hole stays a true hole.
    if (slices.length == 1) {
      final path = Path()..fillType = PathFillType.evenOdd;
      path.addOval(outerRect);
      if (innerRadius > 0) {
        path.addOval(Rect.fromCircle(center: center, radius: innerRadius));
      }
      return path;
    }

    var start = geometry.startAngle;
    for (var i = 0; i < index; i++) {
      start += geometry.sweeps[i];
    }
    final sweep = geometry.sweeps[index];
    final end = start + sweep;
    Offset pointAt(double radius, double angle) =>
        center + Offset(math.cos(angle) * radius, math.sin(angle) * radius);

    final path = Path();
    if (innerRadius > 0) {
      final innerStart = pointAt(innerRadius, start);
      path.moveTo(innerStart.dx, innerStart.dy);
    } else {
      path.moveTo(center.dx, center.dy);
    }
    path.arcTo(outerRect, start, sweep, false);
    if (innerRadius > 0) {
      final innerEnd = pointAt(innerRadius, end);
      path.lineTo(innerEnd.dx, innerEnd.dy);
      path.arcTo(
        Rect.fromCircle(center: center, radius: innerRadius),
        end,
        -sweep,
        false,
      );
    }
    path.close();
    return path;
  }

  Color _sliceTextColor(Color fill) {
    final override = graphProps?.labelColor;
    final fallback = fill.computeLuminance() > 0.5
        ? const Color(0xFF111111)
        : const Color(0xFFFFFFFF);
    if (override != null) return _parseColor(override, fallback);
    return fallback;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (!transparentBackground) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()..color = _chartBackground(graphProps),
      );
    }
    if (slices.isEmpty) return;

    final geometry = PieChartGeometry.resolve(
      size: size,
      slices: slices,
      graphProps: graphProps,
      legendReservedRight: legendReservedRight,
    );
    if (geometry == null) return;

    final showOutline = graphProps?.pieShowOutline ?? true;
    final chartBg = _chartBackground(graphProps);
    final outlineColor = transparentBackground
        ? (chartBg.computeLuminance() > 0.5
              ? const Color(0xFF1A1A1A)
              : const Color(0xFFFFFFFF))
        : chartBg;
    final outlinePaint = Paint()
      ..color = outlineColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..isAntiAlias = true;

    // Paint the hovered slice last so its pop-out overlaps neighbours.
    final order = <int>[
      for (var i = 0; i < slices.length; i++)
        if (i != hoveredSliceIndex) i,
      if (hoveredSliceIndex != null &&
          hoveredSliceIndex! >= 0 &&
          hoveredSliceIndex! < slices.length)
        hoveredSliceIndex!,
    ];
    for (final index in order) {
      final slice = slices[index];
      final color = _parseColor(
        slice.colorHex,
        _parseColor(
          _fallbackPiePalette[index % _fallbackPiePalette.length],
          const Color(0xFF1F77B4),
        ),
      );
      final path = _slicePath(geometry, index);
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..isAntiAlias = true,
      );
      if (showOutline) canvas.drawPath(path, outlinePaint);
    }

    _drawSliceLabels(canvas, size, geometry);
    _drawPieLegend(canvas, size);
  }

  void _drawSliceLabels(Canvas canvas, Size size, PieChartGeometry geometry) {
    final mode = pieLabelMode(graphProps);
    if (mode == 'None') return;
    if (pieUsesOutsideLabels(graphProps)) {
      _drawOutsideSliceLabels(canvas, size, geometry);
      return;
    }

    final total = _total;
    final fontSize = pieLabelSize(graphProps);
    for (var i = 0; i < slices.length; i++) {
      final sweep = geometry.sweeps[i];
      // Narrow slices cannot fit legible text; leave them unlabeled inside.
      if (sweep < 0.30) continue;
      final text = pieSliceLabelText(slices[i], total, graphProps);
      if (text.isEmpty) continue;

      final fill = _parseColor(
        slices[i].colorHex,
        _parseColor(
          _fallbackPiePalette[i % _fallbackPiePalette.length],
          const Color(0xFF1F77B4),
        ),
      );
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: _sliceTextColor(fill),
            fontSize: fontSize,
            fontWeight: FontWeight.w600,
          ),
        ),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
      )..layout();
      final midRadius = (geometry.outerRadius + geometry.innerRadius) / 2;
      final chord =
          2 * midRadius * math.sin(math.min(sweep, math.pi) / 2) * 0.82;
      if (painter.width > chord || painter.height > midRadius * 1.5) continue;

      final mid = geometry.midAngle(i);
      final offset =
          _sliceOffset(geometry, i) +
          Offset(math.cos(mid), math.sin(mid)) * midRadius;
      final center = geometry.center + offset;
      painter.paint(
        canvas,
        Offset(center.dx - painter.width / 2, center.dy - painter.height / 2),
      );
    }
  }

  void _drawOutsideSliceLabels(
    Canvas canvas,
    Size size,
    PieChartGeometry geometry,
  ) {
    final total = _total;
    final fontSize = pieLabelSize(graphProps);
    final labelColor = _chartLabelColor(graphProps);
    final style = TextStyle(
      color: labelColor,
      fontSize: fontSize,
      fontWeight: FontWeight.w500,
    );
    final linePaint = Paint()
      ..color = labelColor.withValues(alpha: 0.75)
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    final right = <_PieOutsideLabel>[];
    final left = <_PieOutsideLabel>[];
    for (var i = 0; i < slices.length; i++) {
      final text = pieSliceLabelText(slices[i], total, graphProps);
      if (text.isEmpty) continue;
      final mid = geometry.midAngle(i);
      final cos = math.cos(mid);
      final sin = math.sin(mid);
      final sideRight = cos >= 0;
      final endX =
          geometry.center.dx +
          (sideRight ? 1 : -1) * (geometry.outerRadius + 28);
      final availableWidth = sideRight
          ? size.width - 8 - (endX + 5)
          : (endX - 5) - 8;
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: math.max(24.0, availableWidth));
      final item = _PieOutsideLabel(
        painter: painter,
        sideRight: sideRight,
        anchor:
            geometry.center +
            Offset(cos * geometry.outerRadius, sin * geometry.outerRadius),
        desiredY: geometry.center.dy + sin * geometry.outerRadius,
      );
      (item.sideRight ? right : left).add(item);
    }

    void layout(List<_PieOutsideLabel> items) {
      if (items.isEmpty) return;
      items.sort((a, b) => a.desiredY.compareTo(b.desiredY));
      const topLimit = 8.0;
      final bottomLimit = size.height - 8.0;
      var nextTop = bottomLimit;
      for (var i = items.length - 1; i >= 0; i--) {
        final half = items[i].painter.height / 2;
        items[i].y = math.min(items[i].desiredY, nextTop - half);
        nextTop = items[i].y - half - 2.0;
      }
      final topOverflow =
          topLimit - (items.first.y - items.first.painter.height / 2);
      if (topOverflow > 0) {
        for (final item in items) {
          item.y += topOverflow;
        }
      }
    }

    layout(right);
    layout(left);

    void drawSide(List<_PieOutsideLabel> items) {
      for (final item in items) {
        final direction = item.sideRight ? 1.0 : -1.0;
        final elbowX =
            geometry.center.dx + direction * (geometry.outerRadius + 18);
        final endX =
            geometry.center.dx + direction * (geometry.outerRadius + 28);
        canvas.drawLine(item.anchor, Offset(elbowX, item.y), linePaint);
        canvas.drawLine(
          Offset(elbowX, item.y),
          Offset(endX, item.y),
          linePaint,
        );
        final textX = item.sideRight ? endX + 5 : endX - 5 - item.painter.width;
        item.painter.paint(
          canvas,
          Offset(textX, item.y - item.painter.height / 2),
        );
      }
    }

    drawSide(right);
    drawSide(left);
  }

  void _drawPieLegend(Canvas canvas, Size size) {
    if (!(graphProps?.showLegend ?? true) || slices.isEmpty) return;

    final names = [for (final slice in slices) slice.label];
    final fontSize = _legendFontSize(graphProps);
    final bold = graphProps?.legendBold ?? false;
    final layout = _legendLayout(names, fontSize, bold: bold);
    final padding = layout.padding;
    final rowHeight = layout.rowHeight;
    final swatchWidth = layout.swatchWidth;
    final legendWidth = layout.boxWidth;
    final legendHeight = layout.boxHeight;

    final position = (graphProps?.legendPosition ?? 'Top Right')
        .trim()
        .toLowerCase();
    final outside = position.contains('outside');
    const inset = 12.0;
    final double left;
    final double top;
    if (outside) {
      left = size.width - padding - legendWidth;
      top = 16.0;
    } else {
      left = position.contains('left')
          ? inset
          : size.width - legendWidth - inset;
      top = position.contains('bottom')
          ? size.height - legendHeight - inset
          : 8.0;
    }
    final rect = Rect.fromLTWH(left, top, legendWidth, legendHeight);

    final opacity = (graphProps?.legendOpacity ?? 0.9).clamp(0.0, 1.0);
    final bgOverride = graphProps?.legendBackgroundColor;
    final bgColor = bgOverride != null
        ? _parseColor(bgOverride, PrimeTheme.panelBackground)
        : PrimeTheme.panelBackground;
    final fillAlpha = opacity * bgColor.a;
    if (fillAlpha > 0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(6)),
        Paint()..color = bgColor.withValues(alpha: fillAlpha),
      );
    }
    if (graphProps?.legendShowBorder ?? true) {
      final borderOverride = graphProps?.legendBorderColor;
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(6)),
        Paint()
          ..color = borderOverride != null
              ? _parseColor(borderOverride, PrimeTheme.borderSide)
              : PrimeTheme.borderSide
          ..style = PaintingStyle.stroke,
      );
    }

    final textColor = fillAlpha > 0
        ? (bgOverride != null
              ? (bgColor.computeLuminance() > 0.5
                    ? const Color(0xFF000000)
                    : const Color(0xFFFFFFFF))
              : PrimeTheme.textPrimary)
        : _chartLabelColor(graphProps);
    final textStyle = TextStyle(
      color: textColor,
      fontSize: fontSize,
      fontWeight: bold ? FontWeight.bold : FontWeight.normal,
    );

    for (var i = 0; i < slices.length; i++) {
      final y = top + padding + rowHeight * i + rowHeight / 2;
      final color = _parseColor(
        slices[i].colorHex,
        _parseColor(
          _fallbackPiePalette[i % _fallbackPiePalette.length],
          const Color(0xFF1F77B4),
        ),
      );
      canvas.drawCircle(
        Offset(left + padding + swatchWidth / 2, y),
        math.max(3.5, fontSize * 0.42),
        Paint()
          ..color = color
          ..isAntiAlias = true,
      );
      final text = TextPainter(
        text: TextSpan(text: slices[i].label, style: textStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(
        canvas,
        Offset(left + padding * 2 + swatchWidth, y - text.height / 2),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PiePlotPainter oldDelegate) {
    if (graphProps != oldDelegate.graphProps) return true;
    if (formatKey != oldDelegate.formatKey) return true;
    if (transparentBackground != oldDelegate.transparentBackground) {
      return true;
    }
    if (legendReservedRight != oldDelegate.legendReservedRight) return true;
    if (hoveredSliceIndex != oldDelegate.hoveredSliceIndex) return true;
    if (slices.length != oldDelegate.slices.length) return true;
    for (var i = 0; i < slices.length; i++) {
      final slice = slices[i];
      final old = oldDelegate.slices[i];
      if (slice.label != old.label ||
          slice.value != old.value ||
          slice.colorHex != old.colorHex) {
        return true;
      }
    }
    return false;
  }
}

class _PieOutsideLabel {
  final TextPainter painter;
  final bool sideRight;
  final Offset anchor;
  final double desiredY;
  double y = 0.0;

  _PieOutsideLabel({
    required this.painter,
    required this.sideRight,
    required this.anchor,
    required this.desiredY,
  });
}

/// Live per-series extents (top-right overlay, toggled by σ / S).
/// Recomputed from Rust on every canvas rebuild, so it tracks edits.
class _StatsPanel extends StatelessWidget {
  final String? graphId;
  const _StatsPanel({required this.graphId});

  static String _fmt(double v) {
    if (!v.isFinite) return '-';
    final a = v.abs();
    if (a != 0 && (a >= 100000 || a < 0.001)) {
      return groupDotted(v.toStringAsExponential(1));
    }
    return formatNumber(v);
  }

  @override
  Widget build(BuildContext context) {
    List<SeriesStatistics> entries = const [];
    if (graphId != null) {
      try {
        entries = getGraphStatistics(graphId: graphId!);
      } catch (_) {
        entries = const [];
      }
    }
    return IgnorePointer(
      child: Container(
        width: 216,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: PrimeTheme.panelBackground.withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: PrimeTheme.borderSide),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'SERIES STATISTICS',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.6,
                color: PrimeTheme.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            if (entries.isEmpty)
              Text(
                'No plottable series.',
                style: TextStyle(fontSize: 11, color: PrimeTheme.textSecondary),
              ),
            for (final e in entries) ...[
              Text(
                e.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: PrimeTheme.textPrimary,
                ),
              ),
              Text(
                'X [${_fmt(e.minX)}, ${_fmt(e.maxX)}]  '
                'Y [${_fmt(e.minY)}, ${_fmt(e.maxY)}]  n=${e.nPoints}',
                style: TextStyle(
                  fontSize: 10.5,
                  fontFamily: 'monospace',
                  color: PrimeTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 4),
            ],
          ],
        ),
      ),
    );
  }
}

class _LegendEntry {
  final String name;
  final Color lineColor;
  final Color markerColor;
  final String lineStyle;
  final String markerType;
  final bool showLine;
  final bool showMarker;

  /// Area-filled Table/Function: swatch gets a shaded rectangle behind the
  /// line/marker.
  final bool isArea;
  final Color areaColor;
  final double areaOpacity;

  /// Bar series: swatch is a filled rectangle instead of a line/marker.
  final bool isBar;
  final double barOpacity;
  final Color barBorderColor;
  final double barBorderWidth;

  const _LegendEntry({
    required this.name,
    required this.lineColor,
    required this.markerColor,
    required this.lineStyle,
    required this.markerType,
    required this.showLine,
    required this.showMarker,
    this.isArea = false,
    this.areaColor = const Color(0xFF1F77B4),
    this.areaOpacity = 0.25,
    this.isBar = false,
    this.barOpacity = 0.8,
    this.barBorderColor = const Color(0xFF000000),
    this.barBorderWidth = 0.0,
  });
}
