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
}
