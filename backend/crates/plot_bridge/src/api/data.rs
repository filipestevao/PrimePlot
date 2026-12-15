// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

use core_math::{generate_scientific_dataset, Point2D as CorePoint2D};
use data_engine::table::{ColumnRole, DataColumn, DataTable as EngineDataTable};
use flutter_rust_bridge::frb;

/// A simple DTO for passing 2D points to Flutter.
/// Using #[frb(dart_metadata=...)] if we needed specific Dart names, but simple structs map cleanly.
#[derive(Clone, Debug)]
pub struct Point2D {
    pub x: f64,
    pub y: f64,
}

impl From<CorePoint2D> for Point2D {
    fn from(core_point: CorePoint2D) -> Self {
        Self {
            x: core_point.x,
            y: core_point.y,
        }
    }
}

/// DTOs for Table Data
#[derive(Clone, Debug)]
pub enum DTOColumnRole {
    X,
    Y,
    XError,
    YError,
    Text,
}

impl From<ColumnRole> for DTOColumnRole {
    fn from(role: ColumnRole) -> Self {
        match role {
            ColumnRole::X => DTOColumnRole::X,
            ColumnRole::Y => DTOColumnRole::Y,
            ColumnRole::XError => DTOColumnRole::XError,
            ColumnRole::YError => DTOColumnRole::YError,
            ColumnRole::Text => DTOColumnRole::Text,
        }
    }
}

#[derive(Clone, Debug)]
pub struct DTODataColumn {
    pub name: String,
    pub role: DTOColumnRole,
    /// f64::NAN encodes an empty numeric cell. The Flutter side checks
    /// `value.isNaN`.
    pub data: Vec<f64>,
    /// Raw labels for `DTOColumnRole::Text` columns; empty for numeric ones.
    pub text_data: Vec<String>,
}

impl From<DataColumn> for DTODataColumn {
    fn from(col: DataColumn) -> Self {
        Self {
            name: col.name,
            role: col.role.into(),
            data: col.data,
            text_data: col.text_data,
        }
    }
}

#[derive(Clone, Debug)]
pub struct DTODataTable {
    pub id: String,
    pub name: String,
    pub columns: Vec<DTODataColumn>,
}

/// One surgical cell edit used by the spreadsheet batch endpoints.
#[derive(Clone, Debug)]
pub struct DTOCellPatch {
    pub row: usize,
    pub col: usize,
    pub numeric: f64,
    pub text: String,
}

impl From<EngineDataTable> for DTODataTable {
    fn from(table: EngineDataTable) -> Self {
        Self {
            id: table.id,
            name: table.name,
            columns: table.columns.into_iter().map(|c| c.into()).collect(),
        }
    }
}

/// Fetches a high-performance mock scientific dataset from the core math engine.
#[frb(sync)]
pub fn get_mock_scientific_data(num_points: usize) -> Vec<Point2D> {
    let core_data = generate_scientific_dataset(num_points);
    core_data.into_iter().map(|p| p.into()).collect()
}

// ---------------------------------------------------------------------------
// Empty table – application startup state
// ---------------------------------------------------------------------------

/// Returns an empty two-column table (Position/X, Intensity/Y) with zero rows.
/// This is the canonical starting state of the application.
#[frb(sync)]
pub fn get_empty_table_data() -> DTODataTable {
    let mut table = EngineDataTable::new("table_1", "Untitled");
    table.add_column(DataColumn {
        name: "Col 1".to_string(),
        role: ColumnRole::X,
        data: Vec::new(),
        text_data: Vec::new(),
    });
    table.add_column(DataColumn {
        name: "Col 2".to_string(),
        role: ColumnRole::Y,
        data: Vec::new(),
        text_data: Vec::new(),
    });
    table.into()
}

/// Returns a new blank table with `col_count` columns and `row_count` rows.
/// Every cell is initialised to f64::NAN (empty sentinel).
/// Column 0 gets role X; all others get role Y.
#[frb(sync)]
pub fn get_new_table_data(row_count: usize, col_count: usize) -> DTODataTable {
    let mut table = EngineDataTable::new("table_001", "Untitled");
    for i in 0..col_count {
        let role = if i == 0 { ColumnRole::X } else { ColumnRole::Y };
        let name = format!("Col {}", i + 1);
        table.add_column(DataColumn {
            name,
            role,
            data: vec![f64::NAN; row_count],
            text_data: Vec::new(),
        });
    }
    table.into()
}

/// Compat alias – kept so the existing frb_generated.rs glue compiles until
/// `flutter_rust_bridge_codegen generate` is re-run.
#[frb(sync)]
pub fn get_initial_table_data() -> DTODataTable {
    get_empty_table_data()
}

// ---------------------------------------------------------------------------
// Clipboard paste parser
// ---------------------------------------------------------------------------

/// Normalises a single cell string to f64.
///
/// Rules (in priority order):
///   1. Both ',' and '.' present → first occurrence is the thousands separator
///      (stripped), second is the decimal separator (replaced with '.').
///   2. Only ',' present → European decimal comma → replace with '.'.
///   3. Only '.' present → standard decimal point → parse as-is.
///   4. Neither → integer or empty string.
///   5. Empty string → f64::NAN (empty cell sentinel).
fn normalise_cell_opt(raw: &str) -> Option<f64> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }

    let dot_pos = trimmed.find('.');
    let comma_pos = trimmed.find(',');

    let normalised: String = match (comma_pos, dot_pos) {
        (Some(ci), Some(di)) => {
            // Both separators present: the one that appears first is thousands.
            if ci < di {
                // e.g. "1,234.56" – comma is thousands, dot is decimal
                trimmed.replace(',', "")
            } else {
                // e.g. "1.234,56" – dot is thousands, comma is decimal
                trimmed.replace('.', "").replace(',', ".")
            }
        }
        (Some(_), None) => {
            // Only comma: European decimal → "1,5" → "1.5"
            trimmed.replace(',', ".")
        }
        _ => {
            // Only dot or neither: standard format
            trimmed.to_string()
        }
    };

    normalised.parse::<f64>().ok()
}

fn normalise_cell(raw: &str) -> f64 {
    normalise_cell_opt(raw).unwrap_or(f64::NAN)
}

/// Returns `true` if all cells in a row are non-empty and non-numeric
/// (used for header detection).
fn row_is_header(cells: &[&str]) -> bool {
    cells.iter().all(|c| {
        let trimmed = c.trim();
        !trimmed.is_empty() && normalise_cell_opt(trimmed).is_none()
    })
}

/// Detects the column delimiter from the first data row.
fn detect_delimiter(line: &str) -> char {
    // Tab is the most common clipboard delimiter (spreadsheet default).
    if line.contains('\t') {
        return '\t';
    }
    if line.contains(';') {
        return ';';
    }
    // Comma only if dots are absent or rare (avoids breaking "1,5" decimals).
    if line.contains(',') && !line.contains('.') {
        return ',';
    }
    '\t' // fallback
}

/// Parses a raw clipboard string (TXT / CSV) into a DTODataTable.
///
/// - Blank cells become f64::NAN (empty cell sentinel).
/// - Decimal normalisation handles European and US formats automatically.
/// - If the first row is all non-numeric, it is treated as column headers.
/// - A column with any non-numeric non-empty cell becomes `Text`; its raw
///   values are stored in `text_data` (empty cells stay empty).
/// - Column roles: a leading `Text` column stays `Text` and numeric columns
///   become `Y`; otherwise col 0 → X, numeric columns → Y.
#[frb(sync)]
pub fn parse_clipboard_table(raw: String) -> DTODataTable {
    // Split into lines, strip trailing empty lines.
    let lines: Vec<&str> = raw
        .lines()
        .collect::<Vec<_>>()
        .into_iter()
        .rev()
        .skip_while(|l| l.trim().is_empty())
        .collect::<Vec<_>>()
        .into_iter()
        .rev()
        .collect();

    if lines.is_empty() {
        return get_empty_table_data();
    }

    let delimiter = detect_delimiter(lines[0]);

    // Split all lines into cells.
    let rows: Vec<Vec<&str>> = lines.iter().map(|l| l.split(delimiter).collect()).collect();

    // Determine column count (widest row).
    let col_count = rows.iter().map(|r| r.len()).max().unwrap_or(0);
    if col_count == 0 {
        return get_empty_table_data();
    }

    // Check for header row. A single all-text row is data, not a header.
    let (header_row, data_rows) = if rows.len() > 1 && row_is_header(&rows[0]) {
        (Some(&rows[0]), &rows[1..])
    } else {
        (None, &rows[..])
    };

    // Build column name list.
    let col_names: Vec<String> = (0..col_count)
        .map(|i| {
            header_row
                .and_then(|h| h.get(i))
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| format!("Col {}", i + 1))
        })
        .collect();

    // Detect text columns: any non-empty cell that does not parse as a
    // number makes the whole column Text.
    let mut text_flags = vec![false; col_count];
    for row in data_rows {
        for ci in 0..col_count {
            let cell = row.get(ci).copied().unwrap_or("").trim();
            if !cell.is_empty() && normalise_cell_opt(cell).is_none() {
                text_flags[ci] = true;
            }
        }
    }

    // Allocate data/text vectors and fill them in row order.
    let row_count = data_rows.len();
    let mut col_data: Vec<Vec<f64>> = vec![Vec::with_capacity(row_count); col_count];
    let mut col_text: Vec<Vec<String>> = vec![Vec::with_capacity(row_count); col_count];
    for row in data_rows {
        for ci in 0..col_count {
            let cell = row.get(ci).copied().unwrap_or("").trim();
            if text_flags[ci] {
                col_text[ci].push(cell.to_string());
                col_data[ci].push(f64::NAN);
            } else {
                col_data[ci].push(normalise_cell(cell));
            }
        }
    }

    // Assemble DTODataTable. A leading Text column keeps numeric columns as
    // Y (categorical `[Text, Y]` tables); otherwise col 0 is X.
    let mut table = EngineDataTable::new("table_001", "Untitled");
    for (i, name) in col_names.iter().enumerate() {
        let role = if i == 0 {
            if text_flags[0] {
                ColumnRole::Text
            } else {
                ColumnRole::X
            }
        } else if text_flags[i] {
            ColumnRole::Text
        } else {
            ColumnRole::Y
        };
        let text_data = if matches!(role, ColumnRole::Text) {
            col_text[i].clone()
        } else {
            Vec::new()
        };
        table.add_column(DataColumn {
            name: name.clone(),
            role,
            data: col_data[i].clone(),
            text_data,
        });
    }

    table.into()
}

// ---------------------------------------------------------------------------
// Scatter / Hide auto-rule
// ---------------------------------------------------------------------------

/// Returns `true` (Scatter enabled) when `row_count` ≤ 10, `false` (Hide) otherwise.
/// Rust is the single source of truth for this threshold rule.
#[frb(sync)]
pub fn apply_scatter_rule(row_count: usize) -> bool {
    row_count <= 10
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_text_category_columns_with_header() {
        let t = parse_clipboard_table(
            "Category\tValue\nApples\t12\nBananas\t19\nCherries\t7".to_string(),
        );
        assert_eq!(t.columns.len(), 2);
        assert_eq!(t.columns[0].name, "Category");
        assert!(matches!(t.columns[0].role, DTOColumnRole::Text));
        assert_eq!(
            t.columns[0].text_data,
            vec!["Apples", "Bananas", "Cherries"]
        );
        assert!(t.columns[0].data.iter().all(|v| v.is_nan()));
        assert!(matches!(t.columns[1].role, DTOColumnRole::Y));
        assert_eq!(t.columns[1].data, vec![12.0, 19.0, 7.0]);
        assert!(t.columns[1].text_data.is_empty());
    }

    #[test]
    fn parses_headerless_text_column_and_decimal_comma() {
        let t = parse_clipboard_table("Apples\t1,5\nBananas\t2,25".to_string());
        assert_eq!(t.columns[0].name, "Col 1");
        assert!(matches!(t.columns[0].role, DTOColumnRole::Text));
        assert_eq!(t.columns[0].text_data, vec!["Apples", "Bananas"]);
        assert!(matches!(t.columns[1].role, DTOColumnRole::Y));
        assert_eq!(t.columns[1].data, vec![1.5, 2.25]);
    }

    #[test]
    fn numeric_paste_keeps_xy_roles() {
        let t = parse_clipboard_table("X\tY\n0\t10\n1\t20".to_string());
        assert!(matches!(t.columns[0].role, DTOColumnRole::X));
        assert!(matches!(t.columns[1].role, DTOColumnRole::Y));
        assert_eq!(t.columns[0].data, vec![0.0, 1.0]);
        assert_eq!(t.columns[1].data, vec![10.0, 20.0]);
    }
}
