use axum::{
    Json,
    extract::{Path, Query, State},
    http::StatusCode,
};
use serde::{Deserialize, Serialize};

use crate::{error::AppResult, models::AppState, pagination::Pagination};

#[derive(Serialize, sqlx::FromRow)]
pub struct WorkoutSummary {
    pub id: i64,
    pub started_at: String,
    pub finished_at: Option<String>,
    pub notes: Option<String>,
    pub set_count: i64,
}

#[derive(Serialize)]
pub struct WorkoutDetail {
    pub id: i64,
    pub started_at: String,
    pub finished_at: Option<String>,
    pub notes: Option<String>,
    pub sets: Vec<WorkoutSetRow>,
}

#[derive(Serialize, sqlx::FromRow)]
pub struct WorkoutSetRow {
    pub id: i64,
    pub exercise_id: i64,
    pub exercise_name: String,
    pub muscle_group: Option<String>,
    pub set_number: i64,
    pub reps: i64,
    pub weight_kg: f64,
    pub logged_at: String,
}

#[derive(sqlx::FromRow)]
struct WorkoutRow {
    id: i64,
    started_at: String,
    finished_at: Option<String>,
    notes: Option<String>,
}

#[derive(Deserialize)]
pub struct AddSet {
    pub exercise_id: i64,
    pub set_number: i64,
    pub reps: i64,
    pub weight_kg: f64,
    /// RFC 3339; now when absent. Lets an undone deletion keep its time.
    pub logged_at: Option<String>,
}

/// A set of the last earlier workout that had the exercise.
#[derive(Serialize, sqlx::FromRow)]
pub struct PreviousSet {
    pub exercise_id: i64,
    pub reps: i64,
    pub weight_kg: f64,
    pub workout_date: String,
}

#[derive(Deserialize)]
pub struct UpdateWorkout {
    pub notes: Option<String>,
}

#[derive(Deserialize)]
pub struct UpdateSet {
    pub reps: Option<i64>,
    pub weight_kg: Option<f64>,
}

/// # Errors
/// Returns an error if the database query fails.
pub async fn list_workouts(
    State(state): State<AppState>,
    Query(pagination): Query<Pagination>,
) -> AppResult<Json<Vec<WorkoutSummary>>> {
    let workouts = sqlx::query_as::<_, WorkoutSummary>(
        r"SELECT w.id,
                  COALESCE(MIN(s.logged_at), w.started_at) as started_at,
                  MAX(s.logged_at) as finished_at,
                  w.notes,
                  COUNT(s.id) as set_count
           FROM workouts w
           LEFT JOIN workout_sets s ON s.workout_id = w.id
           GROUP BY w.id
           ORDER BY COALESCE(MAX(s.logged_at), w.started_at) DESC
           LIMIT ? OFFSET ?",
    )
    .bind(pagination.limit)
    .bind(pagination.offset)
    .fetch_all(&state.pool)
    .await?;
    Ok(Json(workouts))
}

/// # Errors
/// Returns an error if the database insert fails.
pub async fn create_workout(
    State(state): State<AppState>,
) -> AppResult<(StatusCode, Json<WorkoutSummary>)> {
    let workout = sqlx::query_as::<_, WorkoutSummary>(
        "INSERT INTO workouts DEFAULT VALUES \
         RETURNING id, started_at, finished_at, notes, 0 as set_count",
    )
    .fetch_one(&state.pool)
    .await?;
    Ok((StatusCode::CREATED, Json(workout)))
}

/// # Errors
/// Returns `NOT_FOUND` if the workout doesn't exist, or an error if the query fails.
pub async fn get_workout(
    State(state): State<AppState>,
    Path(id): Path<i64>,
) -> AppResult<Json<WorkoutDetail>> {
    let row = sqlx::query_as::<_, WorkoutRow>(
        "SELECT id, started_at, finished_at, notes FROM workouts WHERE id = ?",
    )
    .bind(id)
    .fetch_optional(&state.pool)
    .await?
    .ok_or(StatusCode::NOT_FOUND)?;

    let sets = sqlx::query_as::<_, WorkoutSetRow>(
        r"SELECT s.id, s.exercise_id,
                  CASE WHEN e.equipment IS NOT NULL AND e.equipment != ''
                       THEN e.name || ' (' || e.equipment || ')'
                       ELSE e.name
                  END as exercise_name,
                  e.muscle_group,
                  s.set_number, s.reps, s.weight_kg, s.logged_at
           FROM workout_sets s
           JOIN exercises e ON e.id = s.exercise_id
           WHERE s.workout_id = ?
           ORDER BY datetime(s.logged_at), s.id",
    )
    .bind(id)
    .fetch_all(&state.pool)
    .await?;

    Ok(Json(WorkoutDetail {
        id: row.id,
        started_at: row.started_at,
        finished_at: row.finished_at,
        notes: row.notes,
        sets,
    }))
}

/// `GET /workouts/{id}/previous-sets` — for every exercise, the sets of the
/// last workout before this one that had it.
///
/// # Errors
/// Returns an error if the database query fails.
pub async fn previous_sets(
    State(state): State<AppState>,
    Path(id): Path<i64>,
) -> AppResult<Json<Vec<PreviousSet>>> {
    let sets = sqlx::query_as::<_, PreviousSet>(
        r"WITH earlier AS (
              SELECT s.id, s.exercise_id, s.reps, s.weight_kg, s.logged_at,
                     w.started_at AS workout_date,
                     DENSE_RANK() OVER (
                         PARTITION BY s.exercise_id
                         ORDER BY datetime(w.started_at) DESC, w.id DESC
                     ) AS age
              FROM workout_sets s
              JOIN workouts w ON w.id = s.workout_id
              WHERE (datetime(w.started_at), w.id) <
                    (SELECT datetime(started_at), id FROM workouts WHERE id = ?)
          )
          SELECT exercise_id, reps, weight_kg, workout_date
          FROM earlier
          WHERE age = 1
          ORDER BY exercise_id, datetime(logged_at), id",
    )
    .bind(id)
    .fetch_all(&state.pool)
    .await?;
    Ok(Json(sets))
}

/// # Errors
/// Returns `NOT_FOUND` if the workout doesn't exist.
pub async fn update_workout(
    State(state): State<AppState>,
    Path(id): Path<i64>,
    Json(body): Json<UpdateWorkout>,
) -> AppResult<Json<WorkoutSummary>> {
    let workout = sqlx::query_as::<_, WorkoutSummary>(
        r"UPDATE workouts SET notes = COALESCE(?, notes)
          WHERE id = ?
          RETURNING id, started_at, finished_at, notes,
              (SELECT COUNT(*) FROM workout_sets WHERE workout_id = workouts.id) as set_count",
    )
    .bind(&body.notes)
    .bind(id)
    .fetch_optional(&state.pool)
    .await?
    .ok_or(StatusCode::NOT_FOUND)?;
    Ok(Json(workout))
}

/// # Errors
/// Returns an error if the database insert fails (e.g. invalid workout or exercise id),
/// or `BAD_REQUEST` if `set_number`, `reps`, `weight_kg` or `logged_at` are invalid.
pub async fn add_set(
    State(state): State<AppState>,
    Path(workout_id): Path<i64>,
    Json(body): Json<AddSet>,
) -> AppResult<(StatusCode, Json<WorkoutSetRow>)> {
    if body.set_number <= 0 {
        return Err((
            StatusCode::BAD_REQUEST,
            "Set number must be positive".to_string(),
        )
            .into());
    }
    if body.reps < 0 {
        return Err((
            StatusCode::BAD_REQUEST,
            "Reps cannot be negative".to_string(),
        )
            .into());
    }
    if body.weight_kg < 0.0 {
        return Err((
            StatusCode::BAD_REQUEST,
            "Weight cannot be negative".to_string(),
        )
            .into());
    }
    let logged_at = body
        .logged_at
        .map(|t| chrono::DateTime::parse_from_rfc3339(&t))
        .transpose()
        .map_err(|_| (StatusCode::BAD_REQUEST, "Invalid `logged_at`".to_string()))?
        .map(|t| t.to_utc().format("%Y-%m-%d %H:%M:%S").to_string());
    let set = sqlx::query_as::<_, WorkoutSetRow>(
        r"INSERT INTO workout_sets
               (workout_id, exercise_id, set_number, reps, weight_kg, logged_at)
           VALUES (?, ?, ?, ?, ?, COALESCE(?, datetime('now')))
           RETURNING id, exercise_id,
               (SELECT CASE WHEN equipment IS NOT NULL AND equipment != ''
                            THEN name || ' (' || equipment || ')'
                            ELSE name
                       END FROM exercises WHERE id = exercise_id) as exercise_name,
               (SELECT muscle_group FROM exercises WHERE id = exercise_id) as muscle_group,
               set_number, reps, weight_kg, logged_at",
    )
    .bind(workout_id)
    .bind(body.exercise_id)
    .bind(body.set_number)
    .bind(body.reps)
    .bind(body.weight_kg)
    .bind(logged_at)
    .fetch_one(&state.pool)
    .await?;
    Ok((StatusCode::CREATED, Json(set)))
}

/// # Errors
/// Returns `NOT_FOUND` if the workout doesn't exist.
pub async fn delete_workout(
    State(state): State<AppState>,
    Path(id): Path<i64>,
) -> AppResult<StatusCode> {
    let result = sqlx::query("DELETE FROM workouts WHERE id = ?")
        .bind(id)
        .execute(&state.pool)
        .await?;
    if result.rows_affected() == 0 {
        return Err(StatusCode::NOT_FOUND.into());
    }
    Ok(StatusCode::NO_CONTENT)
}

/// # Errors
/// Returns `NOT_FOUND` if the set doesn't exist in that workout.
pub async fn delete_set(
    State(state): State<AppState>,
    Path((workout_id, set_id)): Path<(i64, i64)>,
) -> AppResult<StatusCode> {
    let result = sqlx::query("DELETE FROM workout_sets WHERE id = ? AND workout_id = ?")
        .bind(set_id)
        .bind(workout_id)
        .execute(&state.pool)
        .await?;
    if result.rows_affected() == 0 {
        return Err(StatusCode::NOT_FOUND.into());
    }
    Ok(StatusCode::NO_CONTENT)
}

/// # Errors
/// Returns `NOT_FOUND` if the set doesn't exist in that workout,
/// or `BAD_REQUEST` if `reps` or `weight_kg` are invalid.
pub async fn update_set(
    State(state): State<AppState>,
    Path((workout_id, set_id)): Path<(i64, i64)>,
    Json(body): Json<UpdateSet>,
) -> AppResult<Json<WorkoutSetRow>> {
    if let Some(reps) = body.reps
        && reps < 0
    {
        return Err((
            StatusCode::BAD_REQUEST,
            "Reps cannot be negative".to_string(),
        )
            .into());
    }
    if let Some(weight) = body.weight_kg
        && weight < 0.0
    {
        return Err((
            StatusCode::BAD_REQUEST,
            "Weight cannot be negative".to_string(),
        )
            .into());
    }

    let set = sqlx::query_as::<_, WorkoutSetRow>(
        r"UPDATE workout_sets SET
              reps = COALESCE(?, reps),
              weight_kg = COALESCE(?, weight_kg)
          WHERE id = ? AND workout_id = ?
          RETURNING id, exercise_id,
              (SELECT CASE WHEN equipment IS NOT NULL AND equipment != ''
                           THEN name || ' (' || equipment || ')'
                           ELSE name
                      END FROM exercises WHERE id = exercise_id) as exercise_name,
              (SELECT muscle_group FROM exercises WHERE id = exercise_id) as muscle_group,
              set_number, reps, weight_kg, logged_at",
    )
    .bind(body.reps)
    .bind(body.weight_kg)
    .bind(set_id)
    .bind(workout_id)
    .fetch_optional(&state.pool)
    .await?
    .ok_or(StatusCode::NOT_FOUND)?;

    Ok(Json(set))
}
