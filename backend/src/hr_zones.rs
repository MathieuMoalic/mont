//! Heart rate during runs, and the time spent in each zone.

use chrono::{Local, TimeZone};
use serde::{Deserialize, Serialize};
use sqlx::SqlitePool;

use crate::profile::Profile;

/// Lowest heart rates of zones 2 to 5, in percent of the maximum.
const DEFAULT_LIMITS: [i64; 4] = [60, 70, 80, 90];
/// A longer gap between two points is a pause.
const PAUSE_SECS: i64 = 60;
/// Watch minutes whose average is further than this from the run's own are
/// from another time of the day.
const MAX_AVG_DIFFERENCE: i64 = 10;

/// Seconds in zones 1 to 5.
pub type ZoneSeconds = [i64; 5];
/// Lowest heart rates of zones 2 to 5.
pub type ZoneLimits = [i64; 4];

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct Zones {
    pub limits: ZoneLimits,
    /// The user's own limits, rather than shares of the maximum.
    pub custom: bool,
    pub max_hr: Option<i64>,
    /// Set by the user, rather than the highest value seen in a run.
    pub max_from_profile: bool,
}

impl Zones {
    /// `None` without own limits and without any maximum to derive them from.
    ///
    /// # Errors
    /// Propagates database errors.
    pub async fn load(pool: &SqlitePool) -> sqlx::Result<Option<Self>> {
        let profile = Profile::load(pool).await?;
        let seen: Option<i64> =
            sqlx::query_scalar("SELECT MAX(max_hr) FROM runs WHERE NOT is_invalid AND max_hr > 0")
                .fetch_one(pool)
                .await?;
        Ok(Self::new(&profile, seen))
    }

    #[must_use]
    pub fn new(profile: &Profile, highest_seen: Option<i64>) -> Option<Self> {
        let max_hr = profile.max_hr.or(highest_seen);
        let own = profile.zone_limits.as_ref().map(|limits| limits.0);
        let limits = own.or_else(|| max_hr.map(default_limits))?;
        Some(Self {
            limits,
            custom: own.is_some(),
            max_hr,
            max_from_profile: profile.max_hr.is_some(),
        })
    }

    fn zone(&self, hr: i64) -> usize {
        self.limits.iter().filter(|limit| hr >= **limit).count()
    }
}

fn default_limits(max_hr: i64) -> ZoneLimits {
    DEFAULT_LIMITS.map(|percent| (percent * max_hr + 99) / 100)
}

#[derive(Debug, Serialize)]
pub struct RunZones {
    pub run_id: i64,
    pub seconds: ZoneSeconds,
}

#[derive(sqlx::FromRow)]
struct RunRow {
    id: i64,
    started_at: String,
    duration_s: i64,
    avg_hr: Option<i64>,
    route_json: String,
    hr_json: Option<String>,
}

#[derive(Deserialize)]
struct Point {
    hr: Option<i64>,
    t: Option<i64>,
}

/// Heart rate over a run.
#[derive(Debug, Default)]
pub struct RunHr {
    /// `(seconds since the start, heart rate)`
    pub points: Vec<(i64, i64)>,
    /// Averages of whole minutes rather than single readings.
    per_minute: bool,
}

impl RunHr {
    #[must_use]
    pub fn zone_seconds(&self, zones: &Zones) -> Option<ZoneSeconds> {
        let mut seconds = ZoneSeconds::default();
        if self.per_minute {
            for (_, hr) in &self.points {
                seconds[zones.zone(*hr)] += 60;
            }
        } else {
            for pair in self.points.windows(2) {
                let (from, hr) = pair[0];
                let gap = pair[1].0 - from;
                if (1..=PAUSE_SECS).contains(&gap) {
                    seconds[zones.zone(hr)] += gap;
                }
            }
        }
        (seconds.iter().sum::<i64>() > 0).then_some(seconds)
    }
}

/// Zones of the runs started on or after `since` (`YYYY-MM-DD`), without those
/// that have no heart rate.
///
/// # Errors
/// Propagates database errors.
pub async fn since(pool: &SqlitePool, since: &str, zones: &Zones) -> sqlx::Result<Vec<RunZones>> {
    let rows: Vec<RunRow> = sqlx::query_as(
        "SELECT id, started_at, duration_s, avg_hr, route_json, hr_json FROM runs \
         WHERE started_at >= ? AND NOT is_invalid",
    )
    .bind(since)
    .fetch_all(pool)
    .await?;
    let mut runs = Vec::new();
    for row in rows {
        if let Some(seconds) = run_hr(pool, &row).await?.zone_seconds(zones) {
            runs.push(RunZones {
                run_id: row.id,
                seconds,
            });
        }
    }
    Ok(runs)
}

/// # Errors
/// Propagates database errors, also when the run does not exist.
pub async fn for_run(pool: &SqlitePool, id: i64) -> sqlx::Result<RunHr> {
    let row: RunRow = sqlx::query_as(
        "SELECT id, started_at, duration_s, avg_hr, route_json, hr_json FROM runs WHERE id = ?",
    )
    .bind(id)
    .fetch_one(pool)
    .await?;
    run_hr(pool, &row).await
}

async fn run_hr(pool: &SqlitePool, run: &RunRow) -> sqlx::Result<RunHr> {
    let route: Vec<Point> = serde_json::from_str(&run.route_json).unwrap_or_default();
    let mut points: Vec<(i64, i64)> = route
        .iter()
        .filter_map(|p| p.t.zip(p.hr.filter(|hr| *hr > 0)))
        .collect();
    if points.is_empty()
        && let Some(json) = &run.hr_json
    {
        points = serde_json::from_str(json).unwrap_or_default();
    }
    if points.is_empty() {
        return watch_minutes(pool, run).await;
    }
    Ok(RunHr {
        points,
        per_minute: false,
    })
}

/// The watch's minute samples during the run, which are stored in local time.
async fn watch_minutes(pool: &SqlitePool, run: &RunRow) -> sqlx::Result<RunHr> {
    let Some((avg_hr, start)) = run
        .avg_hr
        .zip(chrono::DateTime::parse_from_rfc3339(&run.started_at).ok())
    else {
        return Ok(RunHr::default());
    };
    let offset = Local.offset_from_utc_datetime(&start.naive_utc());
    let points: Vec<(i64, i64)> = sqlx::query_as(
        "SELECT ts - ?1, hr FROM activity_samples \
         WHERE ts >= ?1 AND ts < ?1 + ?2 AND hr > 0 AND hr < 255 ORDER BY ts",
    )
    .bind(start.timestamp() + i64::from(offset.local_minus_utc()))
    .bind(run.duration_s)
    .fetch_all(pool)
    .await?;
    let count = i64::try_from(points.len()).unwrap_or(i64::MAX);
    let sum: i64 = points.iter().map(|(_, hr)| hr).sum();
    if count == 0 || (sum / count - avg_hr).abs() > MAX_AVG_DIFFERENCE {
        return Ok(RunHr::default());
    }
    Ok(RunHr {
        points,
        per_minute: true,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn zones(max_hr: i64) -> Zones {
        let profile = Profile {
            max_hr: Some(max_hr),
            ..Profile::default()
        };
        Zones::new(&profile, None).unwrap()
    }

    #[test]
    fn default_limits_round_up_and_belong_to_the_higher_zone() {
        let zones = zones(195);
        assert_eq!(zones.limits, [117, 137, 156, 176]);
        assert_eq!([116, 117, 176, 210].map(|hr| zones.zone(hr)), [0, 1, 4, 4]);
    }

    #[test]
    fn own_limits_need_no_maximum() {
        let mut profile = Profile::default();
        assert_eq!(Zones::new(&profile, None), None);
        profile.zone_limits = Some(sqlx::types::Json([120, 140, 160, 175]));
        let zones = Zones::new(&profile, None).unwrap();
        assert_eq!((zones.limits, zones.custom), ([120, 140, 160, 175], true));
    }

    #[test]
    fn pauses_do_not_count() {
        let hr = RunHr {
            points: vec![(0, 100), (0, 110), (10, 130), (200, 150), (260, 150)],
            per_minute: false,
        };
        assert_eq!(hr.zone_seconds(&zones(200)), Some([10, 0, 60, 0, 0]));
    }
}
