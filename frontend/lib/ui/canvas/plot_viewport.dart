// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

//! Interactive canvas viewport: wheel zoom at cursor, left-drag box zoom,
//! right/middle-drag grab-pan, dashed crosshair + live coordinate readout,
//! double-click autoscale (envelope + 5% margin).
//!
//! Navigation writes explicit limits into Rust `GraphProperties` (SSOT)
//! via `ProjectState.updateGraphProperties`, so views persist and the
//! dirty star lights up. Hover/marquee state stays local ephemeral UI.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../core/properties_ext.dart';
import '../../core/state.dart';
import '../../core/theme.dart';
import '../../src/rust/api/properties.dart';
import 'plot_geometry.dart';

class PlotViewport extends StatefulWidget {
  final List<List<double>> xSeries;
  final List<List<double>> ySeries;
  final GraphProperties? graphProps;
  final String? plotId;
  final Widget child;

  /// Right-margin space reserved for an outside legend; must match the
  /// painter's reservation so gestures map exactly to what is painted.
  final double legendReservedRight;

  /// Shared bar layout (null for pure XY charts). Categorical bar axes are
  /// always linear and use the same margins as the painter.
  final BarBounds? barBounds;

  /// Pie slices (empty for Cartesian charts). Polar hit-testing uses the
  /// same shared geometry as `_PiePlotPainter`.
  final List<PieSlice> pieSlices;

  const PlotViewport({
    super.key,
    required this.xSeries,
    required this.ySeries,
    required this.graphProps,
    required this.plotId,
    required this.child,
    this.legendReservedRight = 0.0,
    this.barBounds,
    this.pieSlices = const [],
  });

  @override
  State<PlotViewport> createState() => _PlotViewportState();
}

class _PlotViewportState extends State<PlotViewport> {
  Offset? _hover;
  bool _panning = false;
  Offset? _panLast;
  Offset? _marqueeStart;
  Rect? _marquee;

  bool get _isPie => normalizedChartType(widget.graphProps?.chartType) == 'Pie';

  bool get _canNavigate =>
      !_isPie && widget.plotId != null && widget.graphProps != null;

  PieChartGeometry? _pieGeometry([Size? size]) {
    final boxSize = size ?? _boxSize();
    if (boxSize == null || widget.pieSlices.isEmpty) return null;
    return PieChartGeometry.resolve(
      size: boxSize,
      slices: widget.pieSlices,
      graphProps: widget.graphProps,
      legendReservedRight: widget.legendReservedRight,
    );
  }

  PlotView? _resolve([Size? size]) {
    final boxSize = size ?? _boxSize();
    return resolvePlotView(
      xSeries: widget.xSeries,
      ySeries: widget.ySeries,
      graphProps: widget.graphProps,
      legendReservedRight: widget.legendReservedRight,
      barBounds: widget.barBounds,
      canvasWidth: boxSize?.width,
    );
  }

  Size? _boxSize() {
    final box = context.findRenderObject() as RenderBox?;
    final size = box?.size;
    if (size == null || size.width <= 0 || size.height <= 0) return null;
    return size;
  }

  /// Polar hover: highlights the slice via the painter and publishes a
  /// name + value + percentage readout. Cartesian coordinates stay cleared.
  void _publishPie(Offset? local) {
    final st = ProjectState.instance;
    st.cursorCoords.value = null;
    st.cursorCategory.value = null;
    st.cursorValue.value = null;
    if (local == null) {
      st.hoveredPieSlice.value = null;
      st.cursorSlice.value = null;
      return;
    }
    final geometry = _pieGeometry();
    final index = geometry?.sliceAt(local);
    if (geometry == null || index == null) {
      st.hoveredPieSlice.value = null;
      st.cursorSlice.value = null;
      return;
    }
    final slice = widget.pieSlices[index];
    final total = widget.pieSlices.fold(
      0.0,
      (sum, item) =>
          sum + (item.value.isFinite && item.value > 0 ? item.value : 0.0),
    );
    final valueText = formatTickLabel(
      slice.value,
      graphProps: widget.graphProps,
    );
    st.hoveredPieSlice.value = index;
    st.cursorSlice.value =
        '${slice.label} — $valueText (${formatPiePercent(slice.value, total)})';
  }

  /// Mirrors the crosshair data position to the status bar. Categorical bar
  /// charts additionally report the label under the cursor and the value on
  /// the value axis.
  void _publishCursor(Offset? local) {
    if (_isPie) {
      _publishPie(local);
      return;
    }
    final st = ProjectState.instance;
    if (local == null) {
      if (st.cursorCoords.value != null) st.cursorCoords.value = null;
      st.cursorCategory.value = null;
      st.cursorValue.value = null;
      st.cursorSlice.value = null;
      st.hoveredPieSlice.value = null;
      return;
    }
    if (st.cursorSlice.value != null) st.cursorSlice.value = null;
    if (st.hoveredPieSlice.value != null) st.hoveredPieSlice.value = null;
    final view = _resolve();
    final size = _boxSize();
    if (view == null || size == null) return;
    final data = screenToData(local, size, view);
    st.cursorCoords.value = data;

    final bounds = widget.barBounds;
    if (data == null ||
        bounds == null ||
        !bounds.hasCategories ||
        !view.plotRect(size).contains(local)) {
      st.cursorCategory.value = null;
      st.cursorValue.value = null;
      return;
    }

    final horizontal = bounds.orientation == BarOrientation.horizontal;
    final categoryAxis = horizontal ? data.dy : data.dx;
    var bestIndex = -1;
    var bestDistance = double.infinity;
    for (var i = 0; i < bounds.centers.length; i++) {
      final center = bounds.centers[i];
      if (!center.isFinite) continue;
      final distance = (categoryAxis - center).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        bestIndex = i;
      }
    }
    if (bestIndex < 0 || bestDistance > bounds.slotWidth / 2 + 1e-9) {
      st.cursorCategory.value = null;
      st.cursorValue.value = null;
      return;
    }
    st.cursorCategory.value = bestIndex < bounds.labels.length
        ? bounds.labels[bestIndex]
        : null;
    st.cursorValue.value = horizontal ? data.dx : data.dy;
  }

  void _write(RawLimits raw) {
    final id = widget.plotId;
    final gp = widget.graphProps;
    if (id == null || gp == null || !raw.isValid) return;
    ProjectState.instance.updateGraphProperties(
      id,
      gp.copyWith(
        xMin: () => raw.xMin,
        xMax: () => raw.xMax,
        yMin: () => raw.yMin,
        yMax: () => raw.yMax,
      ),
    );
  }

  void _onScroll(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (!_canNavigate) return;
    final view = _resolve();
    final size = _boxSize();
    if (view == null || size == null) return;
    final delta = event.scrollDelta.dy != 0
        ? event.scrollDelta.dy
        : event.scrollDelta.dx;
    if (delta == 0 || !delta.isFinite) return;
    final raw = zoomAtCursor(
      view: view,
      cursor: event.localPosition,
      size: size,
      factor: math.pow(1.0015, delta).toDouble(),
    );
    if (raw != null) _write(raw);
  }

  void _onDown(PointerDownEvent event) {
    if (!_canNavigate) return;
    // Left button starts a marquee box zoom; right/middle buttons pan.
    if ((event.buttons & kPrimaryMouseButton) != 0) {
      setState(() {
        _marqueeStart = event.localPosition;
        _marquee = Rect.fromPoints(event.localPosition, event.localPosition);
      });
      return;
    }
    if ((event.buttons & (kSecondaryMouseButton | kMiddleMouseButton)) != 0) {
      setState(() {
        _panning = true;
        _panLast = event.localPosition;
        _hover = event.localPosition;
      });
    }
  }

  void _onMove(PointerMoveEvent event) {
    setState(() => _hover = event.localPosition);
    _publishCursor(event.localPosition);
    if (_marqueeStart != null) {
      setState(() {
        _marquee = Rect.fromPoints(_marqueeStart!, event.localPosition);
      });
      return;
    }
    if (!_panning || !_canNavigate) return;
    final last = _panLast;
    _panLast = event.localPosition;
    if (last == null) return;
    final view = _resolve();
    final size = _boxSize();
    if (view == null || size == null) return;
    final raw = panByPixels(
      view: view,
      delta: event.localPosition - last,
      size: size,
    );
    if (raw != null) _write(raw);
  }

  void _onUp(PointerUpEvent event) {
    if (_marqueeStart != null) {
      _applyMarquee(event.localPosition);
    }
    setState(() {
      _panning = false;
      _panLast = null;
      _marqueeStart = null;
      _marquee = null;
      _hover = event.localPosition;
    });
    if (_isPie) _publishCursor(event.localPosition);
  }

  void _onCancel(PointerCancelEvent event) {
    _publishCursor(null);
    setState(() {
      _panning = false;
      _panLast = null;
      _marqueeStart = null;
      _marquee = null;
    });
  }

  void _applyMarquee(Offset end) {
    final start = _marqueeStart;
    if (start == null || !_canNavigate) return;
    final rect = Rect.fromPoints(start, end);
    if (rect.width < 8 || rect.height < 8) return; // treat as plain click
    final view = _resolve();
    final size = _boxSize();
    if (view == null || size == null) return;
    final a = screenToData(rect.topLeft, size, view);
    final b = screenToData(rect.bottomRight, size, view);
    if (a == null || b == null) return;
    final raw = RawLimits(
      xMin: math.min(a.dx, b.dx),
      xMax: math.max(a.dx, b.dx),
      yMin: math.min(a.dy, b.dy),
      yMax: math.max(a.dy, b.dy),
    );
    if (raw.isValid && raw.xMax > raw.xMin && raw.yMax > raw.yMin) {
      _write(raw);
    }
  }

  /// Double-click returns to the inspector-defined home ranges
  /// (or Auto when the user never set any). No-op when already home.
  void _autoscale() {
    final id = widget.plotId;
    final gp = widget.graphProps;
    if (id == null || gp == null) return;
    final st = ProjectState.instance;
    final home = st.homeViewFor(id, gp);
    if (home.matches(gp)) return;
    st.updateGraphProperties(
      id,
      gp.copyWith(
        xMin: () => home.xMin,
        xMax: () => home.xMax,
        yMin: () => home.yMin,
        yMax: () => home.yMax,
      ),
    );
  }

  @override
  void didUpdateWidget(covariant PlotViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasPie =
        normalizedChartType(oldWidget.graphProps?.chartType) == 'Pie';
    final plotChanged = oldWidget.plotId != widget.plotId;
    final pieDataChanged =
        _isPie && oldWidget.pieSlices.length != widget.pieSlices.length;
    if (wasPie != _isPie || plotChanged || pieDataChanged) {
      final st = ProjectState.instance;
      st.hoveredPieSlice.value = null;
      st.cursorSlice.value = null;
      if (!_isPie || plotChanged) {
        st.cursorCoords.value = null;
        st.cursorCategory.value = null;
        st.cursorValue.value = null;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Coordinates live only in the status bar; the canvas keeps the
    // crosshair + marquee overlay (Cartesian charts only).
    final pie = _isPie;
    return MouseRegion(
      // Crosshair hints left-drag box zoom; grabber while right-panning.
      // Pie slices use the plain pointer because navigation is disabled.
      cursor: pie
          ? SystemMouseCursors.basic
          : (_panning
                ? SystemMouseCursors.grabbing
                : SystemMouseCursors.precise),
      onHover: (e) {
        setState(() => _hover = e.localPosition);
        _publishCursor(e.localPosition);
      },
      onExit: (_) {
        setState(() => _hover = null);
        _publishCursor(null);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: pie ? null : _autoscale,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerSignal: _onScroll,
          onPointerDown: _onDown,
          onPointerMove: _onMove,
          onPointerUp: _onUp,
          onPointerCancel: _onCancel,
          child: Stack(
            children: [
              widget.child,
              if (!pie)
                Positioned.fill(
                  child: CustomPaint(
                    painter: _ViewportOverlay(
                      hover: _hover,
                      marquee: _marquee,
                      margins: _resolve()?.margins ?? PlotMargins.fallback,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ViewportOverlay extends CustomPainter {
  final Offset? hover;
  final Rect? marquee;
  final PlotMargins margins;

  const _ViewportOverlay({
    required this.hover,
    required this.marquee,
    required this.margins,
  });

  void _dashLine(Canvas canvas, Offset p1, Offset p2, Paint paint) {
    const dash = 5.0;
    const gap = 4.0;
    final total = (p2 - p1).distance;
    if (total <= 0) return;
    final dir = (p2 - p1) / total;
    var travelled = 0.0;
    while (travelled < total) {
      final next = math.min(travelled + dash, total);
      canvas.drawLine(p1 + dir * travelled, p1 + dir * next, paint);
      travelled = next + gap;
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(
      margins.left,
      margins.top,
      size.width - margins.left - margins.right,
      size.height - margins.top - margins.bottom,
    );
    if (rect.width <= 0 || rect.height <= 0) return;

    final h = hover;
    if (h != null &&
        h.dx >= rect.left &&
        h.dx <= rect.right &&
        h.dy >= rect.top &&
        h.dy <= rect.bottom) {
      final paint = Paint()
        ..color = PrimeTheme.textSecondary.withValues(alpha: 0.5)
        ..strokeWidth = 1.0;
      _dashLine(
        canvas,
        Offset(h.dx, rect.top),
        Offset(h.dx, rect.bottom),
        paint,
      );
      _dashLine(
        canvas,
        Offset(rect.left, h.dy),
        Offset(rect.right, h.dy),
        paint,
      );
    }

    final m = marquee;
    if (m != null && m.width >= 2 && m.height >= 2) {
      canvas.drawRect(
        m,
        Paint()..color = PrimeTheme.primaryAccent.withValues(alpha: 0.12),
      );
      canvas.drawRect(
        m,
        Paint()
          ..color = PrimeTheme.primaryAccent
          ..strokeWidth = 1.5
          ..style = PaintingStyle.stroke,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ViewportOverlay old) {
    return hover != old.hover ||
        marquee != old.marquee ||
        margins != old.margins;
  }
}
