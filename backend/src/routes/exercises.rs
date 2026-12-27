use axum::{
    Json,
    extract::{Path, Query, State},
    http::StatusCode,
};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

use crate::{error::AppResult, models::AppState, pagination::Pagination};

#[derive(Serialize, sqlx::FromRow)]
pub struct Exercise {
    pub id: i64,
    pub name: String,
    pub notes: Option<String>,
    pub muscle_group: Option<String>,
    pub equipment: Option<String>,
}

#[derive(Serialize, sqlx::FromRow)]
pub struct PersonalRecord {
    pub max_weight_kg: f64,
    pub max_weight_date: String,
    pub max_weight_reps: i64,
    pub max_reps: i64,
    pub max_reps_date: String,
    pub max_reps_weight_kg: f64,
    pub max_volume_workout: f64,
    pub max_volume_date: String,
    pub best_set_score: f64, // weight * reps
    pub best_set_date: String,
    pub best_set_weight_kg: f64,
    pub best_set_reps: i64,
}

#[derive(Deserialize)]
pub struct CreateExercise {
    pub name: String,
    pub notes: Option<String>,
    pub muscle_group: Option<String>,
    pub equipment: Option<String>,
}

#[derive(Deserialize)]
pub struct UpdateExercise {
    pub name: Option<String>,
    pub notes: Option<String>,
    pub muscle_group: Option<String>,
    pub equipment: Option<String>,
}

#[derive(Serialize, Deserialize, Clone)]
pub struct MuscleGroupCategory {
    pub name: String,
    pub color_hex: Option<String>,
}

#[derive(Serialize)]
pub struct ExerciseCategories {
    pub muscle_groups: Vec<MuscleGroupCategory>,
    pub equipment: Vec<String>,
}

#[derive(Deserialize)]
pub struct UpdateExerciseCategories {
    pub muscle_groups: Vec<MuscleGroupCategory>,
    pub equipment: Vec<String>,
}

/// # Errors
/// Returns an error if the database query fails.
pub async fn list_exercises(
    State(state): State<AppState>,
    Query(pagination): Query<Pagination>,
) -> AppResult<Json<Vec<Exercise>>> {
    let exercises = sqlx::query_as::<_, Exercise>(
        r"SELECT e.id, e.name, e.notes, e.muscle_group, e.equipment
          FROM exercises e
          LEFT JOIN workout_sets s ON s.exercise_id = e.id
          LEFT JOIN workouts w ON w.id = s.workout_id
          GROUP BY e.id
          ORDER BY MAX(s.id) DESC NULLS LAST, e.id DESC
          LIMIT ? OFFSET ?",
    )
    .bind(pagination.limit)
    .bind(pagination.offset)
    .fetch_all(&state.pool)
    .await?;
    Ok(Json(exercises))
}

#[derive(sqlx::FromRow)]
struct ExerciseCategoryRow {
    kind: String,
    name: String,
    color_hex: Option<String>,
}

/// # Errors
/// Returns an error if the database query fails.
pub async fn get_exercise_categories(
    State(state): State<AppState>,
) -> AppResult<Json<ExerciseCategories>> {
    let rows = sqlx::query_as::<_, ExerciseCategoryRow>(
        "SELECT kind, name, color_hex FROM exercise_categories ORDER BY sort_order, name",
    )
    .fetch_all(&state.pool)
    .await?;

    let mut muscle_groups = Vec::new();
    let mut equipment = Vec::new();
    for row in rows {
        if row.kind == "muscle_group" {
            muscle_groups.push(MuscleGroupCategory {
                name: row.name,
                color_hex: row.color_hex,
            });
        } else if row.kind == "equipment" {
            equipment.push(row.name);
        }
    }

    Ok(Json(ExerciseCategories {
        muscle_groups,
        equipment,
    }))
}

/// # Errors
/// Returns an error if the database query fails or request contains empty/duplicate values.
pub async fn update_exercise_categories(
    State(state): State<AppState>,
    Json(body): Json<UpdateExerciseCategories>,
) -> AppResult<StatusCode> {
    let mut seen_muscle = HashSet::new();
    let mut seen_equipment = HashSet::new();

    for mg in &body.muscle_groups {
        let name = mg.name.trim();
        if name.is_empty() {
            return Err((
                StatusCode::BAD_REQUEST,
                "Muscle group names cannot be empty".to_string(),
            )
                .into());
        }
        if !seen_muscle.insert(name.to_lowercase()) {
            return Err((
                StatusCode::BAD_REQUEST,
                format!("Duplicate muscle group: {name}"),
            )
                .into());
        }
    }

    for eq in &body.equipment {
        let name = eq.trim();
        if name.is_empty() {
            return Err((
                StatusCode::BAD_REQUEST,
                "Equipment names cannot be empty".to_string(),
            )
                .into());
        }
        if !seen_equipment.insert(name.to_lowercase()) {
            return Err((
                StatusCode::BAD_REQUEST,
                format!("Duplicate equipment: {name}"),
            )
                .into());
        }
    }

    let mut tx = state.pool.begin().await?;
    sqlx::query("DELETE FROM exercise_categories")
        .execute(&mut *tx)
        .await?;

    for (sort_order, mg) in (0_i64..).zip(body.muscle_groups.iter()) {
        sqlx::query(
            "INSERT INTO exercise_categories (kind, name, color_hex, sort_order) VALUES ('muscle_group', ?, ?, ?)",
        )
        .bind(mg.name.trim())
        .bind(mg.color_hex.as_deref())
        .bind(sort_order)
        .execute(&mut *tx)
        .await?;
    }

    for (sort_order, eq) in (0_i64..).zip(body.equipment.iter()) {
        sqlx::query(
            "INSERT INTO exercise_categories (kind, name, color_hex, sort_order) VALUES ('equipment', ?, NULL, ?)",
        )
        .bind(eq.trim())
        .bind(sort_order)
        .execute(&mut *tx)
        .await?;
    }

    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}

/// # Errors
/// Returns an error if the database query fails or the name+equipment combination is a duplicate.
pub async fn create_exercise(
    State(state): State<AppState>,
    Json(body): Json<CreateExercise>,
) -> AppResult<(StatusCode, Json<Exercise>)> {
    if body.name.trim().is_empty() {
        return Err((
            StatusCode::BAD_REQUEST,
            "Exercise name cannot be empty".to_string(),
        )
            .into());
    }

    let exercise = sqlx::query_as::<_, Exercise>(
        "INSERT INTO exercises (name, notes, muscle_group, equipment) VALUES (?, ?, ?, ?) RETURNING id, name, notes, muscle_group, equipment",
    )
    .bind(&body.name)
    .bind(&body.notes)
    .bind(&body.muscle_group)
    .bind(&body.equipment)
    .fetch_one(&state.pool)
    .await
    .map_err(|e| -> crate::error::AppError {
        if matches!(e, sqlx::Error::Database(ref db_err) if db_err.is_unique_violation()) {
            let name = &body.name;
            let equipment_info = body.equipment.as_deref().unwrap_or("no equipment");
            (StatusCode::CONFLICT, format!("Exercise '{name}' with {equipment_info} already exists")).into()
        } else {
            e.into()
        }
    })?;
    Ok((StatusCode::CREATED, Json(exercise)))
}

/// # Errors
/// Returns `NOT_FOUND` if the exercise doesn't exist, or an error if the query fails
/// or the name+equipment combination conflicts with an existing exercise.
pub async fn update_exercise(
    State(state): State<AppState>,
    Path(id): Path<i64>,
    Json(body): Json<UpdateExercise>,
) -> AppResult<Json<Exercise>> {
    if let Some(ref name) = body.name
        && name.trim().is_empty()
    {
        return Err((
            StatusCode::BAD_REQUEST,
            "Exercise name cannot be empty".to_string(),
        )
            .into());
    }

    // Verify exercise exists
    let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM exercises WHERE id = ?)")
        .bind(id)
        .fetch_one(&state.pool)
        .await?;
    if !exists {
        return Err(StatusCode::NOT_FOUND.into());
    }

    // Build dynamic UPDATE query based on provided fields
    let mut updates = Vec::new();

    if body.name.is_some() {
        updates.push("name = ?");
    }
    if body.notes.is_some() || body.notes == Some(String::new()) {
        updates.push("notes = ?");
    }
    if body.muscle_group.is_some() || body.muscle_group == Some(String::new()) {
        updates.push("muscle_group = ?");
    }
    if body.equipment.is_some() || body.equipment == Some(String::new()) {
        updates.push("equipment = ?");
    }

    if updates.is_empty() {
        // No fields to update, just return existing exercise
        let exercise = sqlx::query_as::<_, Exercise>(
            "SELECT id, name, notes, muscle_group, equipment FROM exercises WHERE id = ?",
        )
        .bind(id)
        .fetch_one(&state.pool)
        .await?;
        return Ok(Json(exercise));
    }

    let mut query = String::from("UPDATE exercises SET ");
    query.push_str(&updates.join(", "));
    query.push_str(" WHERE id = ? RETURNING id, name, notes, muscle_group, equipment");

    let mut q = sqlx::query_as::<_, Exercise>(&query);
    if let Some(ref name) = body.name {
        q = q.bind(name);
    }
    if body.notes.is_some() {
        q = q.bind(&body.notes);
    }
    if body.muscle_group.is_some() {
        q = q.bind(&body.muscle_group);
    }
    if body.equipment.is_some() {
        q = q.bind(&body.equipment);
    }
    q = q.bind(id);

    let exercise = q
        .fetch_one(&state.pool)
        .await
        .map_err(|e| -> crate::error::AppError {
            if matches!(e, sqlx::Error::Database(ref db_err) if db_err.is_unique_violation()) {
                let name = body.name.as_deref().unwrap_or("exercise");
                let equipment_info = body.equipment.as_deref().unwrap_or("no equipment");
                (
                    StatusCode::CONFLICT,
                    format!("Exercise '{name}' with {equipment_info} already exists"),
                )
                    .into()
            } else {
                e.into()
            }
        })?;

    Ok(Json(exercise))
}

#[derive(Serialize, sqlx::FromRow)]
pub struct ExerciseHistoryPoint {
    pub workout_date: String,
    pub max_weight_kg: f64,
    pub reps_at_max: i64,
    pub total_sets: i64,
    pub total_reps: i64,
    pub total_volume: f64,
}

/// # Errors
/// Returns `NOT_FOUND` if the exercise doesn't exist, or an error if the query fails.
pub async fn exercise_history(
    State(state): State<AppState>,
    Path(id): Path<i64>,
    Query(pagination): Query<Pagination>,
) -> AppResult<Json<Vec<ExerciseHistoryPoint>>> {
    // Verify exercise exists
    let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM exercises WHERE id = ?)")
        .bind(id)
        .fetch_one(&state.pool)
        .await?;
    if !exists {
        return Err(StatusCode::NOT_FOUND.into());
    }

    let points = sqlx::query_as::<_, ExerciseHistoryPoint>(
        r"SELECT * FROM (SELECT
              w.id                            AS workout_id,
              w.started_at                    AS workout_date,
              MAX(s.weight_kg)                AS max_weight_kg,
              (SELECT s2.reps
               FROM workout_sets s2
               WHERE s2.workout_id = w.id AND s2.exercise_id = ?
               ORDER BY s2.weight_kg DESC, s2.reps DESC
               LIMIT 1)                       AS reps_at_max,
              COUNT(*)                        AS total_sets,
              SUM(s.reps)                     AS total_reps,
              SUM(CAST(s.reps AS REAL) * s.weight_kg) AS total_volume
          FROM workout_sets s
          JOIN workouts w ON w.id = s.workout_id
          WHERE s.exercise_id = ?
          GROUP BY w.id
          ORDER BY w.started_at DESC, w.id DESC
          LIMIT ? OFFSET ?)
          ORDER BY workout_date ASC, workout_id ASC",
    )
    .bind(id)
    .bind(id)
    .bind(pagination.limit)
    .bind(pagination.offset)
    .fetch_all(&state.pool)
    .await?;

    Ok(Json(points))
}

/// # Errors
/// Returns `NOT_FOUND` if the exercise doesn't exist, or an error if the query fails.
pub async fn exercise_personal_records(
    State(state): State<AppState>,
    Path(id): Path<i64>,
) -> AppResult<Json<PersonalRecord>> {
    // Verify exercise exists
    let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM exercises WHERE id = ?)")
        .bind(id)
        .fetch_one(&state.pool)
        .await?;
    if !exists {
        return Err(StatusCode::NOT_FOUND.into());
    }

    // Query for all PR records in one go
    let pr = sqlx::query_as::<_, PersonalRecord>(
        r"WITH exercise_sets AS (
              SELECT s.weight_kg, s.reps, w.started_at, 
                     (s.weight_kg * CAST(s.reps AS REAL)) as set_score
              FROM workout_sets s
              JOIN workouts w ON w.id = s.workout_id
              WHERE s.exercise_id = ?
          ),
          workout_volumes AS (
              SELECT w.started_at, SUM(s.weight_kg * CAST(s.reps AS REAL)) as volume
              FROM workout_sets s
              JOIN workouts w ON w.id = s.workout_id
              WHERE s.exercise_id = ?
              GROUP BY w.id
          ),
          max_weight AS (
              SELECT weight_kg, started_at, reps
              FROM exercise_sets
              ORDER BY weight_kg DESC, reps DESC
              LIMIT 1
          ),
          max_reps AS (
              SELECT reps, started_at, weight_kg
              FROM exercise_sets
              ORDER BY reps DESC, weight_kg DESC
              LIMIT 1
          ),
          max_volume AS (
              SELECT volume, started_at
              FROM workout_volumes
              ORDER BY volume DESC
              LIMIT 1
          ),
          best_set AS (
              SELECT set_score, started_at, weight_kg, reps
              FROM exercise_sets
              ORDER BY set_score DESC
              LIMIT 1
          )
          SELECT
              (SELECT weight_kg FROM max_weight) as max_weight_kg,
              (SELECT started_at FROM max_weight) as max_weight_date,
              (SELECT reps FROM max_weight) as max_weight_reps,
              (SELECT reps FROM max_reps) as max_reps,
              (SELECT started_at FROM max_reps) as max_reps_date,
              (SELECT weight_kg FROM max_reps) as max_reps_weight_kg,
              (SELECT volume FROM max_volume) as max_volume_workout,
              (SELECT started_at FROM max_volume) as max_volume_date,
              (SELECT set_score FROM best_set) as best_set_score,
              (SELECT started_at FROM best_set) as best_set_date,
              (SELECT weight_kg FROM best_set) as best_set_weight_kg,
              (SELECT reps FROM best_set) as best_set_reps",
    )
    .bind(id)
    .bind(id)
    .fetch_one(&state.pool)
    .await?;

    Ok(Json(pr))
}
