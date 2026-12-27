//! The wearer's profile, sent to the watch at every sync.

use axum::{Json, extract::State, http::StatusCode};
use chrono::{Datelike, NaiveDate};
use serde::Deserialize;

use crate::{error::AppResult, hr_zones::ZoneLimits, models::AppState, profile::Profile};

#[derive(Deserialize)]
pub struct UpdateProfile {
    /// `YYYY-MM-DD`
    pub birth_date: Option<String>,
    pub height_cm: Option<i64>,
    pub sex: Option<String>,
    pub max_hr: Option<i64>,
    pub zone_limits: Option<ZoneLimits>,
}

/// # Errors
/// Propagates database errors.
pub async fn get_profile(State(state): State<AppState>) -> AppResult<Json<Profile>> {
    Ok(Json(Profile::load(&state.pool).await?))
}

/// # Errors
/// Returns `BAD_REQUEST` for an implausible value, or a database error.
pub async fn update_profile(
    State(state): State<AppState>,
    Json(body): Json<UpdateProfile>,
) -> AppResult<StatusCode> {
    let birth_date = body
        .birth_date
        .map(|d| NaiveDate::parse_from_str(&d, "%Y-%m-%d"))
        .transpose()
        .map_err(|_| (StatusCode::BAD_REQUEST, "invalid birth_date".to_string()))?;
    let tomorrow = chrono::Utc::now().date_naive() + chrono::Days::new(1);
    let error = if birth_date.is_some_and(|d| d.year() < 1900 || d > tomorrow) {
        "birth_date must be between 1900 and today"
    } else if body.height_cm.is_some_and(|h| !(50..=250).contains(&h)) {
        "height_cm must be between 50 and 250"
    } else if body
        .sex
        .as_deref()
        .is_some_and(|s| !["male", "female", "other"].contains(&s))
    {
        "sex must be male, female or other"
    } else if body.max_hr.is_some_and(|hr| !(120..=230).contains(&hr)) {
        "max_hr must be between 120 and 230"
    } else if body.zone_limits.is_some_and(|z| {
        z[0] < 60 || z[3] >= body.max_hr.unwrap_or(230) || !z.is_sorted_by(|a, b| a < b)
    }) {
        "zone limits must increase, from 60 to below the maximum heart rate"
    } else {
        ""
    };
    if !error.is_empty() {
        return Err((StatusCode::BAD_REQUEST, error.to_string()).into());
    }
    Profile {
        birth_date: birth_date.map(|d| d.to_string()),
        height_cm: body.height_cm,
        sex: body.sex,
        max_hr: body.max_hr,
        zone_limits: body.zone_limits.map(sqlx::types::Json),
        weight_kg: None,
    }
    .save(&state.pool)
    .await?;
    Ok(StatusCode::NO_CONTENT)
}
