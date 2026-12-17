// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

import '../../src/rust/api/data.dart';
import '../../src/rust/api/properties.dart';

/// Default Tab10 palette cycle used for secondary `Y` series colors.
const List<String> defaultSeriesPalette = <String>[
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

/// Canonical normalized value for an [ErrorColumnBinding.mode].
String normalizeErrorBindingMode(String? raw) {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'all':
      return 'All';
    case 'none':
      return 'None';
    case 'column':
      return 'Column';
    default:
      return 'Auto';
  }
}

/// Canonical header badge text (`±Y` / `±X`) for an error column role.
String errorRoleBadge(DTOColumnRole role) =>
    role == DTOColumnRole.xError ? '±X' : '±Y';

/// Resolution of one error column into the Y columns it feeds.
class ResolvedErrorColumn {
  const ResolvedErrorColumn({
    required this.errorColIndex,
    required this.role,
    required this.mode,
    required this.explicitTargetColIndex,
    required this.targetYColIndices,
    required this.columnNames,
  });

  final int errorColIndex;
  final DTOColumnRole role;

  /// Canonical mode: `Auto`, `All`, `None`, or `Column`.
  final String mode;

  /// Explicit target stored on the binding (only for `Column` mode).
  final int? explicitTargetColIndex;

  /// Resolved Y column indices that receive this error column.
  final List<int> targetYColIndices;

  bool get isAll => targetYColIndices.length > 1;
  bool get isNone => targetYColIndices.isEmpty;
  bool get isSingle => targetYColIndices.length == 1;

  /// Compact label without brackets, e.g. `±Y → Y2`, `±Y → All`,
  /// `±Y · None`.
  String get headerLabel {
    final badge = errorRoleBadge(role);
    if (targetYColIndices.isEmpty) return '$badge · None';
    return '$badge → ${labelForTargets(targetYColIndices, columnNames)}';
  }

  /// Bracketed badge as shown on data-table headers.
  String get headerBadge => '[$headerLabel]';

  /// Target column names, supplied by the resolver so this object stays
  /// self-contained for UI labels.
  final List<String>? columnNames;

  /// Formats [targets] as `All` or the target column's name.
  String labelForTargets(List<int> targets, List<String>? names) {
    if (targets.length > 1) return 'All';
    final idx = targets.first;
    if (names != null && idx < names.length && names[idx].trim().isNotEmpty) {
      return names[idx];
    }
    return 'Y${idx + 1}';
  }
}

/// Resolution of one Y column into a canvas series with its own error
/// columns and color.
class ResolvedYSeries {
  const ResolvedYSeries({
    required this.yColIndex,
    required this.yColumn,
    required this.xErrorColIndex,
    required this.yErrorColIndex,
    required this.seriesColorHex,
  });

  final int yColIndex;
  final DTODataColumn yColumn;
  final int? xErrorColIndex;
  final int? yErrorColIndex;
  final String seriesColorHex;
}

/// All resolved mappings for one table.
class ResolvedTableMappings {
  const ResolvedTableMappings({
    required this.xColIndex,
    required this.textColIndex,
    required this.ySeries,
    required this.errorColumns,
    required this.columnNames,
  });

  final int? xColIndex;
  final int? textColIndex;
  final List<ResolvedYSeries> ySeries;
  final List<ResolvedErrorColumn> errorColumns;
  final List<String> columnNames;

  /// Error-column mapping for [colIndex], or null when that column is not an
  /// error column.
  ResolvedErrorColumn? errorForColumn(int colIndex) {
    for (final error in errorColumns) {
      if (error.errorColIndex == colIndex) return error;
    }
    return null;
  }

  /// Resolved Y series for [yColIndex], or null.
  ResolvedYSeries? seriesForYColumn(int yColIndex) {
    for (final series in ySeries) {
      if (series.yColIndex == yColIndex) return series;
    }
    return null;
  }

  bool get hasMultipleY => ySeries.length > 1;
}

/// Resolves multi-Y series mappings, smart Auto error pairing and palette
/// colors for a table.
///
/// `graphPalette` is the palette cycle used for secondary `Y` columns.
ResolvedTableMappings resolveTableSeriesMappings(
  DTODataTable table,
  TableProperties props, {
  required List<String> graphPalette,
}) {
  final columns = table.columns;
  final columnNames = [for (final c in columns) c.name];
  final yIndices = <int>[
    for (var i = 0; i < columns.length; i++)
      if (columns[i].role == DTOColumnRole.y) i,
  ];
  if (yIndices.isEmpty && columns.isNotEmpty) {
    yIndices.add(columns.length > 1 ? 1 : 0);
  }

  int? xColIndex;
  int? textColIndex;
  for (var i = 0; i < columns.length; i++) {
    if (columns[i].role == DTOColumnRole.x && xColIndex == null) {
      xColIndex = i;
    }
    if (columns[i].role == DTOColumnRole.text && textColIndex == null) {
      textColIndex = i;
    }
  }

  final bindingsByCol = <int, ErrorColumnBinding>{};
  for (final binding in props.errorBindings) {
    final idx = binding.errorCol.toInt();
    if (idx >= 0 && idx < columns.length) {
      bindingsByCol[idx] = binding;
    }
  }

  final errorIndices = <int>[
    for (var i = 0; i < columns.length; i++)
      if (columns[i].role == DTOColumnRole.xError ||
          columns[i].role == DTOColumnRole.yError)
        i,
  ];
  final yColSet = yIndices.toSet();

  DTOColumnRole errorRoleAt(int index) => columns[index].role;

  String modeFor(int errorIndex) {
    final binding = bindingsByCol[errorIndex];
    return normalizeErrorBindingMode(binding?.mode);
  }

  // --- Auto pairing pass -------------------------------------------------
  // Explicit bindings own their mapping; only Auto columns participate.
  final autoByRole = <DTOColumnRole, List<int>>{
    DTOColumnRole.xError: [],
    DTOColumnRole.yError: [],
  };
  for (final idx in errorIndices) {
    if (modeFor(idx) == 'Auto') {
      autoByRole[columns[idx].role]!.add(idx);
    }
  }

  final autoTargets = <int, List<int>>{};
  for (final role in [DTOColumnRole.yError, DTOColumnRole.xError]) {
    final roleErrors = autoByRole[role]!;
    if (roleErrors.isEmpty) continue;
    final oppositeRole = role == DTOColumnRole.yError
        ? DTOColumnRole.xError
        : DTOColumnRole.yError;
    final claimedByRole = <int>{};
    // Explicit "Column" bindings for this error role own their target Y
    // columns before Auto pairing runs.
    for (final errorIndex in errorIndices) {
      if (columns[errorIndex].role != role) continue;
      final binding = bindingsByCol[errorIndex];
      if (binding == null || modeFor(errorIndex) != 'Column') continue;
      final target = binding.targetCol?.toInt();
      if (target != null && yColSet.contains(target)) {
        claimedByRole.add(target);
      }
    }

    // 1. Interleaved adjacency: an error column immediately follows a Y
    //    column that is not itself preceded by another Y column.
    final remaining = <int>[];
    for (final errorIndex in roleErrors) {
      var prev = errorIndex - 1;
      while (prev >= 0 && columns[prev].role == oppositeRole) {
        prev--;
      }
      final standaloneY =
          prev >= 0 &&
          columns[prev].role == DTOColumnRole.y &&
          !(prev - 1 >= 0 && columns[prev - 1].role == DTOColumnRole.y);
      if (standaloneY) {
        autoTargets[errorIndex] = [prev];
        claimedByRole.add(prev);
      } else {
        remaining.add(errorIndex);
      }
    }

    // 2. Grouped positional pairing: k-th auto error → k-th unbound Y.
    final unbound = [
      for (final y in yIndices)
        if (!claimedByRole.contains(y)) y,
    ];
    if (remaining.length == 1 && unbound.length > 1) {
      // A single shared error column applies to every remaining Y series.
      autoTargets[remaining.first] = List<int>.from(unbound);
    } else {
      for (var k = 0; k < remaining.length && k < unbound.length; k++) {
        autoTargets[remaining[k]] = [unbound[k]];
      }
    }
  }

  // --- Resolve every error column ---------------------------------------
  final resolvedErrors = <ResolvedErrorColumn>[];
  for (final errorIndex in errorIndices) {
    final role = errorRoleAt(errorIndex);
    final binding = bindingsByCol[errorIndex];
    final mode = normalizeErrorBindingMode(binding?.mode);
    var explicitTarget = binding?.targetCol?.toInt();
    if (explicitTarget != null &&
        (explicitTarget < 0 || !yColSet.contains(explicitTarget))) {
      explicitTarget = null;
    }
    List<int> targets;
    switch (mode) {
      case 'All':
        targets = List<int>.from(yIndices);
        break;
      case 'None':
        targets = const <int>[];
        break;
      case 'Column':
        targets = explicitTarget == null ? const <int>[] : [explicitTarget];
        break;
      default: // Auto
        targets = List<int>.from(autoTargets[errorIndex] ?? const <int>[]);
        break;
    }
    resolvedErrors.add(
      ResolvedErrorColumn(
        errorColIndex: errorIndex,
        role: role,
        mode: mode,
        explicitTargetColIndex: mode == 'Column' ? explicitTarget : null,
        targetYColIndices: targets,
        columnNames: columnNames,
      ),
    );
  }

  // --- Per-Y series resolution ------------------------------------------
  final colorOverrides = <int, String>{};
  for (final override in props.ySeriesColors) {
    final idx = override.colIndex.toInt();
    final color = override.color.trim();
    if (idx >= 0 && color.isNotEmpty) {
      colorOverrides[idx] = color;
    }
  }

  final ySeries = <ResolvedYSeries>[];
  for (var ordinal = 0; ordinal < yIndices.length; ordinal++) {
    final yIndex = yIndices[ordinal];
    int? xErrorCol;
    int? yErrorCol;
    for (final error in resolvedErrors) {
      if (!error.targetYColIndices.contains(yIndex)) continue;
      if (error.role == DTOColumnRole.xError) {
        xErrorCol ??= error.errorColIndex;
      } else if (error.role == DTOColumnRole.yError) {
        yErrorCol ??= error.errorColIndex;
      }
    }
    String colorHex;
    if (ordinal == 0) {
      colorHex = props.lineColor;
    } else {
      final override = colorOverrides[yIndex];
      if (override != null) {
        colorHex = override;
      } else if (graphPalette.isNotEmpty) {
        colorHex = graphPalette[ordinal % graphPalette.length];
      } else {
        colorHex = props.lineColor;
      }
    }
    ySeries.add(
      ResolvedYSeries(
        yColIndex: yIndex,
        yColumn: columns[yIndex],
        xErrorColIndex: xErrorCol,
        yErrorColIndex: yErrorCol,
        seriesColorHex: colorHex,
      ),
    );
  }

  return ResolvedTableMappings(
    xColIndex: xColIndex,
    textColIndex: textColIndex,
    ySeries: ySeries,
    errorColumns: resolvedErrors,
    columnNames: columnNames,
  );
}

/// Returns a copy of [existing] with the binding for [errorCol] replaced.
/// Choosing `Auto` removes the explicit entry (Auto is the default).
List<ErrorColumnBinding> upsertErrorColumnBinding(
  List<ErrorColumnBinding> existing,
  int errorCol,
  String mode, {
  int? targetCol,
}) {
  final normalized = normalizeErrorBindingMode(mode);
  final out = <ErrorColumnBinding>[
    for (final binding in existing)
      if (binding.errorCol.toInt() != errorCol) binding,
  ];
  if (normalized != 'Auto') {
    out.add(
      ErrorColumnBinding(
        errorCol: BigInt.from(errorCol),
        mode: normalized,
        targetCol: normalized == 'Column' && targetCol != null
            ? BigInt.from(targetCol)
            : null,
      ),
    );
  }
  out.sort((a, b) => a.errorCol.compareTo(b.errorCol));
  return out;
}

/// Returns a copy of [existing] with a single series color override set or
/// cleared (`color == null`).
List<SeriesColorOverride> upsertYSeriesColor(
  List<SeriesColorOverride> existing,
  int colIndex,
  String? color,
) {
  final out = <SeriesColorOverride>[
    for (final item in existing)
      if (item.colIndex.toInt() != colIndex) item,
  ];
  final trimmed = color?.trim() ?? '';
  if (trimmed.isNotEmpty) {
    out.add(
      SeriesColorOverride(colIndex: BigInt.from(colIndex), color: trimmed),
    );
  }
  out.sort((a, b) => a.colIndex.compareTo(b.colIndex));
  return out;
}

/// Default table properties used when the Rust property store is
/// unavailable (e.g. in lightweight widget tests).
TableProperties fallbackTableProperties(String name) => TableProperties(
  legendDisplayName: name,
  lineStyle: 'Full',
  lineThickness: 2.5,
  lineVisible: true,
  markerType: 'Circle',
  markerVisible: false,
  lineColor: '#1F77B4',
  markerColor: '#000000',
  markerSize: 4,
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
