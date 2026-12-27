//! `VO₂max` estimated from the fastest stretch of each run, with the race
//! formula of Daniels and Gilbert. It assumes an all-out effort, so easy runs
//! give low values and only the best ones mean something.

use serde::{Deserialize, Serialize};
use sqlx::SqlitePool;

use crate::routes::runs::haversine_m;

/// 4.8 km is a 5 km race as a watch often measures it.
const STRETCHES_M: [f64; 6] = [3_000.0, 4_800.0, 5_000.0, 10_000.0, 21_097.5, 42_195.0];
/// Faster than any 3 km race: a GPS error.
const MAX_SPEED_M_S: f64 = 7.0;

#[derive(Debug, Serialize)]
pub struct RunVo2max {
    pub run_id: i64,
    pub vo2max: f64,
    /// The stretch it comes from.
    pub distance_m: f64,
    pub duration_s: f64,
}

#[derive(Deserialize)]
struct Point {
    lat: f64,
    lon: f64,
    t: Option<i64>,
}

/// Runs shorter than 3 km are left out.
///
/// # Errors
/// Propagates database errors.
pub async fn all(pool: &SqlitePool) -> sqlx::Result<Vec<RunVo2max>> {
    let rows: Vec<(i64, i64, f64, String)> = sqlx::query_as(
        "SELECT id, duration_s, distance_m, route_json FROM runs \
         WHERE NOT is_invalid AND duration_s > 0 AND distance_m >= ?",
    )
    .bind(STRETCHES_M[0])
    .fetch_all(pool)
    .await?;
    Ok(rows
        .into_iter()
        .filter_map(|(run_id, duration_s, distance_m, route)| {
            let route: Vec<Point> = serde_json::from_str(&route).unwrap_or_default();
            #[allow(clippy::cast_precision_loss)]
            let whole = (distance_m, duration_s as f64);
            let (vo2max, (distance_m, duration_s)) = best(&track(&route), whole)?;
            Some(RunVo2max {
                run_id,
                vo2max,
                distance_m,
                duration_s,
            })
        })
        .collect())
}

/// `(metres, seconds)` since the start at each point.
#[allow(clippy::cast_precision_loss)]
fn track(route: &[Point]) -> Vec<(f64, f64)> {
    let mut distance = 0.0;
    let mut previous: Option<&Point> = None;
    route
        .iter()
        .filter_map(|p| {
            let t = p.t?;
            if let Some(prev) = previous {
                distance += haversine_m(prev.lat, prev.lon, p.lat, p.lon);
            }
            previous = Some(p);
            Some((distance, t as f64))
        })
        .collect()
}

fn best(track: &[(f64, f64)], whole: (f64, f64)) -> Option<(f64, (f64, f64))> {
    STRETCHES_M
        .iter()
        .filter_map(|length| fastest(track, *length))
        .chain([whole])
        .filter(|(distance, secs)| *secs > 0.0 && distance / secs < MAX_SPEED_M_S)
        .map(|(distance, secs)| (daniels(distance, secs), (distance, secs)))
        .max_by(|a, b| a.0.total_cmp(&b.0))
}

/// The fastest stretch of at least `length` metres.
fn fastest(track: &[(f64, f64)], length: f64) -> Option<(f64, f64)> {
    let mut start = 0;
    let mut best: Option<(f64, f64)> = None;
    for end in 0..track.len() {
        while start < end && track[end].0 - track[start + 1].0 >= length {
            start += 1;
        }
        let distance = track[end].0 - track[start].0;
        let secs = track[end].1 - track[start].1;
        if distance >= length && best.is_none_or(|(d, s)| secs * d < s * distance) {
            best = Some((distance, secs));
        }
    }
    best
}

fn daniels(distance_m: f64, secs: f64) -> f64 {
    let minutes = secs / 60.0;
    let speed = distance_m / minutes;
    let cost = 0.000_104f64.mul_add(speed * speed, 0.182_258f64.mul_add(speed, -4.6));
    let share = 0.298_955_8f64.mul_add(
        (-0.193_260_5 * minutes).exp(),
        0.189_439_3f64.mul_add((-0.012_778 * minutes).exp(), 0.8),
    );
    cost / share
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_the_published_tables() {
        for (distance, secs, expected) in [
            (5_000.0, 19.0 * 60.0 + 57.0, 50.0),
            (42_195.0, 3.0 * 3600.0 + 10.0 * 60.0 + 49.0, 50.0),
        ] {
            let vo2max = daniels(distance, secs);
            assert!((vo2max - expected).abs() < 0.2, "{vo2max}");
        }
    }

    #[test]
    fn a_wait_at_the_start_does_not_count() {
        let mut track = vec![(0.0, 0.0)];
        track.extend((0..=500).map(|i| (f64::from(i) * 10.0, f64::from(i).mul_add(2.4, 200.0))));
        let (_, (distance, secs)) = best(&track, (5_000.0, 1_400.0)).unwrap();
        assert!((secs / distance - 0.24).abs() < 1e-6);
    }

    #[test]
    fn a_gps_jump_is_not_a_record() {
        let track = [(0.0, 0.0), (10.0, 5.0), (4_000.0, 6.0), (4_010.0, 1_800.0)];
        let (_, stretch) = best(&track, (4_010.0, 1_800.0)).unwrap();
        assert!(stretch.1 > 1_700.0);
    }
}
