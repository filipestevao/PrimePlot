# Changelog

All notable changes to PrimePlot will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/).

## [0.4.1] - 2026-12-17

### Fixed
- Typing in table cells on Windows no longer replaces the buffer with each new character.
- Row-number gutter no longer shows its own vertical scrollbar; the grid keeps only the horizontal scrollbar and the far-right vertical scrollbar.

## [0.4.0] - 2026-12-17

### Added
- Spreadsheet-grade Data Table with rectangular cell, row, and column selection, sticky row index and column headers, virtual trailing rows, and a selection statistics footer.
- Full keyboard table control: `Tab` / `Shift+Tab`, `Enter` / `Shift+Enter`, arrow keys, `Home` / `End` / `Ctrl+Home` / `Ctrl+End`, `Page Up` / `Page Down`, `F2` or double-click editing, type-to-replace, `Backspace` replace, `Delete` clear, `Ctrl+A`, and `Esc` handling isolated from global shortcuts.
- Full-precision inline cell editing and cell value bar, keeping display formatting separate from round-trip edit values.
- Clipboard range operations for cells (`Ctrl+C` / `Ctrl+X` / `Ctrl+V`) with TSV copy, paste broadcasting into multi-cell selections, and whole-table CSV/TSV import fallback for empty tables.
- Drag fill handle for repeating values and extrapolating linear numeric series.
- Cell, row, and column context menus with insert, delete, clear, sort ascending/descending, role conversion, error mapping, and column transform actions, plus resizable and auto-fit columns.
- Multi-Y XY plotting parity: every `Y` column renders as its own series with distinct colors, per-series error bars, and `table · column` legend labels. Bar charts use per-series error columns and secondary colors as well.
- Error-column mapping (`±X` / `±Y` to `X` / `Y`) with automatic pairing for interleaved and grouped layouts, explicit targets in the column menu and Property Inspector, header target badges, and persistence plus remapping across column edits.
- Multi-Y graph statistics and CSV data export columns.
- "Table editing" section in the shortcut reference.
- Manual "Check for Updates Now" action in Settings → Advanced with progress feedback and up-to-date, update-available, or failure status messages.
- Status bar display of the app version recorded when the open `.primeplot` file was saved.

### Changed
- Rust `data_engine` and `plot_bridge` now provide surgical cell, range, row, column, and sort endpoints, avoiding full-table FFI round-trips per edit and skipping undo checkpoints for unchanged commits.
- `TransformPanel` statistics and expression previews refresh immediately after cell edits and structural table changes.
- Column header menus are grouped into submenus and close when clicking outside or elsewhere in the data panel.
- UI labels and status messages use plain punctuation and separators instead of em dashes.

### Fixed
- Active and editing cell outlines no longer inset cell content and clip the bottom of numbers or text.
- Typing in a selected cell replaces the existing value directly; subsequent keystrokes append normally without select-all-on-focus.
- Cell editing no longer truncates numbers to three decimal places.
- Bar and Pie charts ignore trailing empty rows in starter or partially filled tables.
- `.primeplot` manifests now record the actual PrimePlot version that saved the file instead of always writing `0.1.0`.

## [0.3.0] - 2026-12-10

### Added
- First-class Text columns with editable categorical labels, numeric ↔ text role conversion, clipboard auto-detection, and round-trip support in `.primeplot` projects and CSV/TSV exports.
- Bar charts with vertical and horizontal orientations plus Grouped, Stacked, and 100% Stacked layouts. Bar series support orientation-matched X/Y error bars, value labels, configurable width, outlines, and fill opacity (80% by default), and can be mixed with XY curves, area fills, and Functions on the same graph.
- Area fill for Table series and Functions, with configurable color and opacity.
- Pie and Donut charts with a dedicated graph type, five label modes, adjustable start angle and donut cutout, slice outlines, built-in and custom palettes, per-slice color overrides, category legends, and hover highlighting.
- Chart Type selector plus contextual inspectors for XY, Bar, Pie, Table, and Function properties.
- Add Bar Chart and Add Pie Chart actions in the Project Explorer and Command Palette, with starter `[Text, Y]` tables and chart-specific icons.

### Changed
- Bar graph inspectors expose only value-axis range, visibility, and scale controls; Pie graphs omit axis controls.

### Fixed
- PNG export ignores the current selection so exported figures always render all series at full opacity.
- Pie graphs refresh immediately after slice color edits, including saved and reopened projects.
- Mixed Bar/XY graphs now follow Graph child order for both the legend and paint layering, so area fills and bars cover each other according to their node position.

## [0.2.3] - 2026-12-05

### Added
- Selecting a Function now keeps the other Tables and Functions visible but dimmed, and highlights the selected curve like Table selection.

### Changed
- Graph child order now drives legend order and canvas stacking: the first Table or Function paints on top and appears first in the legend.
- Selecting a Table now also keeps Functions visible but dimmed, for symmetry with Function selection.
- Startup update check is enabled by default; it can be disabled in Settings → Advanced.
- Linux AppImage now uses the host's GTK 3.24+ stack instead of bundling GTK and GLib.

### Fixed
- Linux AppImage on Wayland now follows the desktop's GTK cursor and icon themes (for example Breeze on KDE) instead of falling back to Adwaita.
- Native GTK dialogs and theme integration in the AppImage now match the host desktop.

## [0.2.2] - 2026-11-28

### Fixed
- Linux AppImage now uses the native Wayland backend instead of forcing X11, restoring window state persistence and edge-resize cursors on KDE.
- Window edge resizing and resize cursors on non-GNOME X11 window managers (such as Cinnamon, XFCE, and KDE X11).


## [0.2.1] - 2026-11-28

### Added
- Collapse All Sections / Expand All Sections menu in the Property Inspector.

### Changed
- Improved Light theme contrast for section headers, the search bar, and inactive switches.
- Grid lines now render at full opacity across all themes.
- New graphs default to Slate 300 grid lines and Slate 700 axes.
- Snackbars now use theme-aware backgrounds and text colors.

### Fixed
- Reset icons for grid, axes, and chart background colors only appear after the color is changed.
- Legacy projects migrate their old default chart colors to the new defaults.

## [0.2.0] - 2026-11-26

### Added
- X and Y error bars from `XError`/`YError` columns, with an optional color override.
- Legend bold-text toggle.
- Optional startup update check in Settings → Advanced, linking to GitHub releases.

### Changed
- New graphs default to 18 px axis titles and 15 px tick numbers.
- Logarithmic and square-root axes use smarter tick placement and minor ticks.

## [0.1.1] - 2026-11-20

### Added
- Window size and position persistence across launches.

### Fixed
- Clean shutdown and store teardown.
- Windows no longer restores a maximized window to its normal size on launch.
- Custom color dialog now shows only the color wheel.

## [0.1.0] - 2026-11-19

### Added
- First Alpha release
- Desktop UI with Property Inspector, Project Explorer, and Data Table
- Zipped `.primeplot` project persistence
- Interactive canvas with zoom, pan, and auto-scaling
- Function engine with mathematical expression parser
- Theme system (PrimePlot, Dark, Light)
- Column management and transforms
- Undo/Redo engine (20 snapshots)
- Figure and data export (PNG, CSV, TSV)
- LaTeX subscripts and superscripts for labels and legends
- Legend customization and advanced styling
- Intelligent axis divisions with nice-numbers algorithm
- Minor tick marks and sub-divisions
- Configurable marker sizing and shapes
- Custom color palettes (create, import, export)
- Keyboard shortcuts with remappable bindings
- Number formatting (Auto, Decimal, Scientific)
- Command palette search bar
