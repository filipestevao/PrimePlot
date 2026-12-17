// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Serialize, Deserialize)]
pub enum ColumnRole {
    X,
    Y,
    XError,
    YError,
    Text,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct DataColumn {
    pub name: String,
    pub role: ColumnRole,
    pub data: Vec<f64>,
    /// Raw text for `ColumnRole::Text` columns; empty for numeric columns.
    /// Length-aligned with `data`/`row_count()` so row counts stay stable.
    #[serde(default)]
    pub text_data: Vec<String>,
}

/// One surgical cell edit applied by [`DataTable::set_cells_batch`].
#[derive(Clone, Debug)]
pub struct CellPatch {
    pub row: usize,
    pub col: usize,
    pub numeric: f64,
    pub text: String,
}

/// Formats a numeric cell for a Text column. `NaN` becomes an empty cell;
/// finite values use the shortest round-trip representation.
fn format_text_value(v: f64) -> String {
    if v.is_nan() {
        String::new()
    } else if v.is_infinite() {
        if v.is_sign_positive() {
            "inf".to_string()
        } else {
            "-inf".to_string()
        }
    } else {
        format!("{v}")
    }
}

/// Parses a Text cell back into a number, accepting both decimal-separator
/// conventions. Empty or non-numeric text becomes `NaN`.
fn parse_text_value(raw: &str) -> f64 {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return f64::NAN;
    }
    let dot_pos = trimmed.find('.');
    let comma_pos = trimmed.find(',');
    let normalised: String = match (comma_pos, dot_pos) {
        (Some(ci), Some(di)) => {
            if ci < di {
                trimmed.replace(',', "")
            } else {
                trimmed.replace('.', "").replace(',', ".")
            }
        }
        (Some(_), None) => trimmed.replace(',', "."),
        _ => trimmed.to_string(),
    };
    normalised.parse::<f64>().unwrap_or(f64::NAN)
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct DataTable {
    pub id: String,
    pub name: String,
    pub columns: Vec<DataColumn>,
}

impl DataTable {
    pub fn new(id: &str, name: &str) -> Self {
        Self {
            id: id.to_string(),
            name: name.to_string(),
            columns: Vec::new(),
        }
    }

    pub fn add_column(&mut self, col: DataColumn) {
        self.columns.push(col);
    }

    pub fn row_count(&self) -> usize {
        self.columns
            .iter()
            .map(|c| c.data.len().max(c.text_data.len()))
            .max()
            .unwrap_or(0)
    }

    /// Extends every column with `NaN` to reach `row_count` rows total
    /// (also normalizes ragged columns up to the longest one first).
    pub fn add_rows(&mut self, count: usize) {
        let target = self.row_count().saturating_add(count);
        for col in &mut self.columns {
            col.data.resize(target, f64::NAN);
            if matches!(col.role, ColumnRole::Text) || !col.text_data.is_empty() {
                col.text_data.resize(target, String::new());
            }
        }
    }

    /// Ensures every column has at least `min_rows` materialized rows.
    /// Numeric vectors pad with `NaN`; Text columns (and numeric columns that
    /// already carry labels) pad with empty strings.
    pub fn ensure_row_count(&mut self, min_rows: usize) {
        if min_rows == 0 {
            return;
        }
        for col in &mut self.columns {
            if col.data.len() < min_rows {
                col.data.resize(min_rows, f64::NAN);
            }
            if (matches!(col.role, ColumnRole::Text) || !col.text_data.is_empty())
                && col.text_data.len() < min_rows
            {
                col.text_data.resize(min_rows, String::new());
            }
        }
    }

    /// Writes one cell, growing every column uniformly when `row` is past the
    /// materialized grid. Text columns store the raw label (and derive the
    /// numeric side from it); numeric columns clear any stale label.
    pub fn set_cell(
        &mut self,
        row: usize,
        col: usize,
        numeric: f64,
        text: String,
    ) -> Result<(), String> {
        if col >= self.columns.len() {
            return Err(format!("column index {col} out of range"));
        }
        self.ensure_row_count(row.saturating_add(1));
        self.write_cell(row, col, numeric, text);
        Ok(())
    }

    fn write_cell(&mut self, row: usize, col: usize, numeric: f64, text: String) {
        let column = &mut self.columns[col];
        if matches!(column.role, ColumnRole::Text) {
            column.text_data[row] = text.clone();
            column.data[row] = parse_text_value(&text);
        } else {
            column.data[row] = numeric;
            if row < column.text_data.len() {
                column.text_data[row].clear();
            }
        }
    }

    /// Applies a batch of cell edits atomically. Validates every column
    /// before mutating anything, then grows the grid once to the highest
    /// patched row.
    pub fn set_cells_batch(&mut self, patches: &[CellPatch]) -> Result<(), String> {
        if patches.is_empty() {
            return Ok(());
        }
        for patch in patches {
            if patch.col >= self.columns.len() {
                return Err(format!("column index {} out of range", patch.col));
            }
        }
        let max_row = patches.iter().map(|p| p.row).max().unwrap_or(0);
        self.ensure_row_count(max_row.saturating_add(1));
        for patch in patches {
            self.write_cell(patch.row, patch.col, patch.numeric, patch.text.clone());
        }
        Ok(())
    }

    /// Clears a rectangular range to empty cells (`NaN` / `""`). Bounds are
    /// clamped to the materialized grid; clearing never grows the table.
    pub fn clear_range(
        &mut self,
        row_start: usize,
        row_end: usize,
        col_start: usize,
        col_end: usize,
    ) -> Result<(), String> {
        if self.columns.is_empty()
            || row_start > row_end
            || col_start > col_end
            || row_start >= self.row_count()
            || col_start >= self.columns.len()
        {
            return Ok(());
        }
        let last_row = row_end.min(self.row_count() - 1);
        let last_col = col_end.min(self.columns.len() - 1);
        for column in &mut self.columns[col_start..=last_col] {
            for row in row_start..=last_row {
                if row < column.data.len() {
                    column.data[row] = f64::NAN;
                }
                if row < column.text_data.len() {
                    column.text_data[row].clear();
                }
            }
        }
        Ok(())
    }

    /// Inserts `count` blank rows at `at_row`, shifting later rows down.
    /// Inserting past the materialized grid first pads the preceding rows so
    /// the table keeps a uniform length.
    pub fn insert_rows(&mut self, at_row: usize, count: usize) -> Result<(), String> {
        if count == 0 || self.columns.is_empty() {
            return Ok(());
        }
        self.ensure_row_count(at_row);
        for column in &mut self.columns {
            column
                .data
                .splice(at_row..at_row, std::iter::repeat(f64::NAN).take(count));
            if matches!(column.role, ColumnRole::Text) || !column.text_data.is_empty() {
                column
                    .text_data
                    .splice(at_row..at_row, std::iter::repeat(String::new()).take(count));
            }
        }
        Ok(())
    }

    /// Deletes rows by index. Duplicates and out-of-range indices are
    /// ignored; every column's numeric and text vectors stay in lockstep.
    pub fn delete_rows(&mut self, mut indices: Vec<usize>) -> Result<(), String> {
        indices.sort_unstable();
        indices.dedup();
        let rows = self.row_count();
        indices.retain(|&index| index < rows);
        if indices.is_empty() {
            return Ok(());
        }
        for column in &mut self.columns {
            for &index in indices.iter().rev() {
                if index < column.data.len() {
                    column.data.remove(index);
                }
                if index < column.text_data.len() {
                    column.text_data.remove(index);
                }
            }
        }
        Ok(())
    }

    /// Inserts a pre-built column at `at_col` (`<= columns.len()`).
    pub fn insert_column(&mut self, at_col: usize, column: DataColumn) -> Result<(), String> {
        if at_col > self.columns.len() {
            return Err(format!("column index {at_col} out of range"));
        }
        self.columns.insert(at_col, column);
        Ok(())
    }

    /// Removes multiple columns while preserving the last-Y and last-X
    /// invariants. Validation happens before any mutation, so a failed
    /// multi-delete leaves the table untouched.
    pub fn remove_columns(&mut self, mut indices: Vec<usize>) -> Result<(), String> {
        if indices.is_empty() {
            return Ok(());
        }
        indices.sort_unstable();
        indices.dedup();
        if let Some(&bad) = indices.iter().find(|&&index| index >= self.columns.len()) {
            return Err(format!("column index {bad} out of range"));
        }
        let remaining: Vec<&DataColumn> = self
            .columns
            .iter()
            .enumerate()
            .filter(|(index, _)| !indices.contains(index))
            .map(|(_, column)| column)
            .collect();
        let has_text = remaining.iter().any(|c| matches!(c.role, ColumnRole::Text));
        let has_x = remaining.iter().any(|c| matches!(c.role, ColumnRole::X));
        let has_y = remaining.iter().any(|c| matches!(c.role, ColumnRole::Y));
        let had_text = self
            .columns
            .iter()
            .any(|c| matches!(c.role, ColumnRole::Text));
        if !has_y || (!has_x && !has_text && !had_text) {
            return Err("cannot remove the last X or Y column".to_string());
        }
        for &index in indices.iter().rev() {
            self.columns.remove(index);
        }
        Ok(())
    }

    /// Sorts all columns in lockstep by `col_index`. Numeric `NaN` and empty
    /// Text values always sort to the bottom, independent of direction.
    pub fn sort_by_column(&mut self, col_index: usize, ascending: bool) -> Result<(), String> {
        if col_index >= self.columns.len() {
            return Err(format!("column index {col_index} out of range"));
        }
        let rows = self.row_count();
        if rows <= 1 {
            return Ok(());
        }
        self.ensure_row_count(rows);

        let is_text = matches!(self.columns[col_index].role, ColumnRole::Text);
        let mut indices: Vec<usize> = (0..rows).collect();
        if is_text {
            let values: Vec<String> = (0..rows)
                .map(|row| {
                    self.columns[col_index]
                        .text_data
                        .get(row)
                        .cloned()
                        .unwrap_or_default()
                })
                .collect();
            indices.sort_by(|&a, &b| {
                let a_value = values[a].trim();
                let b_value = values[b].trim();
                let a_empty = a_value.is_empty();
                let b_empty = b_value.is_empty();
                match (a_empty, b_empty) {
                    (true, true) => return a.cmp(&b),
                    (true, false) => return std::cmp::Ordering::Greater,
                    (false, true) => return std::cmp::Ordering::Less,
                    _ => {}
                }
                let primary = a_value.to_lowercase().cmp(&b_value.to_lowercase());
                let order = if primary == std::cmp::Ordering::Equal {
                    a_value.cmp(b_value)
                } else {
                    primary
                };
                let order = if ascending { order } else { order.reverse() };
                order.then_with(|| a.cmp(&b))
            });
        } else {
            let values: Vec<f64> = (0..rows)
                .map(|row| {
                    self.columns[col_index]
                        .data
                        .get(row)
                        .copied()
                        .unwrap_or(f64::NAN)
                })
                .collect();
            indices.sort_by(|&a, &b| {
                let a_value = values[a];
                let b_value = values[b];
                match (a_value.is_nan(), b_value.is_nan()) {
                    (true, true) => return a.cmp(&b),
                    (true, false) => return std::cmp::Ordering::Greater,
                    (false, true) => return std::cmp::Ordering::Less,
                    _ => {}
                }
                let order = a_value.total_cmp(&b_value);
                let order = if ascending { order } else { order.reverse() };
                order.then_with(|| a.cmp(&b))
            });
        }

        for column in &mut self.columns {
            if !column.data.is_empty() {
                let old = std::mem::take(&mut column.data);
                column.data = indices
                    .iter()
                    .filter_map(|&row| old.get(row).copied())
                    .collect();
            }
            if !column.text_data.is_empty() {
                let old = std::mem::take(&mut column.text_data);
                column.text_data = indices
                    .iter()
                    .filter_map(|&row| old.get(row).cloned())
                    .collect();
            }
        }
        Ok(())
    }

    pub fn remove_column(&mut self, index: usize) -> Result<(), String> {
        if index >= self.columns.len() {
            return Err(format!("column index {index} out of range"));
        }
        // Never strand a table without its last Y column. The last X is
        // only protected when no Text column exists, so categorical
        // `[Text, Y]` tables do not need a dummy numeric X column.
        let role = &self.columns[index].role;
        let has_text = self
            .columns
            .iter()
            .any(|c| matches!(c.role, ColumnRole::Text));
        let count_of_kind = self
            .columns
            .iter()
            .filter(|c| std::mem::discriminant(&c.role) == std::mem::discriminant(role))
            .count();
        let is_last_y = matches!(role, ColumnRole::Y) && count_of_kind <= 1;
        let is_last_x = matches!(role, ColumnRole::X) && count_of_kind <= 1 && !has_text;
        if is_last_x || is_last_y {
            return Err("cannot remove the last X or Y column".to_string());
        }
        self.columns.remove(index);
        Ok(())
    }

    pub fn rename_column(&mut self, index: usize, new_name: &str) -> Result<(), String> {
        let name = new_name.trim();
        if name.is_empty() {
            return Err("column name must not be empty".to_string());
        }
        match self.columns.get_mut(index) {
            Some(col) => {
                col.name = name.to_string();
                Ok(())
            }
            None => Err(format!("column index {index} out of range")),
        }
    }

    pub fn set_column_role(&mut self, index: usize, role: ColumnRole) -> Result<(), String> {
        let target = self.row_count();
        let col = match self.columns.get_mut(index) {
            Some(col) => col,
            None => return Err(format!("column index {index} out of range")),
        };
        let was_text = matches!(col.role, ColumnRole::Text);
        let to_text = matches!(role, ColumnRole::Text);

        if to_text && !was_text {
            // Numeric -> Text: preserve the current numbers as labels.
            let needs_fill = col.text_data.len() != target
                || (col.text_data.iter().all(|s| s.is_empty())
                    && col.data.iter().any(|v| !v.is_nan()));
            if needs_fill {
                let mut texts = Vec::with_capacity(target);
                for i in 0..target {
                    texts.push(
                        col.data
                            .get(i)
                            .copied()
                            .map(format_text_value)
                            .unwrap_or_default(),
                    );
                }
                col.text_data = texts;
            }
            if col.data.len() < target {
                col.data.resize(target, f64::NAN);
            }
        } else if was_text && !to_text {
            // Text -> numeric: parse labels back into numbers. Non-numeric
            // labels become NaN, but `text_data` is kept so toggling back
            // restores the original labels.
            let mut data = Vec::with_capacity(target);
            for i in 0..target {
                data.push(parse_text_value(
                    col.text_data.get(i).map(String::as_str).unwrap_or(""),
                ));
            }
            col.data = data;
            if col.text_data.len() < target {
                col.text_data.resize(target, String::new());
            }
        }

        col.role = role;
        Ok(())
    }

    pub fn move_column(&mut self, from: usize, to: usize) -> Result<(), String> {
        let len = self.columns.len();
        if from >= len || to >= len {
            return Err(format!("column move {from} -> {to} out of range"));
        }
        if from == to {
            return Ok(());
        }
        let col = self.columns.remove(from);
        self.columns.insert(to, col);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn two_col_table() -> DataTable {
        let mut t = DataTable::new("t1", "Sample");
        t.add_column(DataColumn {
            name: "X".to_string(),
            role: ColumnRole::X,
            data: vec![1.0, 2.0],
            text_data: Vec::new(),
        });
        t.add_column(DataColumn {
            name: "Y".to_string(),
            role: ColumnRole::Y,
            data: vec![3.0, 4.0],
            text_data: Vec::new(),
        });
        t
    }

    #[test]
    fn guards_last_x_and_y() {
        let mut t = two_col_table();
        assert!(t.remove_column(0).is_err());
        assert!(t.remove_column(1).is_err());
        t.add_column(DataColumn {
            name: "Y2".to_string(),
            role: ColumnRole::Y,
            data: vec![5.0, 6.0],
            text_data: Vec::new(),
        });
        assert!(t.remove_column(2).is_ok());
        assert_eq!(t.columns.len(), 2);
    }

    #[test]
    fn add_rows_pads_ragged_columns() {
        let mut t = two_col_table();
        // Simulate raggedness, then grow: all columns reach the new total.
        t.columns[1].data.push(5.0);
        t.add_rows(2);
        assert_eq!(t.columns[0].data.len(), 5);
        assert_eq!(t.columns[1].data.len(), 5);
        assert!(t.columns[0].data[2].is_nan());
        assert_eq!(t.row_count(), 5);
    }

    #[test]
    fn text_columns_align_rows_and_round_trip_roles() {
        let mut t = DataTable::new("text_1", "Text");
        t.add_column(DataColumn {
            name: "Category".to_string(),
            role: ColumnRole::Text,
            data: vec![f64::NAN, f64::NAN],
            text_data: vec!["Apples".to_string(), "Cherries".to_string()],
        });
        t.add_column(DataColumn {
            name: "Value".to_string(),
            role: ColumnRole::Y,
            data: vec![12.0, 7.0],
            text_data: Vec::new(),
        });
        assert_eq!(t.row_count(), 2);

        t.add_rows(1);
        assert_eq!(t.row_count(), 3);
        assert_eq!(t.columns[0].text_data, vec!["Apples", "Cherries", ""]);
        assert!(t.columns[0].data[2].is_nan());
        assert!(t.columns[1].data[2].is_nan());

        // Remove the last X is allowed because a Text column exists.
        t.add_column(DataColumn {
            name: "Ignored".to_string(),
            role: ColumnRole::X,
            data: vec![0.0, 1.0, 2.0],
            text_data: Vec::new(),
        });
        assert!(t.remove_column(2).is_ok());
        // The last Y stays protected.
        assert!(t.remove_column(1).is_err());
    }

    #[test]
    fn numeric_text_role_conversion_preserves_values() {
        let mut t = DataTable::new("conv_1", "Convert");
        t.add_column(DataColumn {
            name: "N".to_string(),
            role: ColumnRole::Y,
            data: vec![1.5, 2.0, f64::NAN],
            text_data: Vec::new(),
        });

        t.set_column_role(0, ColumnRole::Text).unwrap();
        assert!(matches!(t.columns[0].role, ColumnRole::Text));
        assert_eq!(t.columns[0].text_data, vec!["1.5", "2", ""]);
        assert_eq!(t.columns[0].data.len(), 3);

        // Edit one label, then convert back to numeric.
        t.columns[0].text_data[1] = "3,5".to_string();
        t.set_column_role(0, ColumnRole::Y).unwrap();
        assert!(matches!(t.columns[0].role, ColumnRole::Y));
        assert_eq!(t.columns[0].data[0], 1.5);
        assert_eq!(t.columns[0].data[1], 3.5);
        assert!(t.columns[0].data[2].is_nan());
        // Labels survive so another switch back to Text is lossless.
        assert_eq!(t.columns[0].text_data[0], "1.5");
        assert_eq!(t.columns[0].text_data[1], "3,5");
    }

    #[test]
    fn data_column_text_data_defaults_for_legacy_json() {
        let col: DataColumn =
            serde_json::from_str(r#"{"name":"X","role":"X","data":[1.0,2.0]}"#).unwrap();
        assert!(col.text_data.is_empty());
    }

    #[test]
    fn rename_move_role_round_trip() {
        let mut t = two_col_table();
        assert!(t.rename_column(0, "  ").is_err());
        t.rename_column(0, "Pos").unwrap();
        assert_eq!(t.columns[0].name, "Pos");
        t.set_column_role(1, ColumnRole::YError).unwrap();
        assert!(matches!(t.columns[1].role, ColumnRole::YError));
        t.move_column(0, 1).unwrap();
        assert_eq!(t.columns[0].name, "Y");
        assert!(t.move_column(0, 9).is_err());
    }

    fn text_table() -> DataTable {
        let mut t = DataTable::new("txt", "Text");
        t.add_column(DataColumn {
            name: "Label".to_string(),
            role: ColumnRole::Text,
            data: vec![f64::NAN, f64::NAN, f64::NAN],
            text_data: vec!["beta".to_string(), String::new(), "Alpha".to_string()],
        });
        t.add_column(DataColumn {
            name: "Value".to_string(),
            role: ColumnRole::Y,
            data: vec![20.0, 10.0, 30.0],
            text_data: Vec::new(),
        });
        t
    }

    #[test]
    fn ensure_row_count_pads_numeric_and_text_columns() {
        let mut t = two_col_table();
        t.ensure_row_count(4);
        assert_eq!(t.row_count(), 4);
        assert!(t.columns.iter().all(|c| c.data.len() == 4));
        assert!(t.columns[0].data[2].is_nan());
        assert!(t.columns[0].data[3].is_nan());

        let mut text = text_table();
        text.ensure_row_count(5);
        assert_eq!(text.row_count(), 5);
        assert_eq!(text.columns[0].text_data.len(), 5);
        assert_eq!(text.columns[0].text_data[4], "");
        assert_eq!(text.columns[1].data.len(), 5);
        assert!(text.columns[1].data[4].is_nan());
    }

    #[test]
    fn set_cell_grows_grid_and_updates_text_columns() {
        let mut t = two_col_table();
        t.set_cell(3, 1, 9.5, String::new()).unwrap();
        assert_eq!(t.row_count(), 4);
        assert_eq!(t.columns[1].data[3], 9.5);
        assert!(t.columns[0].data[3].is_nan());
        assert!(t.set_cell(0, 9, 1.0, String::new()).is_err());

        let mut text = text_table();
        text.set_cell(1, 0, f64::NAN, "Cherries".to_string())
            .unwrap();
        assert_eq!(text.columns[0].text_data[1], "Cherries");
        text.set_cell(2, 0, f64::NAN, "3,5".to_string()).unwrap();
        assert_eq!(text.columns[0].text_data[2], "3,5");
        assert_eq!(text.columns[0].data[2], 3.5);

        text.set_cell(0, 0, f64::NAN, String::new()).unwrap();
        assert_eq!(text.columns[0].text_data[0], "");
        assert!(text.columns[0].data[0].is_nan());
    }

    #[test]
    fn set_cells_batch_is_atomic_and_grows_once() {
        let mut t = two_col_table();
        let patches = vec![
            CellPatch {
                row: 3,
                col: 1,
                numeric: 9.0,
                text: String::new(),
            },
            CellPatch {
                row: 0,
                col: 0,
                numeric: 1.5,
                text: String::new(),
            },
        ];
        t.set_cells_batch(&patches).unwrap();
        assert_eq!(t.row_count(), 4);
        assert_eq!(t.columns[0].data[0], 1.5);
        assert_eq!(t.columns[1].data[3], 9.0);
        assert!(t.columns[0].data[3].is_nan());

        let before_len = t.columns[0].data.len();
        let before_value = t.columns[0].data[0];
        let bad = vec![
            CellPatch {
                row: 7,
                col: 0,
                numeric: 42.0,
                text: String::new(),
            },
            CellPatch {
                row: 7,
                col: 99,
                numeric: 1.0,
                text: String::new(),
            },
        ];
        assert!(t.set_cells_batch(&bad).is_err());
        assert_eq!(t.columns[0].data.len(), before_len);
        assert_eq!(t.columns[0].data[0], before_value);
        assert!(t.set_cells_batch(&[]).is_ok());
    }

    #[test]
    fn clear_range_clamps_and_empties_both_representations() {
        let mut t = text_table();
        t.columns[0].text_data[1] = "ignored".to_string();
        t.clear_range(1, 99, 0, 99).unwrap();
        assert!(t.columns[0].data[1].is_nan());
        assert_eq!(t.columns[0].text_data[1], "");
        assert!(t.columns[1].data[1].is_nan());
        assert_eq!(t.columns[0].text_data[0], "beta");

        // Reversed/out-of-bounds ranges are safe no-ops.
        assert!(t.clear_range(2, 1, 0, 0).is_ok());
        assert!(t.clear_range(99, 100, 0, 0).is_ok());
        assert!(t.clear_range(0, 0, 99, 100).is_ok());
    }

    #[test]
    fn insert_rows_keeps_columns_in_lockstep() {
        let mut t = text_table();
        t.insert_rows(1, 2).unwrap();
        assert_eq!(t.row_count(), 5);
        assert_eq!(t.columns[0].data.len(), 5);
        assert_eq!(t.columns[0].text_data.len(), 5);
        assert_eq!(t.columns[0].text_data, vec!["beta", "", "", "", "Alpha"]);
        assert_eq!(t.columns[1].data[0], 20.0);
        assert!(t.columns[1].data[1].is_nan());
        assert!(t.columns[1].data[2].is_nan());
        assert_eq!(t.columns[1].data[3], 10.0);
        assert_eq!(t.columns[1].data[4], 30.0);
        // Inserting at the end appends blank rows.
        t.insert_rows(5, 1).unwrap();
        assert_eq!(t.row_count(), 6);
        assert!(t.columns[1].data[5].is_nan());
        t.insert_rows(0, 0).unwrap();
        assert_eq!(t.row_count(), 6);

        // Inserting beyond the materialized grid pads the gap first.
        let mut gap = text_table();
        gap.insert_rows(5, 1).unwrap();
        assert_eq!(gap.row_count(), 6);
        assert_eq!(gap.columns[0].text_data.len(), 6);
        assert_eq!(gap.columns[0].text_data[3], "");
        assert_eq!(gap.columns[0].text_data[5], "");
    }

    #[test]
    fn delete_rows_dedupes_and_ignores_out_of_bounds() {
        let mut t = text_table();
        t.delete_rows(vec![0, 2, 2, 99]).unwrap();
        assert_eq!(t.row_count(), 1);
        assert_eq!(t.columns[0].text_data, vec![""]);
        assert_eq!(t.columns[1].data, vec![10.0]);
        t.delete_rows(vec![5]).unwrap();
        assert_eq!(t.row_count(), 1);
    }

    #[test]
    fn insert_column_validates_position() {
        let mut t = two_col_table();
        t.insert_column(
            1,
            DataColumn {
                name: "Err".to_string(),
                role: ColumnRole::YError,
                data: vec![0.5, 0.5],
                text_data: Vec::new(),
            },
        )
        .unwrap();
        assert_eq!(t.columns[1].name, "Err");
        assert!(matches!(t.columns[1].role, ColumnRole::YError));
        assert_eq!(t.columns[2].name, "Y");
        t.insert_column(
            3,
            DataColumn {
                name: "T".to_string(),
                role: ColumnRole::Text,
                data: Vec::new(),
                text_data: Vec::new(),
            },
        )
        .unwrap();
        assert_eq!(t.columns.len(), 4);
        assert!(
            t.insert_column(
                9,
                DataColumn {
                    name: "Bad".to_string(),
                    role: ColumnRole::Y,
                    data: Vec::new(),
                    text_data: Vec::new(),
                },
            )
            .is_err()
        );
    }

    #[test]
    fn remove_columns_guards_before_mutating() {
        let mut t = two_col_table();
        t.add_column(DataColumn {
            name: "Y2".to_string(),
            role: ColumnRole::Y,
            data: vec![5.0, 6.0],
            text_data: Vec::new(),
        });
        // Removing the only X while no Text column exists is refused and the
        // table stays untouched.
        assert!(t.remove_columns(vec![0, 2]).is_err());
        assert_eq!(t.columns.len(), 3);
        assert_eq!(t.columns[0].name, "X");

        t.remove_columns(vec![2]).unwrap();
        assert_eq!(t.columns.len(), 2);
        // The last Y and the last X stay protected.
        assert!(t.remove_columns(vec![1]).is_err());
        assert!(t.remove_columns(vec![0]).is_err());
        assert!(t.remove_columns(vec![5]).is_err());
        assert_eq!(t.columns.len(), 2);
        assert!(t.remove_columns(Vec::new()).is_ok());
        assert_eq!(t.columns.len(), 2);
    }

    #[test]
    fn remove_columns_allows_last_x_with_text_column() {
        let mut t = text_table();
        t.add_column(DataColumn {
            name: "X".to_string(),
            role: ColumnRole::X,
            data: vec![1.0, 2.0, 3.0],
            text_data: Vec::new(),
        });
        t.remove_columns(vec![2]).unwrap();
        assert_eq!(t.columns.len(), 2);
        assert!(t.columns.iter().all(|c| !matches!(c.role, ColumnRole::X)));
    }

    #[test]
    fn remove_columns_single_matches_remove_column_text_removal() {
        let mut t = text_table();
        t.remove_columns(vec![0]).unwrap();
        assert_eq!(t.columns.len(), 1);
        assert!(matches!(t.columns[0].role, ColumnRole::Y));
    }

    #[test]
    fn sort_by_column_moves_nan_to_bottom_in_both_directions() {
        let mut t = DataTable::new("sort", "Sort");
        t.add_column(DataColumn {
            name: "X".to_string(),
            role: ColumnRole::X,
            data: vec![3.0, f64::NAN, 1.0, 2.0],
            text_data: Vec::new(),
        });
        t.add_column(DataColumn {
            name: "Y".to_string(),
            role: ColumnRole::Y,
            data: vec![30.0, 40.0, 10.0, 20.0],
            text_data: Vec::new(),
        });

        t.sort_by_column(0, true).unwrap();
        assert_eq!(t.columns[0].data[..3], [1.0, 2.0, 3.0]);
        assert!(t.columns[0].data[3].is_nan());
        assert_eq!(t.columns[1].data, vec![10.0, 20.0, 30.0, 40.0]);

        t.sort_by_column(0, false).unwrap();
        assert_eq!(t.columns[0].data[..3], [3.0, 2.0, 1.0]);
        assert!(t.columns[0].data[3].is_nan());
        assert_eq!(t.columns[1].data, vec![30.0, 20.0, 10.0, 40.0]);
        assert!(t.sort_by_column(9, true).is_err());
    }

    #[test]
    fn sort_by_text_column_is_case_insensitive_with_empty_last() {
        let mut t = text_table();
        t.sort_by_column(0, true).unwrap();
        assert_eq!(t.columns[0].text_data, vec!["Alpha", "beta", ""]);
        assert_eq!(t.columns[1].data, vec![30.0, 20.0, 10.0]);

        let mut t = text_table();
        t.sort_by_column(0, false).unwrap();
        assert_eq!(t.columns[0].text_data, vec!["beta", "Alpha", ""]);
        assert_eq!(t.columns[1].data, vec![20.0, 30.0, 10.0]);
    }
}
