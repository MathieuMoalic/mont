//! Who wears the watch.

use serde::Serialize;
use sqlx::{SqlitePool, types::Json};

use crate::hr_zones::ZoneLimits;

#[derive(Debug, Default, Serialize, sqlx::FromRow)]
pub struct Profile {
    /// `YYYY-MM-DD`
    pub birth_date: Option<String>,
    pub height_cm: Option<i64>,
    /// `male`, `female` or `other`.
    pub sex: Option<String>,
    pub max_hr: Option<i64>,
    /// `None` for the default shares of the maximum.
    pub zone_limits: Option<Json<ZoneLimits>>,
    /// Latest logged body weight; [`Profile::save`] leaves it alone.
    pub weight_kg: Option<f64>,
}

impl Profile {
    /// # Errors
    /// Propagates database errors.
    pub async fn load(pool: &SqlitePool) -> sqlx::Result<Self> {
        sqlx::query_as(
            "SELECT p.birth_date, p.height_cm, p.sex, p.max_hr, p.zone_limits, \
                    (SELECT weight_kg FROM weight_entries \
                     ORDER BY julianday(measured_at) DESC, id DESC LIMIT 1) AS weight_kg \
             FROM (SELECT 1) LEFT JOIN watch_profile p ON p.id = 1",
        )
        .fetch_one(pool)
        .await
    }

    /// # Errors
    /// Propagates database errors.
    pub async fn save(&self, pool: &SqlitePool) -> sqlx::Result<()> {
        sqlx::query(
            "INSERT INTO watch_profile (id, birth_date, height_cm, sex, max_hr, zone_limits) VALUES (1, ?, ?, ?, ?, ?) \
             ON CONFLICT(id) DO UPDATE SET \
               birth_date = excluded.birth_date, \
               height_cm = excluded.height_cm, \
               sex = excluded.sex, \
               max_hr = excluded.max_hr, \
               zone_limits = excluded.zone_limits",
        )
        .bind(&self.birth_date)
        .bind(self.height_cm)
        .bind(&self.sex)
        .bind(self.max_hr)
        .bind(self.zone_limits)
        .execute(pool)
        .await?;
        Ok(())
    }
}
