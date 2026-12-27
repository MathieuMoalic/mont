//! Health journal, caffeine and alcohol entries.

use axum::{
    Json,
    extract::{Path, State},
    http::StatusCode,
};
use serde::{Deserialize, Serialize};

use crate::{
    error::{AppError, AppResult},
    models::AppState,
};

#[derive(Serialize, sqlx::FromRow)]
pub struct HealthLogEntry {
    pub id: i64,
    /// `journal`, `caffeine` or `alcohol`.
    pub kind: String,
    /// RFC 3339, UTC.
    pub logged_at: String,
    /// Journal text.
    pub note: Option<String>,
    /// Caffeine in mg, or drink volume in ml.
    pub amount: Option<f64>,
    /// Ethanol percentage of a drink.
    pub percent: Option<f64>,
}

#[derive(Deserialize)]
pub struct CreateHealthLogEntry {
    pub kind: String,
    pub logged_at: String,
    pub note: Option<String>,
    pub amount: Option<f64>,
    pub percent: Option<f64>,
}

#[derive(Deserialize)]
pub struct UpdateHealthLogEntry {
    pub note: String,
}

fn bad_request(message: &str) -> AppError {
    (StatusCode::BAD_REQUEST, message.to_string()).into()
}

fn valid_note(note: Option<&str>) -> bool {
    note.is_some_and(|n| !n.trim().is_empty())
}

/// All journal entries, plus the caffeine and alcohol of the last two days
/// (enough for "today" in any timezone), newest first.
///
/// # Errors
/// Propagates database errors.
pub async fn list_health_log(
    State(state): State<AppState>,
) -> AppResult<Json<Vec<HealthLogEntry>>> {
    let entries = sqlx::query_as(
        "SELECT id, kind, logged_at, note, amount, percent FROM health_log \
         WHERE kind = 'journal' OR logged_at >= strftime('%Y-%m-%dT%H:%M:%SZ', 'now', '-2 days') \
         ORDER BY logged_at DESC, id DESC",
    )
    .fetch_all(&state.pool)
    .await?;
    Ok(Json(entries))
}

/// # Errors
/// Returns `BAD_REQUEST` for an incomplete entry, or a database error.
pub async fn create_health_log_entry(
    State(state): State<AppState>,
    Json(body): Json<CreateHealthLogEntry>,
) -> AppResult<(StatusCode, Json<HealthLogEntry>)> {
    let positive = |v: Option<f64>| v.is_some_and(|v| v > 0.0);
    let complete = match body.kind.as_str() {
        "journal" => valid_note(body.note.as_deref()),
        "caffeine" => positive(body.amount),
        "alcohol" => positive(body.amount) && positive(body.percent),
        _ => return Err(bad_request("kind must be journal, caffeine or alcohol")),
    };
    if !complete {
        return Err(bad_request("the entry is missing a value"));
    }
    let logged_at = chrono::DateTime::parse_from_rfc3339(&body.logged_at)
        .map_err(|_| bad_request("logged_at must be an RFC 3339 time"))?
        .to_utc()
        .format("%Y-%m-%dT%H:%M:%SZ")
        .to_string();
    let entry = sqlx::query_as(
        "INSERT INTO health_log (kind, logged_at, note, amount, percent) VALUES (?, ?, ?, ?, ?) \
         RETURNING id, kind, logged_at, note, amount, percent",
    )
    .bind(&body.kind)
    .bind(logged_at)
    .bind(&body.note)
    .bind(body.amount)
    .bind(body.percent)
    .fetch_one(&state.pool)
    .await?;
    Ok((StatusCode::CREATED, Json(entry)))
}

/// # Errors
/// Returns `BAD_REQUEST` for an empty text, `NOT_FOUND` when no journal entry
/// has this id, or a database error.
pub async fn update_health_log_entry(
    State(state): State<AppState>,
    Path(id): Path<i64>,
    Json(body): Json<UpdateHealthLogEntry>,
) -> AppResult<StatusCode> {
    if !valid_note(Some(&body.note)) {
        return Err(bad_request("the entry is empty"));
    }
    let result = sqlx::query("UPDATE health_log SET note = ? WHERE id = ? AND kind = 'journal'")
        .bind(&body.note)
        .bind(id)
        .execute(&state.pool)
        .await?;
    if result.rows_affected() == 0 {
        return Err(StatusCode::NOT_FOUND.into());
    }
    Ok(StatusCode::NO_CONTENT)
}

/// # Errors
/// Returns `NOT_FOUND` when the entry does not exist, or a database error.
pub async fn delete_health_log_entry(
    State(state): State<AppState>,
    Path(id): Path<i64>,
) -> AppResult<StatusCode> {
    let result = sqlx::query("DELETE FROM health_log WHERE id = ?")
        .bind(id)
        .execute(&state.pool)
        .await?;
    if result.rows_affected() == 0 {
        return Err(StatusCode::NOT_FOUND.into());
    }
    Ok(StatusCode::NO_CONTENT)
}
