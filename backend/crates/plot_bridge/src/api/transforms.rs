// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

//! Column calculations & data transforms (Step C). Every endpoint mutates
//! `TABLE_STORE` in place and returns the updated table DTO; the Flutter
//! wrapper refreshes state + dirty flag. NaN cells propagate (stay NaN).

use crate::api::data::DTODataTable;
use data_engine::table::{ColumnRole as EngineColumnRole, DataColumn};

/// Per-column summary statistics (finite values only, except `nan_count`).
#[derive(Clone, Debug)]
pub struct ColumnStatistics {
    pub min: f64,
    pub max: f64,
    pub mean: f64,
    pub std_dev: f64,
    pub count: usize,
    pub nan_count: usize,
}

fn table_not_found(table_id: &str) -> String {
    format!("table '{table_id}' not found")
}

fn column_mut(
    table_id: &str,
    col_index: usize,
) -> Result<
    (
        std::sync::MutexGuard<
            'static,
            std::collections::HashMap<String, data_engine::table::DataTable>,
        >,
        usize,
    ),
    String,
> {
    let store = crate::api::project::lock_table_store();
    if !store.contains_key(table_id) {
        return Err(table_not_found(table_id));
    }
    let len = store.get(table_id).map(|t| t.columns.len()).unwrap_or(0);
    if col_index >= len {
        return Err(format!("column index {col_index} out of range"));
    }
    Ok((store, col_index))
}

fn ensure_numeric_column(table_id: &str, col_index: usize) -> Result<(), String> {
    let (store, idx) = column_mut(table_id, col_index)?;
    if matches!(
        store.get(table_id).unwrap().columns[idx].role,
        EngineColumnRole::Text
    ) {
        return Err("numeric transforms are disabled for Text columns".to_string());
    }
    Ok(())
}

fn stats_of(data: &[f64]) -> ColumnStatistics {
    let finite: Vec<f64> = data.iter().copied().filter(|v| v.is_finite()).collect();
    let nan_count = data.len() - finite.len();
    if finite.is_empty() {
        return ColumnStatistics {
            min: f64::NAN,
            max: f64::NAN,
            mean: f64::NAN,
            std_dev: f64::NAN,
            count: 0,
            nan_count,
        };
    }
    let count = finite.len();
    let min = finite.iter().copied().fold(f64::INFINITY, f64::min);
    let max = finite.iter().copied().fold(f64::NEG_INFINITY, f64::max);
    let mean = finite.iter().sum::<f64>() / count as f64;
    let var = finite.iter().map(|v| (v - mean).powi(2)).sum::<f64>() / count as f64;
    ColumnStatistics {
        min,
        max,
        mean,
        std_dev: var.sqrt(),
        count,
        nan_count,
    }
}

fn map_column(
    table_id: &str,
    col_index: usize,
    f: impl Fn(f64, usize) -> f64,
) -> Result<DTODataTable, String> {
    ensure_numeric_column(table_id, col_index)?;
    let (mut store, idx) = column_mut(table_id, col_index)?;
    let table = store.get_mut(table_id).unwrap();
    let col = &mut table.columns[idx];
    for (i, v) in col.data.iter_mut().enumerate() {
        // NaN stays NaN (f(NaN) would be NaN anyway; skip keeps intent clear).
        if v.is_nan() {
            continue;
        }
        let y = f(*v, i);
        *v = if y.is_finite() { y } else { f64::NAN };
    }
    Ok(table.clone().into())
}

/// `y_i = y_i + value`.
#[flutter_rust_bridge::frb(sync)]
pub fn column_add_scalar(
    table_id: String,
    col_index: usize,
    value: f64,
) -> Result<DTODataTable, String> {
    if !value.is_finite() {
        return Err("scalar must be finite".to_string());
    }
    map_column(&table_id, col_index, |y, _| y + value)
}

/// `y_i = y_i * value`.
#[flutter_rust_bridge::frb(sync)]
pub fn column_multiply_scalar(
    table_id: String,
    col_index: usize,
    value: f64,
) -> Result<DTODataTable, String> {
    if !value.is_finite() {
        return Err("scalar must be finite".to_string());
    }
    map_column(&table_id, col_index, |y, _| y * value)
}

/// Maps finite values to [0, 1]. Errors on empty/constant columns.
#[flutter_rust_bridge::frb(sync)]
pub fn column_normalize(table_id: String, col_index: usize) -> Result<DTODataTable, String> {
    ensure_numeric_column(&table_id, col_index)?;
    let (store, idx) = column_mut(&table_id, col_index)?;
    let data = store.get(&table_id).unwrap().columns[idx].data.clone();
    drop(store);
    let s = stats_of(&data);
    if s.count == 0 {
        return Err("column has no finite values".to_string());
    }
    if (s.max - s.min).abs() < f64::EPSILON {
        return Err("column is constant; cannot normalize".to_string());
    }
    map_column(&table_id, col_index, |y, _| (y - s.min) / (s.max - s.min))
}

/// Evaluates a `meval` expression per cell with `y` = current value and
/// `i` = row index (e.g. `"y / 1000"`, `"y - 273.15"`, `"log10(y)"`).
#[flutter_rust_bridge::frb(sync)]
pub fn column_apply_expression(
    table_id: String,
    col_index: usize,
    expr: String,
) -> Result<DTODataTable, String> {
    let parsed: meval::Expr = expr
        .trim()
        .parse()
        .map_err(|e| format!("parse error: {e}"))?;
    let func = parsed
        .bind2("y", "i")
        .map_err(|e| format!("bind error (use 'y' and 'i'): {e}"))?;
    map_column(&table_id, col_index, |y, i| func(y, i as f64))
}

/// First 5 transformed values without mutating (dialog live preview).
#[flutter_rust_bridge::frb(sync)]
pub fn preview_column_expression(
    table_id: String,
    col_index: usize,
    expr: String,
) -> Result<Vec<f64>, String> {
    ensure_numeric_column(&table_id, col_index)?;
    let (store, idx) = column_mut(&table_id, col_index)?;
    let data = store.get(&table_id).unwrap().columns[idx].data.clone();
    drop(store);
    let parsed: meval::Expr = expr
        .trim()
        .parse()
        .map_err(|e| format!("parse error: {e}"))?;
    let func = parsed
        .bind2("y", "i")
        .map_err(|e| format!("bind error (use 'y' and 'i'): {e}"))?;
    Ok(data
        .iter()
        .take(5)
        .enumerate()
        .map(|(i, &y)| {
            if y.is_nan() {
                return f64::NAN;
            }
            let r = func(y, i as f64);
            if r.is_finite() {
                r
            } else {
                f64::NAN
            }
        })
        .collect())
}

/// Fills the column with `linspace(start, end)` over the current row count.
#[flutter_rust_bridge::frb(sync)]
pub fn column_fill_linspace(
    table_id: String,
    col_index: usize,
    start: f64,
    end: f64,
) -> Result<DTODataTable, String> {
    if !start.is_finite() || !end.is_finite() {
        return Err("linspace bounds must be finite".to_string());
    }
    ensure_numeric_column(&table_id, col_index)?;
    let (mut store, idx) = column_mut(&table_id, col_index)?;
    let table = store.get_mut(&table_id).unwrap();
    let n = table.columns[idx].data.len();
    if n == 0 {
        return Err("column has no rows".to_string());
    }
    let col = &mut table.columns[idx];
    if n == 1 {
        col.data[0] = start;
    } else {
        for (i, v) in col.data.iter_mut().enumerate() {
            *v = start + (end - start) * i as f64 / (n - 1) as f64;
        }
    }
    Ok(table.clone().into())
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_column_statistics(
    table_id: String,
    col_index: usize,
) -> Result<ColumnStatistics, String> {
    let (store, idx) = column_mut(&table_id, col_index)?;
    let data = store.get(&table_id).unwrap().columns[idx].data.clone();
    Ok(stats_of(&data))
}

/// Per-series extents for the canvas statistics HUD.
#[derive(Clone, Debug)]
pub struct SeriesStatistics {
    pub table_id: String,
    pub name: String,
    pub min_x: f64,
    pub max_x: f64,
    pub min_y: f64,
    pub max_y: f64,
    pub n_points: usize,
}

/// Aggregates one entry per dataset under a graph, in tree order.
/// Curves with no finite XY pairs are skipped.
#[flutter_rust_bridge::frb(sync)]
pub fn get_graph_statistics(graph_id: String) -> Vec<SeriesStatistics> {
    use data_engine::table::ColumnRole as EngineColumnRole;

    let tree = crate::api::project::snapshot_tree_engine();
    let store = crate::api::project::lock_table_store();
    let mut out = Vec::new();

    enum XSource<'a> {
        Column(&'a [f64]),
        Index,
    }

    fn find<'a>(
        node: &'a data_engine::ProjectNode,
        target: &str,
    ) -> Option<&'a data_engine::ProjectNode> {
        if node.id == target {
            return Some(node);
        }
        for c in &node.children {
            if let Some(n) = find(c, target) {
                return Some(n);
            }
        }
        None
    }
    let graph = match find(&tree, &graph_id) {
        Some(g) => g,
        None => return out,
    };

    for child in &graph.children {
        if !matches!(child.node_type, data_engine::NodeType::Dataset) {
            continue;
        }
        let table = match store.get(&child.id) {
            Some(t) => t,
            None => continue,
        };
        let explicit_y: Vec<&DataColumn> = table
            .columns
            .iter()
            .filter(|c| matches!(c.role, EngineColumnRole::Y))
            .collect();
        let fallback_y = table.columns.get(1).or(table.columns.first());
        let ycols: Vec<&DataColumn> = if explicit_y.is_empty() {
            fallback_y.into_iter().collect()
        } else {
            explicit_y
        };
        if ycols.is_empty() {
            continue;
        }
        let xcol = table
            .columns
            .iter()
            .find(|c| matches!(c.role, EngineColumnRole::X));
        let text_x = table
            .columns
            .iter()
            .find(|c| matches!(c.role, EngineColumnRole::Text));
        let first_numeric = table.columns.first();

        for ycol in ycols {
            let (len, xsource) = if let Some(x) = xcol {
                (x.data.len().min(ycol.data.len()), XSource::Column(&x.data))
            } else if let Some(t) = text_x {
                // Categorical `[Text, Y]` tables use 1-based row indices for
                // the X extent so the statistics HUD still reports Y ranges.
                (t.text_data.len().min(ycol.data.len()), XSource::Index)
            } else if let Some(first) = first_numeric {
                (
                    first.data.len().min(ycol.data.len()),
                    XSource::Column(&first.data),
                )
            } else {
                continue;
            };
            let mut min_x = f64::INFINITY;
            let mut max_x = f64::NEG_INFINITY;
            let mut min_y = f64::INFINITY;
            let mut max_y = f64::NEG_INFINITY;
            let mut n = 0usize;
            for i in 0..len {
                let x = match xsource {
                    XSource::Column(xs) => xs[i],
                    XSource::Index => (i + 1) as f64,
                };
                let y = ycol.data[i];
                if !x.is_finite() || !y.is_finite() {
                    continue;
                }
                n += 1;
                if x < min_x {
                    min_x = x;
                }
                if x > max_x {
                    max_x = x;
                }
                if y < min_y {
                    min_y = y;
                }
                if y > max_y {
                    max_y = y;
                }
            }
            if n == 0 {
                continue;
            }
            let name = if table
                .columns
                .iter()
                .filter(|c| matches!(c.role, EngineColumnRole::Y))
                .count()
                > 1
            {
                format!("{} · {}", table.name, ycol.name)
            } else {
                table.name.clone()
            };
            out.push(SeriesStatistics {
                table_id: child.id.clone(),
                name,
                min_x,
                max_x,
                min_y,
                max_y,
                n_points: n,
            });
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use data_engine::table::ColumnRole as EngineColumnRole;
    use data_engine::table::{DataColumn, DataTable as EngineDataTable};

    fn seed() {
        let mut t = EngineDataTable::new("tr_1", "T");
        t.add_column(DataColumn {
            name: "X".to_string(),
            role: EngineColumnRole::X,
            data: vec![0.0, 1.0, 2.0, 3.0],
            text_data: Vec::new(),
        });
        t.add_column(DataColumn {
            name: "mV".to_string(),
            role: EngineColumnRole::Y,
            data: vec![1000.0, 2000.0, f64::NAN, 4000.0],
            text_data: Vec::new(),
        });
        crate::api::project::lock_table_store().insert("tr_1".to_string(), t);
    }

    fn col(table: &str, idx: usize) -> Vec<f64> {
        crate::api::project::lock_table_store()[table].columns[idx]
            .data
            .clone()
    }

    #[test]
    fn scalars_expression_and_linspace() {
        let _lock = crate::api::properties::TEST_MUTEX.lock().unwrap();
        let saved = crate::api::project::snapshot_tables_engine();
        seed();

        column_add_scalar("tr_1".to_string(), 1, -1000.0).unwrap();
        let v = col("tr_1", 1);
        assert_eq!((v[0], v[1], v[3]), (0.0, 1000.0, 3000.0));
        assert!(v[2].is_nan());

        column_multiply_scalar("tr_1".to_string(), 1, 0.001).unwrap();
        assert_eq!(col("tr_1", 1)[0], 0.0);
        assert!(!col("tr_1", 1)[2].is_finite()); // NaN preserved

        // mV -> V style expression with row index available
        column_apply_expression("tr_1".to_string(), 0, "y * 10 + i".to_string()).unwrap();
        assert_eq!(col("tr_1", 0), vec![0.0, 11.0, 22.0, 33.0]);
        assert!(column_apply_expression("tr_1".to_string(), 0, "y +".to_string()).is_err());
        assert!(column_apply_expression("tr_1".to_string(), 9, "y".to_string()).is_err());

        // ln(0) -> NaN gracefully, no crash
        column_apply_expression("tr_1".to_string(), 0, "ln(y)".to_string()).unwrap();
        assert!(col("tr_1", 0)[0].is_nan());

        column_fill_linspace("tr_1".to_string(), 0, 0.0, 30.0).unwrap();
        assert_eq!(col("tr_1", 0), vec![0.0, 10.0, 20.0, 30.0]);

        crate::api::project::restore_tables_engine(saved);
    }

    #[test]
    fn normalize_and_statistics() {
        let _lock = crate::api::properties::TEST_MUTEX.lock().unwrap();
        let saved = crate::api::project::snapshot_tables_engine();
        seed();

        let s = get_column_statistics("tr_1".to_string(), 1).unwrap();
        assert_eq!((s.min, s.max, s.count, s.nan_count), (1000.0, 4000.0, 3, 1));
        assert!((s.mean - 2333.3333333333335).abs() < 1e-9);

        column_normalize("tr_1".to_string(), 1).unwrap();
        let v = col("tr_1", 1);
        assert_eq!((v[0], v[1], v[3]), (0.0, 1.0 / 3.0, 1.0));
        assert!(v[2].is_nan());

        // constant column refuses to normalize
        column_fill_linspace("tr_1".to_string(), 1, 5.0, 5.0).unwrap();
        assert!(column_normalize("tr_1".to_string(), 1).is_err());

        // preview does not mutate
        let p = preview_column_expression("tr_1".to_string(), 0, "y * 2".to_string()).unwrap();
        assert_eq!(p.len(), 4);
        assert_eq!(col("tr_1", 0)[0], 0.0);

        crate::api::project::restore_tables_engine(saved);
    }

    #[test]
    fn graph_statistics_aggregates_datasets() {
        use data_engine::NodeType as EngineNodeType;
        use data_engine::ProjectNode as EngineProjectNode;

        let _lock = crate::api::properties::TEST_MUTEX.lock().unwrap();
        let saved_tree = crate::api::project::snapshot_tree_engine();
        let saved_tables = crate::api::project::snapshot_tables_engine();

        let mut root = EngineProjectNode::new("root_1", "W", EngineNodeType::Folder);
        let mut graph = EngineProjectNode::new("g_stats", "G", EngineNodeType::Plot);
        graph.add_child(EngineProjectNode::new(
            "t_stats",
            "Curve",
            EngineNodeType::Dataset,
        ));
        root.add_child(graph);
        crate::api::project::restore_tree_engine(root);

        let mut t = EngineDataTable::new("t_stats", "Curve");
        t.add_column(DataColumn {
            name: "X".to_string(),
            role: EngineColumnRole::X,
            data: vec![0.0, 1.0, f64::NAN],
            text_data: Vec::new(),
        });
        t.add_column(DataColumn {
            name: "Y".to_string(),
            role: EngineColumnRole::Y,
            data: vec![10.0, 20.0, 30.0],
            text_data: Vec::new(),
        });
        crate::api::project::lock_table_store().insert("t_stats".to_string(), t);

        let stats = get_graph_statistics("g_stats".to_string());
        assert_eq!(stats.len(), 1);
        assert_eq!((stats[0].min_x, stats[0].max_x), (0.0, 1.0));
        assert_eq!((stats[0].min_y, stats[0].max_y), (10.0, 20.0));
        assert_eq!(stats[0].n_points, 2); // NaN row excluded
        assert!(get_graph_statistics("missing".to_string()).is_empty());

        crate::api::project::restore_tree_engine(saved_tree);
        crate::api::project::restore_tables_engine(saved_tables);
    }

    #[test]
    fn text_columns_reject_numeric_transforms() {
        let _lock = crate::api::properties::TEST_MUTEX.lock().unwrap();
        let saved = crate::api::project::snapshot_tables_engine();
        let mut t = EngineDataTable::new("tr_text", "Text");
        t.add_column(DataColumn {
            name: "Category".to_string(),
            role: EngineColumnRole::Text,
            data: vec![f64::NAN, f64::NAN],
            text_data: vec!["Apples".to_string(), "Bananas".to_string()],
        });
        t.add_column(DataColumn {
            name: "Value".to_string(),
            role: EngineColumnRole::Y,
            data: vec![12.0, 19.0],
            text_data: Vec::new(),
        });
        crate::api::project::lock_table_store().insert("tr_text".to_string(), t);

        assert!(column_add_scalar("tr_text".to_string(), 0, 1.0).is_err());
        assert!(column_multiply_scalar("tr_text".to_string(), 0, 2.0).is_err());
        assert!(column_normalize("tr_text".to_string(), 0).is_err());
        assert!(column_apply_expression("tr_text".to_string(), 0, "y * 2".to_string()).is_err());
        assert!(preview_column_expression("tr_text".to_string(), 0, "y".to_string()).is_err());
        assert!(column_fill_linspace("tr_text".to_string(), 0, 0.0, 1.0).is_err());
        // Numeric columns still work.
        assert!(column_add_scalar("tr_text".to_string(), 1, 1.0).is_ok());

        crate::api::project::restore_tables_engine(saved);
    }

    #[test]
    fn graph_statistics_support_text_categories() {
        use data_engine::NodeType as EngineNodeType;
        use data_engine::ProjectNode as EngineProjectNode;

        let _lock = crate::api::properties::TEST_MUTEX.lock().unwrap();
        let saved_tree = crate::api::project::snapshot_tree_engine();
        let saved_tables = crate::api::project::snapshot_tables_engine();

        let mut root = EngineProjectNode::new("root_1", "W", EngineNodeType::Folder);
        let mut graph = EngineProjectNode::new("g_text_stats", "G", EngineNodeType::Plot);
        graph.add_child(EngineProjectNode::new(
            "t_text_stats",
            "Categories",
            EngineNodeType::Dataset,
        ));
        root.add_child(graph);
        crate::api::project::restore_tree_engine(root);

        let mut t = EngineDataTable::new("t_text_stats", "Categories");
        t.add_column(DataColumn {
            name: "Category".to_string(),
            role: EngineColumnRole::Text,
            data: vec![f64::NAN, f64::NAN, f64::NAN],
            text_data: vec!["A".to_string(), "B".to_string(), "C".to_string()],
        });
        t.add_column(DataColumn {
            name: "Value".to_string(),
            role: EngineColumnRole::Y,
            data: vec![7.0, f64::NAN, 19.0],
            text_data: Vec::new(),
        });
        crate::api::project::lock_table_store().insert("t_text_stats".to_string(), t);

        let stats = get_graph_statistics("g_text_stats".to_string());
        assert_eq!(stats.len(), 1);
        assert_eq!(stats[0].n_points, 2);
        assert_eq!((stats[0].min_x, stats[0].max_x), (1.0, 3.0));
        assert_eq!((stats[0].min_y, stats[0].max_y), (7.0, 19.0));

        crate::api::project::restore_tree_engine(saved_tree);
        crate::api::project::restore_tables_engine(saved_tables);
    }

    #[test]
    fn graph_statistics_emit_every_y_column() {
        use data_engine::NodeType as EngineNodeType;
        use data_engine::ProjectNode as EngineProjectNode;

        let _lock = crate::api::properties::TEST_MUTEX.lock().unwrap();
        let saved_tree = crate::api::project::snapshot_tree_engine();
        let saved_tables = crate::api::project::snapshot_tables_engine();

        let mut root = EngineProjectNode::new("root_1", "W", EngineNodeType::Folder);
        let mut graph = EngineProjectNode::new("g_multi_stats", "G", EngineNodeType::Plot);
        graph.add_child(EngineProjectNode::new(
            "t_multi_stats",
            "Multi",
            EngineNodeType::Dataset,
        ));
        root.add_child(graph);
        crate::api::project::restore_tree_engine(root);

        let mut t = EngineDataTable::new("t_multi_stats", "Multi");
        for (name, role, data) in [
            ("X", EngineColumnRole::X, vec![0.0, 1.0, 2.0]),
            ("Y1", EngineColumnRole::Y, vec![1.0, 2.0, f64::NAN]),
            ("Y2", EngineColumnRole::Y, vec![10.0, 5.0, 20.0]),
        ] {
            t.add_column(DataColumn {
                name: name.to_string(),
                role,
                data,
                text_data: Vec::new(),
            });
        }
        crate::api::project::lock_table_store().insert("t_multi_stats".to_string(), t);

        let stats = get_graph_statistics("g_multi_stats".to_string());
        assert_eq!(stats.len(), 2);
        assert_eq!(stats[0].name, "Multi · Y1");
        assert_eq!(
            (stats[0].min_y, stats[0].max_y, stats[0].n_points),
            (1.0, 2.0, 2)
        );
        assert_eq!(stats[1].name, "Multi · Y2");
        assert_eq!(
            (stats[1].min_y, stats[1].max_y, stats[1].n_points),
            (5.0, 20.0, 3)
        );

        crate::api::project::restore_tree_engine(saved_tree);
        crate::api::project::restore_tables_engine(saved_tables);
    }
}
