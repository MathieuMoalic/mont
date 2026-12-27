//! In-memory job registry and the background pipeline for map builds.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::SystemTime;

use serde::Serialize;

use crate::map_styles;
use crate::models::AppState;

use super::compile;
use super::osm_source::GeofabrikResolver;
use super::tile_cache::TileCache;

/// Finished jobs (and their temp dirs) are dropped this long after creation.
const JOB_TTL: std::time::Duration = std::time::Duration::from_secs(24 * 3600);

/// Bounds the memory and disk space of one osmium and mkgmap run, and how much
/// work a failure loses.
const TILES_PER_BATCH: usize = 8;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum JobStatus {
    Queued,
    Running,
    Done,
    Error,
}

#[derive(Debug)]
struct JobState {
    status: JobStatus,
    logs: Vec<String>,
    error: Option<String>,
    temp_dir: PathBuf,
    zip_path: Option<PathBuf>,
    created_at: SystemTime,
}

/// Read-only view of a job, as returned by `GET /maps/jobs/{id}`.
#[derive(Debug, Clone, Serialize)]
pub struct JobSnapshot {
    pub job_id: String,
    pub status: JobStatus,
    pub logs: Vec<String>,
    pub error: Option<String>,
    pub ready: bool,
}

/// Options accepted by `POST /maps/jobs`.
#[derive(Debug, Clone)]
pub struct MapJobParams {
    pub style: String,
    pub buffer_km: f64,
    pub overlap_degrees: f64,
    pub refresh_osm: bool,
}

/// Why a job's ZIP cannot be downloaded yet.
#[derive(Debug)]
pub enum DownloadError {
    UnknownJob,
    NotFinished,
    Failed(String),
}

/// Registry of in-flight map-build jobs. Cloneable handle sharing one
/// `Arc<Mutex<HashMap>>` (mirrors `RateLimitState`).
#[derive(Clone, Default)]
pub struct Jobs(Arc<Mutex<HashMap<String, JobState>>>);

impl Jobs {
    #[must_use]
    pub fn new() -> Self {
        Self(Arc::new(Mutex::new(HashMap::new())))
    }

    /// Lock the registry, recovering from poisoning (a panicked job task must
    /// not take the whole registry down).
    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<String, JobState>> {
        self.0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// Remove finished jobs older than [`JOB_TTL`], returning their temp dirs
    /// for deletion outside the lock.
    fn prune_expired(&self) -> Vec<PathBuf> {
        let expired: Vec<String> = {
            let map = self.lock();
            map.iter()
                .filter(|(_, job)| {
                    matches!(job.status, JobStatus::Done | JobStatus::Error)
                        && job.created_at.elapsed().is_ok_and(|age| age > JOB_TTL)
                })
                .map(|(id, _)| id.clone())
                .collect()
        };
        let mut temp_dirs = Vec::new();
        for id in expired {
            let mut map = self.lock();
            if let Some(job) = map.remove(&id) {
                temp_dirs.push(job.temp_dir);
            }
        }
        temp_dirs
    }

    /// Register a queued job (also prunes expired finished jobs).
    pub fn insert(&self, id: String, temp_dir: PathBuf) {
        {
            let mut map = self.lock();
            map.insert(
                id,
                JobState {
                    status: JobStatus::Queued,
                    logs: vec!["Upload received".to_string(), "Job queued".to_string()],
                    error: None,
                    temp_dir,
                    zip_path: None,
                    created_at: SystemTime::now(),
                },
            );
        }
        for dir in self.prune_expired() {
            let _ = std::fs::remove_dir_all(dir);
        }
    }

    pub fn log(&self, id: &str, message: &str) {
        let mut map = self.lock();
        if let Some(job) = map.get_mut(id) {
            job.logs.push(message.to_string());
        }
    }

    pub(crate) fn set_running(&self, id: &str) {
        let mut map = self.lock();
        if let Some(job) = map.get_mut(id) {
            job.status = JobStatus::Running;
        }
    }

    pub(crate) fn finish(&self, id: &str, zip_path: PathBuf) {
        let mut map = self.lock();
        if let Some(job) = map.get_mut(id) {
            job.status = JobStatus::Done;
            job.zip_path = Some(zip_path);
        }
    }

    pub(crate) fn fail(&self, id: &str, error: &str) {
        let mut map = self.lock();
        if let Some(job) = map.get_mut(id) {
            job.status = JobStatus::Error;
            job.error = Some(error.to_string());
        }
    }

    /// Read-only snapshot for the status endpoint.
    #[must_use]
    pub fn snapshot(&self, id: &str) -> Option<JobSnapshot> {
        let map = self.lock();
        map.get(id).map(|job| JobSnapshot {
            job_id: id.to_string(),
            status: job.status,
            logs: job.logs.clone(),
            error: job.error.clone(),
            ready: job.status == JobStatus::Done && job.zip_path.is_some(),
        })
    }

    /// The ZIP of a finished job. It stays available until the job expires, so
    /// a failed transfer can be retried.
    ///
    /// # Errors
    /// [`DownloadError`] when the job is unknown, unfinished, or failed.
    pub fn zip_path(&self, id: &str) -> Result<PathBuf, DownloadError> {
        let (status, zip_path, error) = self
            .lock()
            .get(id)
            .map(|job| (job.status, job.zip_path.clone(), job.error.clone()))
            .ok_or(DownloadError::UnknownJob)?;
        match (status, zip_path) {
            (JobStatus::Done, Some(zip_path)) => Ok(zip_path),
            (JobStatus::Done | JobStatus::Error, _) => Err(DownloadError::Failed(
                error.unwrap_or_else(|| "Job produced no ZIP".to_string()),
            )),
            _ => Err(DownloadError::NotFinished),
        }
    }
}

const TEMP_DIR_PREFIX: &str = "mont-maps-";

#[must_use]
pub fn temp_dir_for(job_id: &str) -> PathBuf {
    std::env::temp_dir().join(format!("{TEMP_DIR_PREFIX}{job_id}"))
}

/// Delete job folders older than [`JOB_TTL`]. The registry is lost on a
/// restart, so it can't clean up the folders of earlier runs.
pub fn remove_old_temp_dirs(root: &Path) {
    let Ok(entries) = std::fs::read_dir(root) else {
        return;
    };
    for entry in entries.flatten() {
        let is_old = entry
            .metadata()
            .and_then(|m| m.modified())
            .is_ok_and(|modified| modified.elapsed().is_ok_and(|age| age > JOB_TTL));
        if is_old
            && entry
                .file_name()
                .to_string_lossy()
                .starts_with(TEMP_DIR_PREFIX)
        {
            let _ = std::fs::remove_dir_all(entry.path());
        }
    }
}

/// Queue a map-build job to run in the background.
pub fn spawn(
    state: AppState,
    job_id: String,
    temp_dir: PathBuf,
    tiles: Vec<(u32, u32)>,
    params: MapJobParams,
) {
    tokio::spawn(async move {
        if let Err(error) = run_pipeline(&state, &job_id, &temp_dir, &tiles, &params).await {
            let detail = format!("{error:#}");
            state.maps_jobs.log(&job_id, &format!("Error: {detail}"));
            state.maps_jobs.fail(&job_id, &detail);
        }
    });
}

async fn run_pipeline(
    state: &AppState,
    job_id: &str,
    temp_dir: &Path,
    tiles: &[(u32, u32)],
    params: &MapJobParams,
) -> anyhow::Result<()> {
    state.maps_jobs.set_running(job_id);

    let jobs_for_progress = state.maps_jobs.clone();
    let id_for_progress = job_id.to_string();
    let progress = move |message: &str| jobs_for_progress.log(&id_for_progress, message);

    let jar = state
        .config
        .mkgmap_jar
        .clone()
        .expect("validated at job creation");
    let cache = TileCache::new(&state.config.osm_cache_dir(), params, &jar);
    let missing = if params.refresh_osm {
        tiles.to_vec()
    } else {
        cache.missing(tiles).await
    };
    progress(&format!(
        "{} tiles needed, {} already built",
        tiles.len(),
        tiles.len() - missing.len()
    ));
    if !missing.is_empty() {
        let work_dir = temp_dir.join("work");
        let built = build_tiles(state, params, &jar, &missing, &cache, &work_dir, &progress).await;
        let _ = tokio::fs::remove_dir_all(&work_dir).await;
        built?;
    }

    progress("Packaging ZIP archive");
    let zip_path = temp_dir.join("11.zip");
    zip_tiles(&cache, tiles, &zip_path)?;
    state.maps_jobs.finish(job_id, zip_path);
    Ok(())
}

/// Build `tiles` into `cache`, a batch at a time.
async fn build_tiles(
    state: &AppState,
    params: &MapJobParams,
    jar: &Path,
    tiles: &[(u32, u32)],
    cache: &TileCache,
    work_dir: &Path,
    progress: &(dyn Fn(&str) + Send + Sync),
) -> anyhow::Result<()> {
    tokio::fs::create_dir_all(work_dir).await?;
    let style_dir = if params.style == "cheetah-topo" {
        map_styles::extract_style("CheetahTopo", &work_dir.join("styles"))?
    } else {
        None
    };
    anyhow::ensure!(
        params.style != "cheetah-topo" || style_dir.is_some(),
        "CheetahTopo style files are missing from this build"
    );

    let resolution = GeofabrikResolver::new(state.config.osm_cache_dir())
        .resolve(
            &state.http,
            tiles,
            &super::osm_source::ResolveOptions {
                buffer_km: params.buffer_km,
                overlap_degrees: params.overlap_degrees,
                refresh_osm: params.refresh_osm,
            },
            work_dir,
            progress,
        )
        .await?;

    for (index, batch) in tiles.chunks(TILES_PER_BATCH).enumerate() {
        if tiles.len() > TILES_PER_BATCH {
            let done = index * TILES_PER_BATCH;
            progress(&format!("{done} of {} tiles built", tiles.len()));
        }
        let batch_dir = work_dir.join(format!("batch-{index}"));
        let built = compile::compile_tiles(
            batch,
            &resolution.pbf_path,
            jar,
            &batch_dir,
            params,
            style_dir.as_deref(),
            progress,
        )
        .await?;
        for (tile, img) in &built {
            cache.store(*tile, img).await?;
        }
        tokio::fs::remove_dir_all(&batch_dir).await?;
    }
    Ok(())
}

/// Zip the tiles as `11/<x>/<y>.img`, the layout the watch expects.
///
/// # Errors
/// Filesystem or zip-writing failures.
fn zip_tiles(cache: &TileCache, tiles: &[(u32, u32)], zip_path: &Path) -> anyhow::Result<()> {
    anyhow::ensure!(!tiles.is_empty(), "No tiles to package");
    let mut writer = zip::ZipWriter::new(std::fs::File::create(zip_path)?);
    let options = zip::write::SimpleFileOptions::default()
        .compression_method(zip::CompressionMethod::Deflated);
    for &(x, y) in tiles {
        writer.start_file(format!("11/{x}/{y}.img"), options)?;
        std::io::Write::write_all(&mut writer, &std::fs::read(cache.path((x, y)))?)?;
    }
    writer.finish()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn job_lifecycle_insert_snapshot_download() {
        let jobs = Jobs::new();
        let temp = tempfile::tempdir().expect("tempdir");
        let temp_dir = temp.path().to_path_buf();

        jobs.insert("job1".to_string(), temp_dir.clone());
        let snapshot = jobs.snapshot("job1").expect("snapshot");
        assert_eq!(snapshot.status, JobStatus::Queued);
        assert!(!snapshot.ready);
        assert_eq!(snapshot.logs.len(), 2);

        jobs.log("job1", "Step");
        assert_eq!(jobs.snapshot("job1").expect("snapshot").logs.len(), 3);

        // Not finished yet.
        assert!(matches!(
            jobs.zip_path("job1"),
            Err(DownloadError::NotFinished)
        ));

        // Failed jobs surface their error on download.
        jobs.fail("job1", "boom");
        assert!(matches!(
            jobs.zip_path("job1"),
            Err(DownloadError::Failed(message)) if message == "boom"
        ));

        jobs.insert("job2".to_string(), temp_dir.clone());
        let zip_path = temp_dir.join("11.zip");
        jobs.finish("job2", zip_path.clone());
        assert!(jobs.snapshot("job2").expect("snapshot").ready);
        for _ in 0..2 {
            assert_eq!(jobs.zip_path("job2").expect("download"), zip_path);
        }

        assert!(matches!(
            jobs.zip_path("unknown"),
            Err(DownloadError::UnknownJob)
        ));
    }

    #[test]
    fn only_old_job_folders_are_removed() {
        let root = tempfile::tempdir().expect("tempdir");
        let old = SystemTime::now() - JOB_TTL - std::time::Duration::from_secs(60);
        for (name, aged) in [
            ("mont-maps-old", true),
            ("mont-maps-new", false),
            ("other", true),
        ] {
            let dir = root.path().join(name);
            std::fs::create_dir(&dir).expect("mkdir");
            if aged {
                std::fs::File::open(&dir)
                    .and_then(|f| f.set_modified(old))
                    .expect("age the folder");
            }
        }
        remove_old_temp_dirs(root.path());
        assert!(!root.path().join("mont-maps-old").exists());
        assert!(root.path().join("mont-maps-new").exists());
        assert!(root.path().join("other").exists());
    }

    #[tokio::test]
    async fn zip_tiles_packages_the_watch_layout() {
        let temp = tempfile::tempdir().expect("tempdir");
        let params = MapJobParams {
            style: "default".to_string(),
            buffer_km: 1.0,
            overlap_degrees: 0.002,
            refresh_osm: false,
        };
        let cache = TileCache::new(temp.path(), &params, Path::new("/mkgmap.jar"));
        let img = temp.path().join("built.img");
        std::fs::write(&img, b"tile").expect("write");
        for tile in [(1120, 672), (1120, 673), (1137, 694)] {
            cache.store(tile, &img).await.expect("store");
        }

        let zip_path = temp.path().join("11.zip");
        zip_tiles(&cache, &[(1120, 672), (1137, 694)], &zip_path).expect("zip");
        let mut archive =
            zip::ZipArchive::new(std::fs::File::open(&zip_path).expect("open")).expect("archive");
        let names: Vec<String> = (0..archive.len())
            .filter_map(|i| archive.by_index(i).ok().map(|f| f.name().to_string()))
            .collect();
        assert_eq!(names, ["11/1120/672.img", "11/1137/694.img"]);

        assert!(zip_tiles(&cache, &[], &zip_path).is_err());
    }
}
