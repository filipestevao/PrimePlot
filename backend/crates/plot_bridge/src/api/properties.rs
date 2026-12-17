// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};

use crate::api::sync::lock_or_recover;
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct FolderProperties {
    pub information: String,
}

impl Default for FolderProperties {
    fn default() -> Self {
        Self {
            information: String::new(),
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct GraphProperties {
    pub x_min: Option<f64>,
    pub x_max: Option<f64>,
    pub y_min: Option<f64>,
    pub y_max: Option<f64>,
    pub x_visible: bool,
    pub y_visible: bool,
    pub x_scale: String,
    pub y_scale: String,
    pub x_label: String,
    pub y_label: String,
    pub aspect_ratio: Option<f64>,
    pub show_grid: bool,
    pub show_legend: bool,
    pub legend_position: String,
    /// Axis title font size in logical pixels.
    #[serde(default = "default_title_font_size")]
    pub title_font_size: f64,
    /// Axis tick-number font size in logical pixels.
    #[serde(default = "default_tick_font_size")]
    pub tick_font_size: f64,
    /// Gap between the X axis title and the X axis, in logical pixels.
    #[serde(default = "default_title_padding")]
    pub title_padding: f64,
    /// Gap between the Y axis title and the Y axis, in logical pixels.
    #[serde(default = "default_title_padding")]
    pub title_padding_y: f64,
    /// Full-spine frame (no ticks/titles of its own).
    #[serde(default)]
    pub show_border: bool,
    /// Per-project overrides (`None` follows the active theme tokens).
    #[serde(default)]
    pub grid_color: Option<String>,
    #[serde(default)]
    pub axis_color: Option<String>,
    /// Chart area background (the inner plot rect). `None` = default white.
    #[serde(default)]
    pub background_color: Option<String>,
    /// Unified color for both X and Y axis titles and tick numbers.
    /// `None` = theme text color (labels render on the themed margin area).
    #[serde(default)]
    pub label_color: Option<String>,
    /// Rich-text (LaTeX) rendering for the X axis label.
    #[serde(default)]
    pub x_label_latex: bool,
    /// Rich-text (LaTeX) rendering for the Y axis label.
    #[serde(default)]
    pub y_label_latex: bool,
    /// Number of grid intervals on the X axis. `None` = historical 5.
    #[serde(default)]
    pub x_divisions: Option<u32>,
    /// Number of grid intervals on the Y axis. `None` = historical 5.
    #[serde(default)]
    pub y_divisions: Option<u32>,
    /// Minor sub-intervals between X-axis major ticks. `None` = no minor ticks.
    #[serde(default)]
    pub x_subdivisions: Option<u32>,
    /// Minor sub-intervals between Y-axis major ticks. `None` = no minor ticks.
    #[serde(default)]
    pub y_subdivisions: Option<u32>,
    /// Draw grid lines at minor tick positions (requires a subdivision count).
    #[serde(default)]
    pub show_minor_grid: bool,
    /// Tick-number notation: `"Auto"`, `"Decimal"`, or `"Scientific"`.
    #[serde(default = "default_number_notation")]
    pub number_notation: String,
    /// `Auto` switches to scientific notation at this power of ten
    /// (5 = 100,000). Clamped at render time.
    #[serde(default = "default_scientific_threshold")]
    pub scientific_threshold: u32,
    /// Legend text size in logical pixels.
    #[serde(default = "default_legend_font_size")]
    pub legend_font_size: f64,
    /// Legend background opacity (0.0 = transparent fill, 1.0 = solid).
    #[serde(default = "default_legend_opacity")]
    pub legend_opacity: f64,
    /// Draw the legend border stroke.
    #[serde(default = "default_legend_show_border")]
    pub legend_show_border: bool,
    /// Legend border color override. `None` = theme border token.
    #[serde(default)]
    pub legend_border_color: Option<String>,
    /// Legend background override. `None` = theme panel color; an
    /// alpha-zero value (e.g. `#00000000`) skips the fill entirely.
    #[serde(default)]
    pub legend_background_color: Option<String>,
    /// Render legend text in bold.
    #[serde(default)]
    pub legend_bold: bool,
    /// Chart family: `"XY"` (default Cartesian), `"Bar"`, or `"Pie"`.
    #[serde(default = "default_chart_type")]
    pub chart_type: String,
    /// Bar orientation: `"Vertical"` (default) or `"Horizontal"`.
    #[serde(default = "default_bar_orientation")]
    pub bar_orientation: String,
    /// Bar grouping: `"Grouped"` (default), `"Stacked"`, or `"Stacked100"`.
    #[serde(default = "default_bar_mode")]
    pub bar_mode: String,
    /// Group fill fraction for bars (`0.1..=1.0`).
    #[serde(default = "default_bar_width")]
    pub bar_width: f64,
    /// Bar outline stroke in logical pixels.
    #[serde(default = "default_bar_border_width")]
    pub bar_border_width: f64,
    /// Draw value labels on bars.
    #[serde(default)]
    pub bar_show_values: bool,
    /// Pie hole radius as a fraction of the outer radius (`0.0..=0.8`).
    #[serde(default = "default_pie_donut_ratio")]
    pub pie_donut_ratio: f64,
    /// First slice angle in degrees (`-90.0` = 12 o'clock).
    #[serde(default = "default_pie_start_angle")]
    pub pie_start_angle: f64,
    /// Pie slice label content: `"Label + Percent"`, `"Percent"`, `"Value"`,
    /// `"Label"`, or `"None"`.
    #[serde(default = "default_pie_label_mode")]
    pub pie_label_mode: String,
    /// Draw slice separator strokes.
    #[serde(default = "default_pie_show_outline")]
    pub pie_show_outline: bool,
    /// Active palette name for pie slices (built-in or custom).
    #[serde(default = "default_pie_palette")]
    pub pie_palette: String,
}

fn default_number_notation() -> String {
    "Auto".to_string()
}

fn default_scientific_threshold() -> u32 {
    5
}

fn default_legend_font_size() -> f64 {
    11.0
}

fn default_legend_opacity() -> f64 {
    0.9
}

fn default_legend_show_border() -> bool {
    true
}

fn default_title_font_size() -> f64 {
    18.0
}

fn default_tick_font_size() -> f64 {
    15.0
}

fn default_title_padding() -> f64 {
    20.0
}

fn default_chart_type() -> String {
    "XY".to_string()
}

fn default_bar_orientation() -> String {
    "Vertical".to_string()
}

fn default_bar_mode() -> String {
    "Grouped".to_string()
}

fn default_bar_width() -> f64 {
    0.72
}

fn default_bar_border_width() -> f64 {
    0.0
}

fn default_pie_donut_ratio() -> f64 {
    0.0
}

fn default_pie_start_angle() -> f64 {
    -90.0
}

fn default_pie_label_mode() -> String {
    "Label + Percent".to_string()
}

fn default_pie_show_outline() -> bool {
    true
}

fn default_pie_palette() -> String {
    "Tab10".to_string()
}

fn default_series_type() -> String {
    "Auto".to_string()
}

fn default_fill_opacity() -> f64 {
    0.25
}

fn default_bar_fill_opacity() -> f64 {
    0.8
}

impl Default for GraphProperties {
    fn default() -> Self {
        Self {
            x_min: None,
            x_max: None,
            y_min: None,
            y_max: None,
            x_visible: true,
            y_visible: true,
            x_scale: "Linear".to_string(),
            y_scale: "Linear".to_string(),
            x_label: "X".to_string(),
            y_label: "Y".to_string(),
            aspect_ratio: Some(1.3333),
            show_grid: true,
            show_legend: true,
            legend_position: "Top Right".to_string(),
            title_font_size: default_title_font_size(),
            tick_font_size: default_tick_font_size(),
            title_padding: default_title_padding(),
            title_padding_y: default_title_padding(),
            show_border: false,
            // Publication defaults tuned for the white chart page (mirrored
            // by the inspector's reset comparison).
            grid_color: Some("#CBD5E1".to_string()),
            axis_color: Some("#334155".to_string()),
            background_color: Some("#FFFFFF".to_string()),
            label_color: None,
            x_label_latex: false,
            y_label_latex: false,
            x_divisions: None,
            y_divisions: None,
            x_subdivisions: None,
            y_subdivisions: None,
            show_minor_grid: false,
            number_notation: default_number_notation(),
            scientific_threshold: default_scientific_threshold(),
            legend_font_size: default_legend_font_size(),
            legend_opacity: default_legend_opacity(),
            legend_show_border: default_legend_show_border(),
            legend_border_color: None,
            legend_background_color: None,
            legend_bold: false,
            chart_type: default_chart_type(),
            bar_orientation: default_bar_orientation(),
            bar_mode: default_bar_mode(),
            bar_width: default_bar_width(),
            bar_border_width: default_bar_border_width(),
            bar_show_values: false,
            pie_donut_ratio: default_pie_donut_ratio(),
            pie_start_angle: default_pie_start_angle(),
            pie_label_mode: default_pie_label_mode(),
            pie_show_outline: default_pie_show_outline(),
            pie_palette: default_pie_palette(),
        }
    }
}

impl GraphProperties {
    /// Older bundles stored the previous fixed defaults explicitly (or none
    /// at all). Normalize those to the current defaults so the inspector can
    /// hide the reset affordance until a color is actually changed.
    pub(crate) fn migrate_legacy_color_defaults(&mut self) {
        fn set_default(value: &mut Option<String>, legacy: &[&str], default: &str) {
            match value.as_deref() {
                None => *value = Some(default.to_string()),
                Some(current) if legacy.iter().any(|l| current.eq_ignore_ascii_case(l)) => {
                    *value = Some(default.to_string());
                }
                _ => {}
            }
        }
        set_default(&mut self.grid_color, &["#CACACA"], "#CBD5E1");
        set_default(&mut self.axis_color, &["#000000"], "#334155");
        set_default(&mut self.background_color, &[], "#FFFFFF");
    }
}

/// Explicit mapping for one `XError` / `YError` column.
///
/// `mode` is one of `"Auto"`, `"All"`, `"None"`, or `"Column"`. When
/// `"Column"`, `target_col` holds the zero-based index of the target `Y`
/// column. Stale entries are pruned by structural column mutations.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct ErrorColumnBinding {
    pub error_col: usize,
    pub mode: String,
    pub target_col: Option<usize>,
}

/// Per-series color override for a secondary `Y` column in a multi-Y table.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct SeriesColorOverride {
    pub col_index: usize,
    pub color: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct TableProperties {
    pub legend_display_name: String,
    pub line_style: String,
    pub line_thickness: f64,
    pub line_visible: bool,
    pub marker_type: String,
    pub marker_visible: bool,
    pub line_color: String,
    pub marker_color: String,
    /// Marker radius in logical pixels.
    #[serde(default = "default_marker_size")]
    pub marker_size: f64,
    /// Rich-text (LaTeX) rendering for the legend display name.
    #[serde(default)]
    pub legend_latex: bool,
    /// Whether to draw error bars when XError/YError columns exist.
    #[serde(default = "default_show_error_bars")]
    pub show_error_bars: bool,
    /// Error bar color override. `None` = uses the line color.
    #[serde(default)]
    pub error_bar_color: Option<String>,
    /// Effective series type: `"Auto"` (follows the graph), `"Line"`, or
    /// `"Bar"`. Enables mixed Bar + XY/Area Cartesian graphs.
    #[serde(default = "default_series_type")]
    pub series_type: String,
    /// Bar outline color. `None` = axis/contrasting stroke.
    #[serde(default)]
    pub bar_border_color: Option<String>,
    /// Bar fill opacity (`0.05..=1.0`).
    #[serde(default = "default_bar_fill_opacity")]
    pub bar_fill_opacity: f64,
    /// Shade the area beneath a Line/XY curve.
    #[serde(default)]
    pub fill_area: bool,
    /// Area fill opacity (`0.05..=1.0`).
    #[serde(default = "default_fill_opacity")]
    pub fill_opacity: f64,
    /// Area fill color. `None` follows `line_color`.
    #[serde(default)]
    pub fill_color: Option<String>,
    /// Per-slice color overrides for Pie charts (empty = use `pie_palette`).
    #[serde(default)]
    pub slice_colors: Vec<String>,
    /// Explicit error-column → target Y-column mappings. Missing entries
    /// default to smart `"Auto"` pairing.
    #[serde(default)]
    pub error_bindings: Vec<ErrorColumnBinding>,
    /// Per-series color overrides for secondary `Y` columns.
    #[serde(default)]
    pub y_series_colors: Vec<SeriesColorOverride>,
}

impl Default for TableProperties {
    fn default() -> Self {
        Self {
            legend_display_name: "Series".to_string(),
            line_style: "Full".to_string(),
            line_thickness: 2.5,
            line_visible: true,
            marker_type: "Circle".to_string(),
            marker_visible: false,
            line_color: "#1F77B4".to_string(),
            marker_color: "#000000".to_string(),
            marker_size: default_marker_size(),
            legend_latex: false,
            show_error_bars: default_show_error_bars(),
            error_bar_color: None,
            series_type: default_series_type(),
            bar_border_color: None,
            bar_fill_opacity: default_bar_fill_opacity(),
            fill_area: false,
            fill_opacity: default_fill_opacity(),
            fill_color: None,
            slice_colors: Vec::new(),
            error_bindings: Vec::new(),
            y_series_colors: Vec::new(),
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct FunctionProperties {
    pub equation: String,
    /// Display Name shown in the legend (falls back to the node name when
    /// empty or `"Series"`, mirroring `TableProperties`).
    #[serde(default = "default_legend_name")]
    pub legend_display_name: String,
    /// Optional local domain override (falls back to the graph viewport).
    /// `#[serde(default)]` keeps pre-Step-4 bundles loadable.
    #[serde(default = "default_function_xmin")]
    pub x_min: Option<f64>,
    #[serde(default = "default_function_xmax")]
    pub x_max: Option<f64>,
    #[serde(default = "default_num_samples")]
    pub num_samples: usize,
    #[serde(default = "default_function_color")]
    pub line_color: String,
    #[serde(default = "default_line_thickness")]
    pub line_thickness: f64,
    #[serde(default = "default_line_style")]
    pub line_style: String,
    /// Rich-text (LaTeX) rendering for the legend display name.
    #[serde(default)]
    pub legend_latex: bool,
    /// Shade the area beneath the curve.
    #[serde(default)]
    pub fill_area: bool,
    /// Area fill opacity (`0.05..=1.0`).
    #[serde(default = "default_fill_opacity")]
    pub fill_opacity: f64,
    /// Area fill color. `None` follows `line_color`.
    #[serde(default)]
    pub fill_color: Option<String>,
}

fn default_legend_name() -> String {
    "Series".to_string()
}

fn default_function_xmin() -> Option<f64> {
    Some(-10.0)
}

fn default_function_xmax() -> Option<f64> {
    Some(10.0)
}

fn default_num_samples() -> usize {
    1000
}

fn default_function_color() -> String {
    "#FF7F0E".to_string()
}

fn default_line_thickness() -> f64 {
    2.5
}

fn default_line_style() -> String {
    "Solid".to_string()
}

fn default_marker_size() -> f64 {
    4.0
}

fn default_show_error_bars() -> bool {
    true
}

impl Default for FunctionProperties {
    fn default() -> Self {
        Self {
            equation: "f(x) = x".to_string(),
            legend_display_name: default_legend_name(),
            x_min: default_function_xmin(),
            x_max: default_function_xmax(),
            num_samples: default_num_samples(),
            line_color: default_function_color(),
            line_thickness: default_line_thickness(),
            line_style: default_line_style(),
            legend_latex: false,
            fill_area: false,
            fill_opacity: default_fill_opacity(),
            fill_color: None,
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ShapeProperties {
    pub shape_type: String,
}

impl Default for ShapeProperties {
    fn default() -> Self {
        Self {
            shape_type: "Rectangle".to_string(),
        }
    }
}

// Stores
static FOLDER_PROPS: OnceLock<Mutex<HashMap<String, FolderProperties>>> = OnceLock::new();
static GRAPH_PROPS: OnceLock<Mutex<HashMap<String, GraphProperties>>> = OnceLock::new();
static TABLE_PROPS: OnceLock<Mutex<HashMap<String, TableProperties>>> = OnceLock::new();
static FUNCTION_PROPS: OnceLock<Mutex<HashMap<String, FunctionProperties>>> = OnceLock::new();
static SHAPE_PROPS: OnceLock<Mutex<HashMap<String, ShapeProperties>>> = OnceLock::new();

fn get_folder_store() -> &'static Mutex<HashMap<String, FolderProperties>> {
    FOLDER_PROPS.get_or_init(|| Mutex::new(HashMap::new()))
}
fn get_graph_store() -> &'static Mutex<HashMap<String, GraphProperties>> {
    GRAPH_PROPS.get_or_init(|| Mutex::new(HashMap::new()))
}
fn get_table_store() -> &'static Mutex<HashMap<String, TableProperties>> {
    TABLE_PROPS.get_or_init(|| Mutex::new(HashMap::new()))
}
fn get_function_store() -> &'static Mutex<HashMap<String, FunctionProperties>> {
    FUNCTION_PROPS.get_or_init(|| Mutex::new(HashMap::new()))
}
fn get_shape_store() -> &'static Mutex<HashMap<String, ShapeProperties>> {
    SHAPE_PROPS.get_or_init(|| Mutex::new(HashMap::new()))
}

// APIs
#[flutter_rust_bridge::frb(sync)]
pub fn get_folder_properties(node_id: String) -> FolderProperties {
    let mut store = lock_or_recover(get_folder_store());
    store.entry(node_id).or_default().clone()
}

#[flutter_rust_bridge::frb(sync)]
pub fn set_folder_properties(node_id: String, props: FolderProperties) {
    lock_or_recover(get_folder_store()).insert(node_id, props);
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_graph_properties(node_id: String) -> GraphProperties {
    let mut store = lock_or_recover(get_graph_store());
    store.entry(node_id).or_default().clone()
}

#[flutter_rust_bridge::frb(sync)]
pub fn set_graph_properties(node_id: String, props: GraphProperties) {
    lock_or_recover(get_graph_store()).insert(node_id, props);
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_table_properties(node_id: String) -> TableProperties {
    let mut store = lock_or_recover(get_table_store());
    store.entry(node_id).or_default().clone()
}

#[flutter_rust_bridge::frb(sync)]
pub fn set_table_properties(node_id: String, props: TableProperties) {
    lock_or_recover(get_table_store()).insert(node_id, props);
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_function_properties(node_id: String) -> FunctionProperties {
    let mut store = lock_or_recover(get_function_store());
    store.entry(node_id).or_default().clone()
}

#[flutter_rust_bridge::frb(sync)]
pub fn set_function_properties(node_id: String, props: FunctionProperties) {
    lock_or_recover(get_function_store()).insert(node_id, props);
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_shape_properties(node_id: String) -> ShapeProperties {
    let mut store = lock_or_recover(get_shape_store());
    store.entry(node_id).or_default().clone()
}

#[flutter_rust_bridge::frb(sync)]
pub fn set_shape_properties(node_id: String, props: ShapeProperties) {
    lock_or_recover(get_shape_store()).insert(node_id, props);
}

// ---------------------------------------------------------------------------
// Persistence helpers (crate-internal): snapshot / restore / clear all stores.
// Used by `persistence.rs` to pack/unpack the `.primeplot` bundle.
// ---------------------------------------------------------------------------

pub(crate) fn snapshot_folder_props() -> HashMap<String, FolderProperties> {
    lock_or_recover(get_folder_store()).clone()
}

pub(crate) fn snapshot_graph_props() -> HashMap<String, GraphProperties> {
    lock_or_recover(get_graph_store()).clone()
}

pub(crate) fn snapshot_table_props() -> HashMap<String, TableProperties> {
    lock_or_recover(get_table_store()).clone()
}

pub(crate) fn snapshot_function_props() -> HashMap<String, FunctionProperties> {
    lock_or_recover(get_function_store()).clone()
}

pub(crate) fn snapshot_shape_props() -> HashMap<String, ShapeProperties> {
    lock_or_recover(get_shape_store()).clone()
}

pub(crate) fn restore_folder_props(map: HashMap<String, FolderProperties>) {
    *lock_or_recover(get_folder_store()) = map;
}

pub(crate) fn restore_graph_props(map: HashMap<String, GraphProperties>) {
    *lock_or_recover(get_graph_store()) = map;
}

pub(crate) fn restore_table_props(map: HashMap<String, TableProperties>) {
    *lock_or_recover(get_table_store()) = map;
}

pub(crate) fn restore_function_props(map: HashMap<String, FunctionProperties>) {
    *lock_or_recover(get_function_store()) = map;
}

pub(crate) fn restore_shape_props(map: HashMap<String, ShapeProperties>) {
    *lock_or_recover(get_shape_store()) = map;
}

pub(crate) fn clear_all_property_stores() {
    lock_or_recover(get_folder_store()).clear();
    lock_or_recover(get_graph_store()).clear();
    lock_or_recover(get_table_store()).clear();
    lock_or_recover(get_function_store()).clear();
    lock_or_recover(get_shape_store()).clear();
}

/// Single-entry inserts for node duplication (deep copy under fresh IDs).
pub(crate) fn restore_single_folder(id: String, props: FolderProperties) {
    lock_or_recover(get_folder_store()).insert(id, props);
}

pub(crate) fn restore_single_graph(id: String, props: GraphProperties) {
    lock_or_recover(get_graph_store()).insert(id, props);
}

pub(crate) fn restore_single_table(id: String, props: TableProperties) {
    lock_or_recover(get_table_store()).insert(id, props);
}

pub(crate) fn restore_single_function(id: String, props: FunctionProperties) {
    lock_or_recover(get_function_store()).insert(id, props);
}

pub(crate) fn restore_single_shape(id: String, props: ShapeProperties) {
    lock_or_recover(get_shape_store()).insert(id, props);
}

/// Serializes tests that mutate global stores (Rust runs tests in parallel
/// threads; without this, store-backed tests flake against each other).
#[cfg(test)]
pub(crate) static TEST_MUTEX: std::sync::Mutex<()> = std::sync::Mutex::new(());

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn legacy_graph_props_migrate_with_defaults() {
        // Pre-Step-K bundles have all legacy fields but none of the newer ones.
        let legacy: GraphProperties = serde_json::from_str(
            r#"{"x_min":null,"x_max":null,"y_min":null,"y_max":null,"x_visible":true,"y_visible":true,"x_scale":"Linear","y_scale":"Linear","x_label":"T","y_label":"Y","aspect_ratio":null,"show_grid":false,"show_legend":true,"legend_position":"Top Right"}"#,
        )
        .unwrap();
        assert_eq!(legacy.x_label, "T");
        assert!(!legacy.show_grid);
        assert_eq!(legacy.title_font_size, 18.0);
        assert_eq!(legacy.tick_font_size, 15.0);
        assert_eq!(legacy.title_padding, 20.0);
        assert_eq!(legacy.title_padding_y, 20.0);
        assert!(!legacy.show_border);
        assert_eq!(legacy.grid_color, None);
        assert_eq!(legacy.axis_color, None);
        assert!(!legacy.x_label_latex);
        assert!(!legacy.y_label_latex);
        assert_eq!(legacy.x_divisions, None);
        assert_eq!(legacy.y_divisions, None);
        assert_eq!(legacy.number_notation, "Auto");
        assert_eq!(legacy.scientific_threshold, 5);
        assert_eq!(legacy.legend_font_size, 11.0);
        assert_eq!(legacy.legend_opacity, 0.9);
        assert!(legacy.legend_show_border);
        assert_eq!(legacy.legend_border_color, None);
        assert_eq!(legacy.legend_background_color, None);
        assert!(!legacy.legend_bold);
    }

    #[test]
    fn test_legend_bold_migrates_to_false() {
        // Pre-Step-D bundles carry no legend_bold field.
        let legacy: GraphProperties = serde_json::from_str(
            r#"{"x_min":null,"x_max":null,"y_min":null,"y_max":null,"x_visible":true,"y_visible":true,"x_scale":"Linear","y_scale":"Linear","x_label":"X","y_label":"Y","aspect_ratio":null,"show_grid":true,"show_legend":true,"legend_position":"Top Right"}"#,
        )
        .unwrap();
        assert!(!legacy.legend_bold);

        let fresh = GraphProperties::default();
        assert!(!fresh.legend_bold);
        assert_eq!(fresh.title_font_size, 18.0);
        assert_eq!(fresh.tick_font_size, 15.0);
    }

    #[test]
    fn test_legend_styling_migrate_with_defaults() {
        // Pre-Step-S bundles carry no legend styling fields; serde defaults
        // reproduce the historical fixed look (11pt, 90% panel, themed
        // border, themed panel background).
        let legacy: GraphProperties = serde_json::from_str(
            r#"{"x_min":null,"x_max":null,"y_min":null,"y_max":null,"x_visible":true,"y_visible":true,"x_scale":"Linear","y_scale":"Linear","x_label":"X","y_label":"Y","aspect_ratio":null,"show_grid":true,"show_legend":true,"legend_position":"Top Right"}"#,
        )
        .unwrap();
        assert_eq!(legacy.legend_font_size, 11.0);
        assert_eq!(legacy.legend_opacity, 0.9);
        assert!(legacy.legend_show_border);
        assert_eq!(legacy.legend_border_color, None);
        assert_eq!(legacy.legend_background_color, None);

        // Fresh graphs reproduce the same defaults.
        let fresh = GraphProperties::default();
        assert_eq!(fresh.legend_font_size, 11.0);
        assert_eq!(fresh.legend_opacity, 0.9);
        assert!(fresh.legend_show_border);
    }

    #[test]
    fn test_axis_divisions_and_notation_migrate_with_defaults() {
        // Pre-Step-T bundles carry none of these fields; the historical
        // 5-interval, Auto-threshold-at-1e5 rendering is reproduced.
        let legacy: GraphProperties = serde_json::from_str(
            r#"{"x_min":null,"x_max":null,"y_min":null,"y_max":null,"x_visible":true,"y_visible":true,"x_scale":"Linear","y_scale":"Linear","x_label":"X","y_label":"Y","aspect_ratio":null,"show_grid":true,"show_legend":true,"legend_position":"Top Right"}"#,
        )
        .unwrap();
        assert_eq!(legacy.x_divisions, None);
        assert_eq!(legacy.y_divisions, None);
        assert_eq!(legacy.x_subdivisions, None);
        assert_eq!(legacy.y_subdivisions, None);
        assert!(!legacy.show_minor_grid);
        assert_eq!(legacy.number_notation, "Auto");
        assert_eq!(legacy.scientific_threshold, 5);

        let fresh = GraphProperties::default();
        assert_eq!(fresh.x_divisions, None);
        assert_eq!(fresh.y_divisions, None);
        assert_eq!(fresh.x_subdivisions, None);
        assert_eq!(fresh.y_subdivisions, None);
        assert!(!fresh.show_minor_grid);
        assert_eq!(fresh.number_notation, "Auto");
        assert_eq!(fresh.scientific_threshold, 5);
    }

    #[test]
    fn test_graph_props_background_and_label_color_migration() {
        // Pre-Step-N bundles carry neither field; serde defaults leave both
        // None (painter resolves None to white chart / auto-contrast labels).
        let legacy: GraphProperties = serde_json::from_str(
            r#"{"x_min":null,"x_max":null,"y_min":null,"y_max":null,"x_visible":true,"y_visible":true,"x_scale":"Linear","y_scale":"Linear","x_label":"X","y_label":"Y","aspect_ratio":null,"show_grid":true,"show_legend":true,"legend_position":"Top Right"}"#,
        )
        .unwrap();
        assert_eq!(legacy.background_color, None);
        assert_eq!(legacy.label_color, None);

        // Fresh graphs use the fixed publication defaults for the white
        // chart page, so the inspector shows no reset affordance.
        let fresh = GraphProperties::default();
        assert_eq!(fresh.background_color.as_deref(), Some("#FFFFFF"));
        assert_eq!(fresh.grid_color.as_deref(), Some("#CBD5E1"));
        assert_eq!(fresh.axis_color.as_deref(), Some("#334155"));
        assert_eq!(fresh.label_color, None);
    }

    #[test]
    fn legacy_explicit_default_colors_migrate_to_current_defaults() {
        let mut graph = GraphProperties {
            grid_color: Some("#CACACA".to_string()),
            axis_color: Some("#000000".to_string()),
            background_color: Some("#FFFFFF".to_string()),
            ..Default::default()
        };
        graph.migrate_legacy_color_defaults();
        assert_eq!(graph.grid_color.as_deref(), Some("#CBD5E1"));
        assert_eq!(graph.axis_color.as_deref(), Some("#334155"));
        assert_eq!(graph.background_color.as_deref(), Some("#FFFFFF"));

        // Legacy bundles that predate the color fields follow the defaults.
        let mut missing = GraphProperties {
            grid_color: None,
            axis_color: None,
            background_color: None,
            ..Default::default()
        };
        missing.migrate_legacy_color_defaults();
        assert_eq!(missing.grid_color.as_deref(), Some("#CBD5E1"));
        assert_eq!(missing.axis_color.as_deref(), Some("#334155"));
        assert_eq!(missing.background_color.as_deref(), Some("#FFFFFF"));

        // User-chosen colors must survive the migration.
        let mut custom = GraphProperties {
            grid_color: Some("#FF0000".to_string()),
            axis_color: Some("#00FF00".to_string()),
            background_color: Some("#123456".to_string()),
            ..Default::default()
        };
        custom.migrate_legacy_color_defaults();
        assert_eq!(custom.grid_color.as_deref(), Some("#FF0000"));
        assert_eq!(custom.axis_color.as_deref(), Some("#00FF00"));
        assert_eq!(custom.background_color.as_deref(), Some("#123456"));
    }

    #[test]
    fn test_latex_flags_migrate_to_false() {
        // Pre-Step-R bundles carry no LaTeX flags; serde defaults keep the
        // toggles inactive so labels render exactly as before.
        let graph: GraphProperties = serde_json::from_str(
            r#"{"x_min":null,"x_max":null,"y_min":null,"y_max":null,"x_visible":true,"y_visible":true,"x_scale":"Linear","y_scale":"Linear","x_label":"X","y_label":"Y","aspect_ratio":null,"show_grid":true,"show_legend":true,"legend_position":"Top Right"}"#,
        )
        .unwrap();
        assert!(!graph.x_label_latex);
        assert!(!graph.y_label_latex);

        let table: TableProperties = serde_json::from_str(
            r##"{"legend_display_name":"Series","line_style":"Full","line_thickness":2.5,"line_visible":true,"marker_type":"Circle","marker_visible":false,"line_color":"#1F77B4","marker_color":"#000000"}"##,
        )
        .unwrap();
        assert!(!table.legend_latex);

        let function: FunctionProperties =
            serde_json::from_str(r#"{"equation":"x","legend_display_name":"f"}"#).unwrap();
        assert!(!function.legend_latex);
    }

    #[test]
    fn legacy_table_props_migrate_with_default_marker_size() {
        // Pre-Step-X bundles carry no marker_size field.
        let legacy: TableProperties = serde_json::from_str(
            r##"{"legend_display_name":"Series","line_style":"Full","line_thickness":2.5,"line_visible":true,"marker_type":"Circle","marker_visible":false,"line_color":"#1F77B4","marker_color":"#000000"}"##,
        )
        .unwrap();
        assert_eq!(legacy.marker_size, 4.0);
    }

    #[test]
    fn legacy_table_props_migrate_with_error_bar_defaults() {
        // Pre-Step-F bundles carry no error-bar fields.
        let legacy: TableProperties = serde_json::from_str(
            r##"{"legend_display_name":"Series","line_style":"Full","line_thickness":2.5,"line_visible":true,"marker_type":"Circle","marker_visible":false,"line_color":"#1F77B4","marker_color":"#000000"}"##,
        )
        .unwrap();
        assert!(legacy.show_error_bars);
        assert_eq!(legacy.error_bar_color, None);

        let fresh = TableProperties::default();
        assert!(fresh.show_error_bars);
        assert_eq!(fresh.error_bar_color, None);
    }

    #[test]
    fn legacy_table_props_migrate_with_empty_column_bindings() {
        // Pre-Step-F bundles carry no error_bindings or y_series_colors.
        let legacy: TableProperties = serde_json::from_str(
            r##"{"legend_display_name":"Series","line_style":"Full","line_thickness":2.5,"line_visible":true,"marker_type":"Circle","marker_visible":false,"line_color":"#1F77B4","marker_color":"#000000"}"##,
        )
        .unwrap();
        assert!(legacy.error_bindings.is_empty());
        assert!(legacy.y_series_colors.is_empty());

        let fresh = TableProperties::default();
        assert!(fresh.error_bindings.is_empty());
        assert!(fresh.y_series_colors.is_empty());

        // Round-trip explicit bindings / overrides.
        let mut props = TableProperties::default();
        props.error_bindings.push(ErrorColumnBinding {
            error_col: 3,
            mode: "Column".to_string(),
            target_col: Some(1),
        });
        props.y_series_colors.push(SeriesColorOverride {
            col_index: 2,
            color: "#FF7F0E".to_string(),
        });
        let json = serde_json::to_string(&props).unwrap();
        let decoded: TableProperties = serde_json::from_str(&json).unwrap();
        assert_eq!(decoded.error_bindings.len(), 1);
        assert_eq!(decoded.error_bindings[0].error_col, 3);
        assert_eq!(decoded.error_bindings[0].mode, "Column");
        assert_eq!(decoded.error_bindings[0].target_col, Some(1));
        assert_eq!(decoded.y_series_colors.len(), 1);
        assert_eq!(decoded.y_series_colors[0].col_index, 2);
        assert_eq!(decoded.y_series_colors[0].color, "#FF7F0E");
    }

    #[test]
    fn legacy_function_props_migrate_with_defaults() {
        // Pre-Step-4 bundles stored only {"equation": ...}.
        let legacy: FunctionProperties = serde_json::from_str(r#"{"equation":"x"}"#).unwrap();
        assert_eq!(legacy.equation, "x");
        assert_eq!(legacy.legend_display_name, "Series");
        assert_eq!(legacy.x_min, Some(-10.0));
        assert_eq!(legacy.x_max, Some(10.0));
        assert_eq!(legacy.num_samples, 1000);
        assert_eq!(legacy.line_color, "#FF7F0E");
    }

    #[test]
    fn test_default_aspect_ratio_is_4_3() {
        let fresh = GraphProperties::default();
        assert_eq!(fresh.aspect_ratio, Some(1.3333));

        // Legacy bundle with explicit null aspect ratio stays None (Free)
        let legacy: GraphProperties = serde_json::from_str(
            r#"{"x_min":null,"x_max":null,"y_min":null,"y_max":null,"x_visible":true,"y_visible":true,"x_scale":"Linear","y_scale":"Linear","x_label":"X","y_label":"Y","aspect_ratio":null,"show_grid":true,"show_legend":true,"legend_position":"Top Right"}"#,
        )
        .unwrap();
        assert_eq!(legacy.aspect_ratio, None);
    }

    #[test]
    fn phase8_chart_and_fill_props_migrate_with_defaults() {
        let graph: GraphProperties = serde_json::from_str(
            r#"{"x_min":null,"x_max":null,"y_min":null,"y_max":null,"x_visible":true,"y_visible":true,"x_scale":"Linear","y_scale":"Linear","x_label":"X","y_label":"Y","aspect_ratio":null,"show_grid":true,"show_legend":true,"legend_position":"Top Right"}"#,
        )
        .unwrap();
        assert_eq!(graph.chart_type, "XY");
        assert_eq!(graph.bar_orientation, "Vertical");
        assert_eq!(graph.bar_mode, "Grouped");
        assert_eq!(graph.bar_width, 0.72);
        assert_eq!(graph.bar_border_width, 0.0);
        assert!(!graph.bar_show_values);
        assert_eq!(graph.pie_donut_ratio, 0.0);
        assert_eq!(graph.pie_start_angle, -90.0);
        assert_eq!(graph.pie_label_mode, "Label + Percent");
        assert!(graph.pie_show_outline);
        assert_eq!(graph.pie_palette, "Tab10");

        let table: TableProperties = serde_json::from_str(
            r##"{"legend_display_name":"Series","line_style":"Full","line_thickness":2.5,"line_visible":true,"marker_type":"Circle","marker_visible":false,"line_color":"#1F77B4","marker_color":"#000000"}"##,
        )
        .unwrap();
        assert_eq!(table.series_type, "Auto");
        assert_eq!(table.bar_border_color, None);
        assert_eq!(table.bar_fill_opacity, 0.8);
        assert!(!table.fill_area);
        assert_eq!(table.fill_opacity, 0.25);
        assert_eq!(table.fill_color, None);
        assert!(table.slice_colors.is_empty());

        let function: FunctionProperties = serde_json::from_str(r#"{"equation":"x"}"#).unwrap();
        assert!(!function.fill_area);
        assert_eq!(function.fill_opacity, 0.25);
        assert_eq!(function.fill_color, None);

        // Fresh properties expose the same defaults.
        let fresh = GraphProperties::default();
        assert_eq!(fresh.chart_type, "XY");
        assert_eq!(fresh.pie_label_mode, "Label + Percent");
        assert_eq!(fresh.pie_palette, "Tab10");
        let fresh = TableProperties::default();
        assert_eq!(fresh.series_type, "Auto");
        assert_eq!(fresh.bar_fill_opacity, 0.8);
        assert_eq!(fresh.fill_opacity, 0.25);
        assert!(fresh.slice_colors.is_empty());
        let fresh = FunctionProperties::default();
        assert_eq!(fresh.fill_opacity, 0.25);
    }
}
