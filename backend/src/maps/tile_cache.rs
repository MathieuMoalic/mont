//! Built tiles kept on disk, so a route over known ground needs no build.

use std::path::{Path, PathBuf};
use std::time::Duration;

use anyhow::Context;

use super::jobs::MapJobParams;
use super::osm_source::is_stale;
use crate::map_styles;

/// Paths and streets change slowly, and a rebuilt tile has to be uploaded to
/// the watch again.
const TILE_TTL: Duration = Duration::from_hours(90 * 24);

/// Tiles built with one combination of style, mkgmap and extract padding.
#[derive(Debug, Clone)]
pub struct TileCache {
    dir: PathBuf,
}

impl TileCache {
    #[must_use]
    pub fn new(osm_cache_dir: &Path, params: &MapJobParams, mkgmap_jar: &Path) -> Self {
        let jar_size = std::fs::metadata(mkgmap_jar).map_or(0, |m| m.len());
        let key = format!(
            "{}|{}|{}|{jar_size}|{}|{}",
            params.style,
            map_styles::style_checksum("CheetahTopo"),
            mkgmap_jar.display(),
            params.buffer_km,
            params.overlap_degrees,
        );
        let checksum = crc32fast::hash(key.as_bytes());
        Self {
            dir: osm_cache_dir
                .join("tiles")
                .join(format!("{}-{checksum:08x}", params.style)),
        }
    }

    #[must_use]
    pub fn path(&self, (x, y): (u32, u32)) -> PathBuf {
        self.dir.join(format!("{x}_{y}.img"))
    }

    /// The tiles that still have to be built.
    pub async fn missing(&self, tiles: &[(u32, u32)]) -> Vec<(u32, u32)> {
        let mut missing = Vec::new();
        for &tile in tiles {
            if is_stale(&self.path(tile), TILE_TTL).await {
                missing.push(tile);
            }
        }
        missing
    }

    /// # Errors
    /// Filesystem failures.
    pub async fn store(&self, tile: (u32, u32), img: &Path) -> anyhow::Result<()> {
        tokio::fs::create_dir_all(&self.dir).await?;
        let target = self.path(tile);
        let partial = self.dir.join(format!("{}.part", uuid::Uuid::new_v4()));
        tokio::fs::copy(img, &partial)
            .await
            .with_context(|| format!("Copying tile {}", img.display()))?;
        tokio::fs::rename(&partial, &target)
            .await
            .with_context(|| format!("Storing tile {}", target.display()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn params(style: &str, buffer_km: f64) -> MapJobParams {
        MapJobParams {
            style: style.to_string(),
            buffer_km,
            overlap_degrees: 0.002,
            refresh_osm: false,
        }
    }

    #[tokio::test]
    async fn stored_tiles_are_not_missing() {
        let dir = tempfile::tempdir().expect("tempdir");
        let jar = Path::new("/mkgmap.jar");
        let cache = TileCache::new(dir.path(), &params("default", 1.0), jar);
        let tiles = [(1120, 672), (1120, 673)];
        assert_eq!(cache.missing(&tiles).await, tiles);

        let img = dir.path().join("built.img");
        std::fs::write(&img, b"tile").expect("write");
        cache.store((1120, 672), &img).await.expect("store");
        assert_eq!(cache.missing(&tiles).await, [(1120, 673)]);

        for other in [params("default", 2.0), params("cheetah-topo", 1.0)] {
            let other = TileCache::new(dir.path(), &other, jar);
            assert_eq!(other.missing(&tiles).await, tiles);
        }
    }

    #[tokio::test]
    async fn old_tiles_are_built_again() {
        let dir = tempfile::tempdir().expect("tempdir");
        let cache = TileCache::new(dir.path(), &params("default", 1.0), Path::new("/j"));
        let img = dir.path().join("built.img");
        std::fs::write(&img, b"tile").expect("write");
        cache.store((1, 2), &img).await.expect("store");
        let old = std::time::SystemTime::now() - TILE_TTL - Duration::from_secs(60);
        std::fs::File::options()
            .write(true)
            .open(cache.path((1, 2)))
            .and_then(|f| f.set_modified(old))
            .expect("age the tile");
        assert_eq!(cache.missing(&[(1, 2)]).await, [(1, 2)]);
    }
}
