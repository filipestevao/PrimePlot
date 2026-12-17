// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

import '../src/rust/api/properties.dart';

/// Canonical chart family: `"XY"`, `"Bar"`, or `"Pie"`.
String normalizedChartType(String? raw) {
  switch ((raw ?? 'XY').trim().toLowerCase().replaceAll('_', ' ')) {
    case 'bar':
    case 'bar chart':
      return 'Bar';
    case 'pie':
    case 'pie chart':
    case 'donut':
      return 'Pie';
    default:
      return 'XY';
  }
}

/// Canonical bar orientation: `"Vertical"` (default) or `"Horizontal"`.
String normalizedBarOrientation(String? raw) =>
    (raw ?? '').trim().toLowerCase() == 'horizontal'
    ? 'Horizontal'
    : 'Vertical';

/// Canonical bar grouping: `"Grouped"` (default), `"Stacked"`, or
/// `"Stacked100"`.
String normalizedBarMode(String? raw) {
  final value = (raw ?? '').trim().toLowerCase().replaceAll('_', ' ');
  if (value == 'stacked100' ||
      value == 'stacked 100' ||
      value == '100% stacked' ||
      value == '100%') {
    return 'Stacked100';
  }
  if (value == 'stacked') return 'Stacked';
  return 'Grouped';
}

/// Canonical Pie label mode used by the inspector dropdown.
String normalizedPieLabelMode(String? raw) {
  final value = (raw ?? '')
      .trim()
      .toLowerCase()
      .replaceAll('_', ' ')
      .replaceAll('-', ' ');
  if (value == 'none' || value == 'no labels' || value == 'off') {
    return 'None';
  }
  if (value == 'percent' || value == 'percentage') return 'Percent';
  if (value == 'value' || value == 'values') return 'Value';
  if (value == 'label' || value == 'category') return 'Label';
  return 'Label + Percent';
}

/// Effective Cartesian series type: `Auto` follows the parent graph (`Bar`
/// when `chartType == "Bar"`, otherwise Line).
String effectiveSeriesType(TableProperties props, GraphProperties? graphProps) {
  final raw = props.seriesType.trim().toLowerCase();
  if (raw == 'bar') return 'Bar';
  if (raw == 'line' || raw == 'xy' || raw == 'area') return 'Line';
  return normalizedChartType(graphProps?.chartType) == 'Bar' ? 'Bar' : 'Line';
}

extension GraphPropertiesExt on GraphProperties {
  GraphProperties copyWith({
    double? Function()? xMin,
    double? Function()? xMax,
    double? Function()? yMin,
    double? Function()? yMax,
    bool? xVisible,
    bool? yVisible,
    String? xScale,
    String? yScale,
    String? xLabel,
    String? yLabel,
    double? Function()? aspectRatio,
    bool? showGrid,
    bool? showLegend,
    String? legendPosition,
    double? titleFontSize,
    double? tickFontSize,
    double? titlePadding,
    double? titlePaddingY,
    bool? showBorder,
    String? Function()? gridColor,
    String? Function()? axisColor,
    String? Function()? backgroundColor,
    String? Function()? labelColor,
    bool? xLabelLatex,
    bool? yLabelLatex,
    int? Function()? xDivisions,
    int? Function()? yDivisions,
    int? Function()? xSubdivisions,
    int? Function()? ySubdivisions,
    bool? showMinorGrid,
    String? numberNotation,
    int? scientificThreshold,
    double? legendFontSize,
    double? legendOpacity,
    bool? legendShowBorder,
    String? Function()? legendBorderColor,
    String? Function()? legendBackgroundColor,
    bool? legendBold,
    String? chartType,
    String? barOrientation,
    String? barMode,
    double? barWidth,
    double? barBorderWidth,
    bool? barShowValues,
    double? pieDonutRatio,
    double? pieStartAngle,
    String? pieLabelMode,
    bool? pieShowOutline,
    String? piePalette,
  }) {
    return GraphProperties(
      xMin: xMin != null ? xMin() : this.xMin,
      xMax: xMax != null ? xMax() : this.xMax,
      yMin: yMin != null ? yMin() : this.yMin,
      yMax: yMax != null ? yMax() : this.yMax,
      xVisible: xVisible ?? this.xVisible,
      yVisible: yVisible ?? this.yVisible,
      xScale: xScale ?? this.xScale,
      yScale: yScale ?? this.yScale,
      xLabel: xLabel ?? this.xLabel,
      yLabel: yLabel ?? this.yLabel,
      aspectRatio: aspectRatio != null ? aspectRatio() : this.aspectRatio,
      showGrid: showGrid ?? this.showGrid,
      showLegend: showLegend ?? this.showLegend,
      legendPosition: legendPosition ?? this.legendPosition,
      titleFontSize: titleFontSize ?? this.titleFontSize,
      tickFontSize: tickFontSize ?? this.tickFontSize,
      titlePadding: titlePadding ?? this.titlePadding,
      titlePaddingY: titlePaddingY ?? this.titlePaddingY,
      showBorder: showBorder ?? this.showBorder,
      gridColor: gridColor != null ? gridColor() : this.gridColor,
      axisColor: axisColor != null ? axisColor() : this.axisColor,
      backgroundColor: backgroundColor != null
          ? backgroundColor()
          : this.backgroundColor,
      labelColor: labelColor != null ? labelColor() : this.labelColor,
      xLabelLatex: xLabelLatex ?? this.xLabelLatex,
      yLabelLatex: yLabelLatex ?? this.yLabelLatex,
      xDivisions: xDivisions != null ? xDivisions() : this.xDivisions,
      yDivisions: yDivisions != null ? yDivisions() : this.yDivisions,
      xSubdivisions: xSubdivisions != null
          ? xSubdivisions()
          : this.xSubdivisions,
      ySubdivisions: ySubdivisions != null
          ? ySubdivisions()
          : this.ySubdivisions,
      showMinorGrid: showMinorGrid ?? this.showMinorGrid,
      numberNotation: numberNotation ?? this.numberNotation,
      scientificThreshold: scientificThreshold ?? this.scientificThreshold,
      legendFontSize: legendFontSize ?? this.legendFontSize,
      legendOpacity: legendOpacity ?? this.legendOpacity,
      legendShowBorder: legendShowBorder ?? this.legendShowBorder,
      legendBorderColor: legendBorderColor != null
          ? legendBorderColor()
          : this.legendBorderColor,
      legendBackgroundColor: legendBackgroundColor != null
          ? legendBackgroundColor()
          : this.legendBackgroundColor,
      legendBold: legendBold ?? this.legendBold,
      chartType: chartType ?? this.chartType,
      barOrientation: barOrientation ?? this.barOrientation,
      barMode: barMode ?? this.barMode,
      barWidth: barWidth ?? this.barWidth,
      barBorderWidth: barBorderWidth ?? this.barBorderWidth,
      barShowValues: barShowValues ?? this.barShowValues,
      pieDonutRatio: pieDonutRatio ?? this.pieDonutRatio,
      pieStartAngle: pieStartAngle ?? this.pieStartAngle,
      pieLabelMode: pieLabelMode ?? this.pieLabelMode,
      pieShowOutline: pieShowOutline ?? this.pieShowOutline,
      piePalette: piePalette ?? this.piePalette,
    );
  }
}

extension TablePropertiesExt on TableProperties {
  TableProperties copyWith({
    String? legendDisplayName,
    String? lineStyle,
    double? lineThickness,
    bool? lineVisible,
    String? markerType,
    bool? markerVisible,
    String? lineColor,
    String? markerColor,
    double? markerSize,
    bool? legendLatex,
    bool? showErrorBars,
    String? Function()? errorBarColor,
    String? seriesType,
    String? Function()? barBorderColor,
    double? barFillOpacity,
    bool? fillArea,
    double? fillOpacity,
    String? Function()? fillColor,
    List<String>? sliceColors,
    List<ErrorColumnBinding>? errorBindings,
    List<SeriesColorOverride>? ySeriesColors,
  }) {
    return TableProperties(
      legendDisplayName: legendDisplayName ?? this.legendDisplayName,
      lineStyle: lineStyle ?? this.lineStyle,
      lineThickness: lineThickness ?? this.lineThickness,
      lineVisible: lineVisible ?? this.lineVisible,
      markerType: markerType ?? this.markerType,
      markerVisible: markerVisible ?? this.markerVisible,
      lineColor: lineColor ?? this.lineColor,
      markerColor: markerColor ?? this.markerColor,
      markerSize: markerSize ?? this.markerSize,
      legendLatex: legendLatex ?? this.legendLatex,
      showErrorBars: showErrorBars ?? this.showErrorBars,
      errorBarColor: errorBarColor != null
          ? errorBarColor()
          : this.errorBarColor,
      seriesType: seriesType ?? this.seriesType,
      barBorderColor: barBorderColor != null
          ? barBorderColor()
          : this.barBorderColor,
      barFillOpacity: barFillOpacity ?? this.barFillOpacity,
      fillArea: fillArea ?? this.fillArea,
      fillOpacity: fillOpacity ?? this.fillOpacity,
      fillColor: fillColor != null ? fillColor() : this.fillColor,
      sliceColors: sliceColors ?? this.sliceColors,
      errorBindings: errorBindings ?? this.errorBindings,
      ySeriesColors: ySeriesColors ?? this.ySeriesColors,
    );
  }
}

extension FunctionPropertiesExt on FunctionProperties {
  FunctionProperties copyWith({
    String? equation,
    String? legendDisplayName,
    double? Function()? xMin,
    double? Function()? xMax,
    BigInt? numSamples,
    String? lineColor,
    double? lineThickness,
    String? lineStyle,
    bool? legendLatex,
    bool? fillArea,
    double? fillOpacity,
    String? Function()? fillColor,
  }) {
    return FunctionProperties(
      equation: equation ?? this.equation,
      legendDisplayName: legendDisplayName ?? this.legendDisplayName,
      xMin: xMin != null ? xMin() : this.xMin,
      xMax: xMax != null ? xMax() : this.xMax,
      numSamples: numSamples ?? this.numSamples,
      lineColor: lineColor ?? this.lineColor,
      lineThickness: lineThickness ?? this.lineThickness,
      lineStyle: lineStyle ?? this.lineStyle,
      legendLatex: legendLatex ?? this.legendLatex,
      fillArea: fillArea ?? this.fillArea,
      fillOpacity: fillOpacity ?? this.fillOpacity,
      fillColor: fillColor != null ? fillColor() : this.fillColor,
    );
  }
}
