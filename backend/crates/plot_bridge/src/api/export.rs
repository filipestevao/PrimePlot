// Copyright (C) 2026 Filipe Estevão
// This program is licensed under the GPLv3. See LICENSE for details.

//! Plain-text data export (Step F). CSV/TSV written by Rust so file I/O
//! stays in the core. Headers reuse the bundle `Name[Role]` convention;
//! NaN cells become empty strings. Figure (PNG) export is Flutter-side.

use std::collections::HashMap;
use std::fs::File;
use std::io::Write;

use data_engine::table::{
    ColumnRole as EngineColumnRole, DataColumn, DataTable as EngineDataTable,
};

fn check_delimiter(delimiter: &str) -> Result<char, String> {
    match delimiter {
        "," => Ok(','),
        "\t" | "\\t" => Ok('\t'),
        ";" => Ok(';'),
        "auto" => Ok(locale_delimiter()),
        other => Err(format!(
            "unsupported delimiter '{other}' (expected ',', ';', tab or 'auto')"
        )),
    }
}

/// European convention: comma decimals pair with semicolon files.
fn locale_delimiter() -> char {
    if crate::api::prefs::validated_decimal_separator(&crate::api::prefs::get_preferences()) == ','
    {
        ';'
    } else {
        ','
    }
}

fn locale_decimal() -> char {
    crate::api::prefs::validated_decimal_separator(&crate::api::prefs::get_preferences())
}

fn write_text(path: &str, text: &str) -> Result<(), String> {
    let mut file = File::create(path).map_err(|e| format!("create '{path}': {e}"))?;
    file.write_all(text.as_bytes())
        .map_err(|e| format!("write '{path}': {e}"))?;
    Ok(())
}

fn without_header(csv: &str) -> String {
    let mut lines = csv.lines();
    lines.next();
    let rest: Vec<&str> = lines.collect();
    if rest.is_empty() {
        String::new()
    } else {
        format!("{}\n", rest.join("\n"))
    }
}

/// Exports one dataset. Delimiter `","`, `";"`, tab, or `"auto"`
/// (locale rule: comma decimals pair with semicolons).
#[flutter_rust_bridge::frb(sync)]
pub fn export_table_csv(
    table_id: String,
    path: String,
    delimiter: String,
    include_header: bool,
) -> Result<(), String> {
    let tables = crate::api::project::snapshot_tables_engine();
    let table = tables
        .get(&table_id)
        .ok_or_else(|| format!("table '{table_id}' not found"))?;
    let delim = check_delimiter(&delimiter)?;
    let text = table_to_delimited(table, delim, include_header, locale_decimal());
    write_text(&path, &text)
}

/// Serializes one table with `Name[Role]` headers and empty-string NaNs.
fn table_to_delimited(
    table: &EngineDataTable,
    delim: char,
    include_header: bool,
    decimal: char,
) -> String {
    let sep = delim.to_string();
    let mut out = String::new();
    if include_header {
        let heads: Vec<String> = table
            .columns
            .iter()
            .map(|c| {
                escape_field(
                    &format!(
                        "{}[{}]",
                        c.name,
                        match c.role {
                            EngineColumnRole::X => "X",
                            EngineColumnRole::Y => "Y",
                            EngineColumnRole::XError => "XError",
                            EngineColumnRole::YError => "YError",
                            EngineColumnRole::Text => "Text",
                        }
                    ),
                    delim,
                )
            })
            .collect();
        out.push_str(&heads.join(&sep));
        out.push('\n');
    }
    let row_count = table.row_count();
    for r in 0..row_count {
        let cells: Vec<String> = table
            .columns
            .iter()
            .map(|c| {
                if matches!(c.role, EngineColumnRole::Text) {
                    c.text_data
                        .get(r)
                        .map(|s| escape_field(s, delim))
                        .unwrap_or_default()
                } else {
                    format_cell(c.data.get(r).copied().unwrap_or(f64::NAN), decimal)
                }
            })
            .collect();
        out.push_str(&cells.join(&sep));
        out.push('\n');
    }
    out
}

fn format_cell(v: f64, decimal: char) -> String {
    if v.is_nan() {
        String::new()
    } else if v.is_infinite() {
        if v.is_sign_positive() {
            "inf".to_string()
        } else {
            "-inf".to_string()
        }
    } else {
        let s = format!("{v}");
        if decimal == ',' {
            s.replace('.', ",")
        } else {
            s
        }
    }
}

fn escape_field(s: &str, delim: char) -> String {
    if s.contains(delim) || s.contains('"') || s.contains('\n') || s.contains('\r') {
        format!("\"{}\"", s.replace('"', "\"\""))
    } else {
        s.to_string()
    }
}

/// Category/text X data for one exported graph series.
enum GraphXData {
    Numeric(Vec<f64>),
    Text(Vec<String>),
}

/// Exports all curves under a graph as one interleaved file:
/// `X_<table>, Y_<table>, …` (or `Category_<table>, Y_<table>` for tables
/// with a Text column) per dataset in tree order. Ragged tables are padded
/// with empty cells.
#[flutter_rust_bridge::frb(sync)]
pub fn export_graph_data_csv(
    graph_id: String,
    path: String,
    delimiter: String,
    include_header: bool,
) -> Result<(), String> {
    let delim = check_delimiter(&delimiter)?;
    let decimal = locale_decimal();
    let sep = delim.to_string();

    let tree = crate::api::project::snapshot_tree_engine();
    let tables: HashMap<String, EngineDataTable> = crate::api::project::snapshot_tables_engine();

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
    let graph = find(&tree, &graph_id).ok_or_else(|| format!("graph '{graph_id}' not found"))?;

    // (header_x, header_y, x_data, ys) per dataset, in tree order.
    let mut series: Vec<(String, String, GraphXData, Vec<f64>)> = Vec::new();
    for child in &graph.children {
        if !matches!(child.node_type, data_engine::NodeType::Dataset) {
            continue;
        }
        let table = match tables.get(&child.id) {
            Some(t) => t,
            None => continue,
        };
        let text_col = table
            .columns
            .iter()
            .find(|c| matches!(c.role, EngineColumnRole::Text));
        let explicit_y: Vec<&DataColumn> = table
            .columns
            .iter()
            .filter(|c| matches!(c.role, EngineColumnRole::Y))
            .collect();
        let ycols: Vec<&DataColumn> = if explicit_y.is_empty() {
            table
                .columns
                .iter()
                .find(|c| !matches!(c.role, EngineColumnRole::Text))
                .into_iter()
                .collect()
        } else {
            explicit_y
        };
        let x_col = table
            .columns
            .iter()
            .find(|c| matches!(c.role, EngineColumnRole::X))
            .or_else(|| table.columns.first());
        let multi_y = ycols.len() > 1;
        for y in ycols {
            let y_header = if multi_y {
                format!("Y_{}_{}", table.name, y.name)
            } else {
                format!("Y_{}", table.name)
            };
            if let Some(tc) = text_col {
                series.push((
                    format!("Category_{}", table.name),
                    y_header,
                    GraphXData::Text(tc.text_data.clone()),
                    y.data.clone(),
                ));
            } else if let Some(x) = x_col {
                series.push((
                    format!("X_{}", table.name),
                    y_header,
                    GraphXData::Numeric(x.data.clone()),
                    y.data.clone(),
                ));
            }
        }
    }
    if series.is_empty() {
        return Err(format!("graph '{graph_id}' has no plottable curves"));
    }

    let row_count = series
        .iter()
        .map(|(_, _, xdata, ys)| {
            let xlen = match xdata {
                GraphXData::Numeric(xs) => xs.len(),
                GraphXData::Text(xs) => xs.len(),
            };
            xlen.min(ys.len())
        })
        .max()
        .unwrap_or(0);

    let mut out = String::new();
    if include_header {
        let heads: Vec<String> = series
            .iter()
            .flat_map(|(hx, hy, _, _)| [escape_field(hx, delim), escape_field(hy, delim)])
            .collect();
        out.push_str(&heads.join(&sep));
        out.push('\n');
    }
    for r in 0..row_count {
        let cells: Vec<String> = series
            .iter()
            .flat_map(|(_, _, xdata, ys)| {
                let x = match xdata {
                    GraphXData::Numeric(xs) => {
                        format_cell(xs.get(r).copied().unwrap_or(f64::NAN), decimal)
                    }
                    GraphXData::Text(xs) => xs
                        .get(r)
                        .map(|s| escape_field(s, delim))
                        .unwrap_or_default(),
                };
                let y = ys.get(r).copied().unwrap_or(f64::NAN);
                [x, format_cell(y, decimal)]
            })
            .collect();
        out.push_str(&cells.join(&sep));
        out.push('\n');
    }
    write_text(&path, &out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use data_engine::table::ColumnRole as EngineColumnRole;
    use data_engine::table::{DataColumn, DataTable as EngineDataTable};

    fn seed() -> (EngineDataTable, EngineDataTable) {
        let mut a = EngineDataTable::new("ex_a", "curve_a");
        a.add_column(DataColumn {
            name: "X".to_string(),
            role: EngineColumnRole::X,
            data: vec![0.0, 1.0, f64::NAN],
            text_data: Vec::new(),
        });
        a.add_column(DataColumn {
            name: "Y".to_string(),
            role: EngineColumnRole::Y,
            data: vec![10.0, 20.0, 30.0],
            text_data: Vec::new(),
        });
        let mut b = EngineDataTable::new("ex_b", "curve_b");
        b.add_column(DataColumn {
            name: "X".to_string(),
            role: EngineColumnRole::X,
            data: vec![5.0],
            text_data: Vec::new(),
        });
        b.add_column(DataColumn {
            name: "Y".to_string(),
            role: EngineColumnRole::Y,
            data: vec![50.0],
            text_data: Vec::new(),
        });
        (a, b)
    }

    fn seed_tree() {
        use data_engine::NodeType as EngineNodeType;
        use data_engine::ProjectNode as EngineProjectNode;
        let mut root = EngineProjectNode::new("root_1", "W", EngineNodeType::Folder);
        let mut graph = EngineProjectNode::new("g_ex", "G", EngineNodeType::Plot);
        graph.add_child(EngineProjectNode::new(
            "ex_a",
            "curve_a",
            EngineNodeType::Dataset,
        ));
        graph.add_child(EngineProjectNode::new(
            "ex_b",
            "curve_b",
            EngineNodeType::Dataset,
        ));
        root.add_child(graph);
        crate::api::project::restore_tree_engine(root);
    }

    fn tmp(name: &str) -> String {
        std::env::temp_dir()
            .join(format!("primeplot_{}_{}.csv", name, std::process::id()))
            .display()
            .to_string()
    }

    #[test]
    fn table_export_round_trip() {
        let _lock = crate::api::properties::TEST_MUTEX.lock().unwrap();
        let saved_tables = crate::api::project::snapshot_tables_engine();
        let saved_tree = crate::api::project::snapshot_tree_engine();
        let (a, b) = seed();
        seed_tree();
        let mut map = HashMap::new();
        map.insert("ex_a".to_string(), a);
        map.insert("ex_b".to_string(), b);
        crate::api::project::restore_tables_engine(map);

        let p = tmp("single");
        export_table_csv("ex_a".to_string(), p.clone(), ",".to_string(), true).unwrap();
        let text = std::fs::read_to_string(&p).unwrap();
        let mut lines = text.lines();
        assert_eq!(lines.next().unwrap(), "X[X],Y[Y]");
        assert_eq!(lines.next().unwrap(), "0,10");
        assert_eq!(lines.next().unwrap(), "1,20");
        assert_eq!(lines.next().unwrap(), ",30"); // NaN -> empty
        std::fs::remove_file(&p).ok();

        // TSV + no header + bad delimiter + unknown table.
        let p2 = tmp("tvs");
        export_table_csv("ex_a".to_string(), p2.clone(), "\t".to_string(), false).unwrap();
        let t2 = std::fs::read_to_string(&p2).unwrap();
        assert!(t2.lines().next().unwrap().contains('\t'));
        assert!(!t2.contains("[X]"));
        std::fs::remove_file(&p2).ok();
        assert!(export_table_csv("ex_a".to_string(), tmp("x"), "|".to_string(), true).is_err());
        assert!(export_table_csv("nope".to_string(), tmp("y"), ",".to_string(), true).is_err());

        crate::api::project::restore_tree_engine(saved_tree);
        crate::api::project::restore_tables_engine(saved_tables);
    }

    #[test]
    fn graph_export_interleaves_and_pads() {
        let _lock = crate::api::properties::TEST_MUTEX.lock().unwrap();
        let saved_tables = crate::api::project::snapshot_tables_engine();
        let saved_tree = crate::api::project::snapshot_tree_engine();
        let (a, b) = seed();
        seed_tree();
        let mut map = HashMap::new();
        map.insert("ex_a".to_string(), a);
        map.insert("ex_b".to_string(), b);
        crate::api::project::restore_tables_engine(map);

        let p = tmp("combined");
        export_graph_data_csv("g_ex".to_string(), p.clone(), ",".to_string(), true).unwrap();
        let text = std::fs::read_to_string(&p).unwrap();
        let mut lines = text.lines();
        assert_eq!(
            lines.next().unwrap(),
            "X_curve_a,Y_curve_a,X_curve_b,Y_curve_b"
        );
        assert_eq!(lines.next().unwrap(), "0,10,5,50");
        assert_eq!(lines.next().unwrap(), "1,20,,"); // ragged pad
        assert_eq!(lines.next().unwrap(), ",30,,");
        assert!(lines.next().is_none());
        std::fs::remove_file(&p).ok();

        assert!(
            export_graph_data_csv("missing".to_string(), tmp("z"), ",".to_string(), true).is_err()
        );

        crate::api::project::restore_tree_engine(saved_tree);
        crate::api::project::restore_tables_engine(saved_tables);
    }

    #[test]
    fn table_export_writes_text_columns_escaped() {
        let _lock = crate::api::properties::TEST_MUTEX.lock().unwrap();
        let saved_tables = crate::api::project::snapshot_tables_engine();
        let mut t = EngineDataTable::new("ex_text", "Category");
        t.add_column(DataColumn {
            name: "Category".to_string(),
            role: EngineColumnRole::Text,
            data: vec![f64::NAN, f64::NAN, f64::NAN],
            text_data: vec![
                "Apples, red".to_string(),
                "Bánánas".to_string(),
                "Cherries \"late\"".to_string(),
            ],
        });
        t.add_column(DataColumn {
            name: "Value".to_string(),
            role: EngineColumnRole::Y,
            data: vec![12.0, 19.0, 23.0],
            text_data: Vec::new(),
        });
        crate::api::project::lock_table_store().insert("ex_text".to_string(), t);

        let p = tmp("text_table");
        export_table_csv("ex_text".to_string(), p.clone(), ",".to_string(), true).unwrap();
        let text = std::fs::read_to_string(&p).unwrap();
        let mut lines = text.lines();
        assert_eq!(lines.next().unwrap(), "Category[Text],Value[Y]");
        assert_eq!(lines.next().unwrap(), "\"Apples, red\",12");
        assert_eq!(lines.next().unwrap(), "Bánánas,19");
        assert_eq!(lines.next().unwrap(), "\"Cherries \"\"late\"\"\",23");
        std::fs::remove_file(&p).ok();

        crate::api::project::restore_tables_engine(saved_tables);
    }

    #[test]
    fn graph_export_uses_text_categories() {
        let _lock = crate::api::properties::TEST_MUTEX.lock().unwrap();
        let saved_tables = crate::api::project::snapshot_tables_engine();
        let saved_tree = crate::api::project::snapshot_tree_engine();
        use data_engine::NodeType as EngineNodeType;
        use data_engine::ProjectNode as EngineProjectNode;
        let mut root = EngineProjectNode::new("root_1", "W", EngineNodeType::Folder);
        let mut graph = EngineProjectNode::new("g_text", "G", EngineNodeType::Plot);
        graph.add_child(EngineProjectNode::new(
            "ex_text",
            "Category",
            EngineNodeType::Dataset,
        ));
        root.add_child(graph);
        crate::api::project::restore_tree_engine(root);

        let mut t = EngineDataTable::new("ex_text", "Category");
        t.add_column(DataColumn {
            name: "Category".to_string(),
            role: EngineColumnRole::Text,
            data: vec![f64::NAN, f64::NAN],
            text_data: vec!["Apples, red".to_string(), "Bánánas".to_string()],
        });
        t.add_column(DataColumn {
            name: "Value".to_string(),
            role: EngineColumnRole::Y,
            data: vec![12.0, 19.0],
            text_data: Vec::new(),
        });
        crate::api::project::restore_tables_engine(HashMap::from([("ex_text".to_string(), t)]));

        let p = tmp("text_graph");
        export_graph_data_csv("g_text".to_string(), p.clone(), ",".to_string(), true).unwrap();
        let text = std::fs::read_to_string(&p).unwrap();
        let mut lines = text.lines();
        assert_eq!(lines.next().unwrap(), "Category_Category,Y_Category");
        assert_eq!(lines.next().unwrap(), "\"Apples, red\",12");
        assert_eq!(lines.next().unwrap(), "Bánánas,19");
        std::fs::remove_file(&p).ok();

        crate::api::project::restore_tree_engine(saved_tree);
        crate::api::project::restore_tables_engine(saved_tables);
    }

    #[test]
    fn graph_export_emits_every_y_column() {
        let _lock = crate::api::properties::TEST_MUTEX.lock().unwrap();
        let saved_tables = crate::api::project::snapshot_tables_engine();
        let saved_tree = crate::api::project::snapshot_tree_engine();
        use data_engine::NodeType as EngineNodeType;
        use data_engine::ProjectNode as EngineProjectNode;
        let mut root = EngineProjectNode::new("root_1", "W", EngineNodeType::Folder);
        let mut graph = EngineProjectNode::new("g_multi_ex", "G", EngineNodeType::Plot);
        graph.add_child(EngineProjectNode::new(
            "ex_multi",
            "Multi",
            EngineNodeType::Dataset,
        ));
        root.add_child(graph);
        crate::api::project::restore_tree_engine(root);

        let mut t = EngineDataTable::new("ex_multi", "Multi");
        for (name, role, data) in [
            ("X", EngineColumnRole::X, vec![0.0, 1.0]),
            ("Y1", EngineColumnRole::Y, vec![10.0, 20.0]),
            ("Y2", EngineColumnRole::Y, vec![30.0, 40.0]),
        ] {
            t.add_column(DataColumn {
                name: name.to_string(),
                role,
                data,
                text_data: Vec::new(),
            });
        }
        crate::api::project::restore_tables_engine(HashMap::from([("ex_multi".to_string(), t)]));

        let p = tmp("multi_graph");
        export_graph_data_csv("g_multi_ex".to_string(), p.clone(), ",".to_string(), true).unwrap();
        let text = std::fs::read_to_string(&p).unwrap();
        let mut lines = text.lines();
        assert_eq!(
            lines.next().unwrap(),
            "X_Multi,Y_Multi_Y1,X_Multi,Y_Multi_Y2"
        );
        assert_eq!(lines.next().unwrap(), "0,10,0,30");
        assert_eq!(lines.next().unwrap(), "1,20,1,40");
        std::fs::remove_file(&p).ok();

        crate::api::project::restore_tree_engine(saved_tree);
        crate::api::project::restore_tables_engine(saved_tables);
    }
}

#[cfg(test)]
mod locale_tests {
    use super::*;

    #[test]
    fn auto_delimiter_follows_decimal_separator() {
        let _lock = crate::api::properties::TEST_MUTEX.lock().unwrap();
        let dir = std::env::temp_dir().join(format!("primeplot_loc_{}", std::process::id()));
        let old = std::env::var("XDG_CONFIG_HOME").ok();
        // SAFETY: serialized with all other store/env-touching tests.
        unsafe { std::env::set_var("XDG_CONFIG_HOME", &dir) };

        crate::api::prefs::set_preferences(crate::api::prefs::AppPreferences {
            theme: "dark".to_string(),
            decimal_separator: ",".to_string(),
            thousands_separator: false,
            check_for_updates: false,
        });
        assert_eq!(locale_delimiter(), ';');
        assert_eq!(locale_decimal(), ',');

        let saved_tables = crate::api::project::snapshot_tables_engine();
        let mut t = EngineDataTable::new("loc_t", "L");
        t.add_column(data_engine::table::DataColumn {
            name: "Y".to_string(),
            role: EngineColumnRole::Y,
            data: vec![1.5, f64::NAN],
            text_data: Vec::new(),
        });
        crate::api::project::lock_table_store().insert("loc_t".to_string(), t);
        let p = std::env::temp_dir()
            .join(format!("primeplot_loc_{}.csv", std::process::id()))
            .display()
            .to_string();
        export_table_csv("loc_t".to_string(), p.clone(), "auto".to_string(), true).unwrap();
        let text = std::fs::read_to_string(&p).unwrap();
        let mut lines = text.lines();
        assert_eq!(lines.next().unwrap(), "Y[Y]");
        assert_eq!(lines.next().unwrap(), "1,5");
        std::fs::remove_file(&p).ok();

        crate::api::project::restore_tables_engine(saved_tables);
        let _ = std::fs::remove_dir_all(&dir);
        unsafe {
            match old {
                Some(v) => std::env::set_var("XDG_CONFIG_HOME", v),
                None => std::env::remove_var("XDG_CONFIG_HOME"),
            }
        }
    }
}
