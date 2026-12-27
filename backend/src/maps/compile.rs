//! Tile compilation: one `osmium` pass cuts the source data of every tile,
//! then one mkgmap run builds them all.

use std::path::{Path, PathBuf};

use serde_json::json;

use super::geometry::{self, ZOOM};
use super::jobs::MapJobParams;
use super::run_command;

/// Resolve mkgmap `--levels`/`--overview-levels`, defaulting to the style's
/// scheme when the caller doesn't override them.
#[must_use]
pub fn resolve_levels(
    style_dir: Option<&Path>,
    levels: Option<String>,
    overview_levels: Option<String>,
) -> (String, String) {
    match style_dir {
        None => (
            levels.unwrap_or_else(|| "0:24,1:22,2:20,3:18,4:16".to_string()),
            overview_levels.unwrap_or_else(|| "3:18,4:16".to_string()),
        ),
        Some(_) => (
            levels.unwrap_or_else(|| "0:22,1:20,2:18,3:16".to_string()),
            overview_levels.unwrap_or_else(|| "2:18,3:16".to_string()),
        ),
    }
}

/// Build the java invocation for mkgmap.
///
/// When a `lib/` directory sits next to the jar (full mkgmap distributions,
/// e.g. the Nix-bundled one), launch via classpath so the bundled
/// dependencies are picked up.
#[must_use]
pub fn mkgmap_command(mkgmap_jar: &Path, args: &[String]) -> Vec<String> {
    let classpath_dir = mkgmap_jar.parent().unwrap_or_else(|| Path::new(""));
    let lib_dir = classpath_dir.join("lib");
    if lib_dir.is_dir() {
        let classpath = format!(
            "{}:{}",
            classpath_dir.join("mkgmap.jar").display(),
            lib_dir.join("*").display()
        );
        let mut command = vec![
            "java".to_string(),
            "-cp".to_string(),
            classpath,
            "uk.me.parabola.mkgmap.main.Main".to_string(),
        ];
        command.extend(args.iter().cloned());
        return command;
    }
    let mut command = vec![
        "java".to_string(),
        "-jar".to_string(),
        mkgmap_jar.display().to_string(),
    ];
    command.extend(args.iter().cloned());
    command
}

/// 8-digit zero-padded mkgmap mapname.
fn mapname(x: u32, y: u32) -> String {
    format!("{x:04}{y:04}")
}

fn extract_config(tiles: &[(u32, u32)], buffer_km: f64, overlap_degrees: f64) -> serde_json::Value {
    let extracts: Vec<_> = tiles
        .iter()
        .map(|&(x, y)| {
            let b = geometry::tile_extract_bounds(x, y, overlap_degrees, ZOOM, buffer_km);
            json!({
                "output": format!("{}.osm.pbf", mapname(x, y)),
                "bbox": [b.min_lon, b.min_lat, b.max_lon, b.max_lat],
            })
        })
        .collect();
    json!({ "extracts": extracts })
}

fn mkgmap_config(tiles: &[(u32, u32)], work_dir: &Path) -> String {
    use std::fmt::Write as _;
    let mut out = String::new();
    for &(x, y) in tiles {
        let name = mapname(x, y);
        let input = work_dir.join(format!("{name}.osm.pbf"));
        let _ = writeln!(
            out,
            "mapname={name}\ndescription=OSM street map\ninput-file={}",
            input.display()
        );
    }
    out
}

/// Compile `tiles` into `work_dir`. Returns the image of each tile.
///
/// # Errors
/// Missing binaries/jar/input files, a failing `osmium` / mkgmap invocation,
/// or a tile mkgmap did not produce.
pub async fn compile_tiles(
    tiles: &[(u32, u32)],
    osm_pbf_path: &Path,
    mkgmap_jar: &Path,
    work_dir: &Path,
    params: &MapJobParams,
    style_dir: Option<&Path>,
    progress: &(dyn Fn(&str) + Send + Sync),
) -> anyhow::Result<Vec<((u32, u32), PathBuf)>> {
    super::require_binary("java")?;
    super::require_binary("osmium")?;
    anyhow::ensure!(
        mkgmap_jar.exists(),
        "Missing mkgmap jar: {}",
        mkgmap_jar.display()
    );
    anyhow::ensure!(
        osm_pbf_path.exists(),
        "Missing OSM PBF: {}",
        osm_pbf_path.display()
    );
    std::fs::create_dir_all(work_dir)?;

    progress(&format!("Cutting map data for {} tiles", tiles.len()));
    let extract_config_path = work_dir.join("extracts.json");
    std::fs::write(
        &extract_config_path,
        extract_config(tiles, params.buffer_km, params.overlap_degrees).to_string(),
    )?;
    run_command(
        &[
            "osmium".to_string(),
            "extract".to_string(),
            "--overwrite".to_string(),
            "--config".to_string(),
            extract_config_path.display().to_string(),
            "--directory".to_string(),
            work_dir.display().to_string(),
            osm_pbf_path.display().to_string(),
        ],
        "osmium extract",
    )
    .await?;

    progress(&format!("Building {} tiles with mkgmap", tiles.len()));
    let mkgmap_config_path = work_dir.join("mkgmap.cfg");
    std::fs::write(&mkgmap_config_path, mkgmap_config(tiles, work_dir))?;
    let (levels, overview_levels) = resolve_levels(style_dir, None, None);
    let mut args = vec![
        format!("--output-dir={}", work_dir.display()),
        "--family-id=6324".to_string(),
        "--product-id=1".to_string(),
        format!("--levels={levels}"),
        format!("--overview-levels={overview_levels}"),
    ];
    if let Some(style) = style_dir {
        args.push(format!("--style-file={}", style.display()));
    }
    args.push("-c".to_string());
    args.push(mkgmap_config_path.display().to_string());
    run_command(&mkgmap_command(mkgmap_jar, &args), "mkgmap").await?;

    tiles
        .iter()
        .map(|&(x, y)| {
            let img = work_dir.join(format!("{}.img", mapname(x, y)));
            anyhow::ensure!(img.is_file(), "mkgmap produced no tile for z11/{x}/{y}");
            Ok(((x, y), img))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn levels_default_to_style_scheme() {
        let (levels, overview) = resolve_levels(None, None, None);
        assert_eq!(levels, "0:24,1:22,2:20,3:18,4:16");
        assert_eq!(overview, "3:18,4:16");

        let (levels, overview) = resolve_levels(Some(Path::new("/styles/CheetahTopo")), None, None);
        assert_eq!(levels, "0:22,1:20,2:18,3:16");
        assert_eq!(overview, "2:18,3:16");

        let (levels, _) = resolve_levels(None, Some("1:20".to_string()), None);
        assert_eq!(levels, "1:20");
    }

    #[test]
    fn mkgmap_command_uses_classpath_when_lib_dir_present() {
        let dir = tempfile::tempdir().expect("tempdir");
        let jar = dir.path().join("mkgmap.jar");
        std::fs::write(&jar, b"jar").expect("write jar");
        std::fs::create_dir(dir.path().join("lib")).expect("mkdir");

        let command = mkgmap_command(&jar, &["--levels=1:20".to_string()]);
        assert_eq!(command[0], "java");
        assert_eq!(command[1], "-cp");
        assert_eq!(
            command[2],
            format!(
                "{}/mkgmap.jar:{}/lib/*",
                dir.path().display(),
                dir.path().display()
            )
        );
        assert_eq!(command[3], "uk.me.parabola.mkgmap.main.Main");
        assert_eq!(command[4], "--levels=1:20");
    }

    #[test]
    fn mkgmap_command_uses_jar_without_lib_dir() {
        let dir = tempfile::tempdir().expect("tempdir");
        let jar = dir.path().join("mkgmap.jar");
        std::fs::write(&jar, b"jar").expect("write jar");

        let command = mkgmap_command(&jar, &[]);
        assert_eq!(
            command,
            vec!["java", "-jar", jar.display().to_string().as_str()]
        );
    }

    #[test]
    fn configs_list_every_tile() {
        let tiles = [(1137, 694), (56, 7)];
        let config = extract_config(&tiles, 1.0, 0.002);
        assert_eq!(config["extracts"][0]["output"], "11370694.osm.pbf");
        assert_eq!(config["extracts"][1]["output"], "00560007.osm.pbf");
        let bbox: Vec<f64> = config["extracts"][0]["bbox"]
            .as_array()
            .expect("bbox")
            .iter()
            .filter_map(serde_json::Value::as_f64)
            .collect();
        assert!(bbox[0] < bbox[2] && bbox[1] < bbox[3], "{bbox:?}");

        assert_eq!(
            mkgmap_config(&tiles, Path::new("/w")),
            "mapname=11370694\ndescription=OSM street map\ninput-file=/w/11370694.osm.pbf\n\
             mapname=00560007\ndescription=OSM street map\ninput-file=/w/00560007.osm.pbf\n"
        );
    }
}
