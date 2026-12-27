use crate::rate_limit::{RateLimitState, rate_limit_middleware};
use crate::routes::{
    auth, ble, calories, exercises, health, health_log, hyrox, issues, maps, meals, profile, runs,
    weight, workouts,
};
use crate::{
    auth_middleware::require_auth,
    config::Config,
    embedded_web::serve_embedded_web,
    logging::{access_log, log_payloads},
    models::AppState,
};

use axum::extract::DefaultBodyLimit;
use axum::middleware::{from_fn, from_fn_with_state};
use axum::routing::{delete, get, patch, post, put};
use axum::{Json, Router};
use serde::Serialize;

use tower::ServiceBuilder;
use tower_http::cors::{Any, CorsLayer};
use tower_http::request_id::{MakeRequestUuid, PropagateRequestIdLayer, SetRequestIdLayer};

async fn healthz() -> Json<&'static str> {
    Json("ok")
}

#[derive(Serialize)]
struct VersionInfo {
    version: &'static str,
}

async fn version() -> Json<VersionInfo> {
    Json(VersionInfo {
        version: env!("CARGO_PKG_VERSION"),
    })
}

fn cors_layer(config: &Config) -> CorsLayer {
    let cors = CorsLayer::new().allow_methods(Any).allow_headers(Any);
    if let Some(origin) = &config.cors_origin {
        cors.allow_origin(
            origin
                .parse::<axum::http::HeaderValue>()
                .expect("Invalid CORS origin"),
        )
    } else {
        tracing::warn!("CORS configured to allow any origin - not secure for production!");
        cors.allow_origin(Any)
    }
}

#[allow(clippy::needless_pass_by_value, clippy::too_many_lines)]
pub fn build_app(state: AppState) -> Router {
    let request_id_layer = ServiceBuilder::new()
        .layer(SetRequestIdLayer::x_request_id(MakeRequestUuid))
        .layer(PropagateRequestIdLayer::x_request_id());

    let rate_limit_state = RateLimitState::new();

    // Their bodies carry passwords, login tokens or the watch key, so they must
    // stay out of the payload log.
    let secret_routes = Router::new()
        .route("/ble/companion-config", get(ble::companion_config_handler))
        .route_layer(from_fn_with_state(state.clone(), require_auth))
        .route("/auth/login", post(auth::login))
        .route("/auth/refresh", post(auth::refresh));

    let public_routes = Router::new()
        .route("/healthz", get(healthz))
        .route("/version", get(version))
        .route("/ble/ws", get(ble::ws_handler));

    let protected_routes = Router::new()
        .route(
            "/exercises",
            get(exercises::list_exercises).post(exercises::create_exercise),
        )
        .route(
            "/exercise-categories",
            get(exercises::get_exercise_categories).put(exercises::update_exercise_categories),
        )
        .route("/exercises/{id}", patch(exercises::update_exercise))
        .route("/exercises/{id}/history", get(exercises::exercise_history))
        .route(
            "/exercises/{id}/pr",
            get(exercises::exercise_personal_records),
        )
        .route("/ble/status", get(ble::status_handler))
        .route("/ble/debug", get(ble::debug_handler))
        .route("/ble/sync-log", get(ble::sync_log_handler))
        .route("/health/daily", get(health::list_daily_health))
        .route("/health/sleep", get(health::list_sleep))
        .route("/health/morning", get(health::morning))
        .route(
            "/health/log",
            get(health_log::list_health_log).post(health_log::create_health_log_entry),
        )
        .route(
            "/health/log/{id}",
            patch(health_log::update_health_log_entry).delete(health_log::delete_health_log_entry),
        )
        .route(
            "/health/pictures",
            post(health::upload_picture).get(health::list_pictures),
        )
        .route(
            "/health/pictures/{picture_date}",
            get(health::get_picture).delete(health::delete_picture),
        )
        .route(
            "/workouts",
            get(workouts::list_workouts).post(workouts::create_workout),
        )
        .route("/hyrox-days", get(hyrox::list_hyrox_days))
        .route(
            "/hyrox-days/{day}",
            put(hyrox::upsert_hyrox_day).delete(hyrox::delete_hyrox_day),
        )
        .route(
            "/workouts/{id}",
            get(workouts::get_workout)
                .delete(workouts::delete_workout)
                .patch(workouts::update_workout),
        )
        .route("/workouts/{id}/sets", post(workouts::add_set))
        .route("/workouts/{id}/previous-sets", get(workouts::previous_sets))
        .route(
            "/workouts/{id}/sets/{set_id}",
            delete(workouts::delete_set).patch(workouts::update_set),
        )
        .route(
            "/weight",
            get(weight::list_weight).post(weight::create_weight_entry),
        )
        .route(
            "/weight/{id}",
            delete(weight::delete_weight_entry).patch(weight::update_weight_entry),
        )
        .route(
            "/issues",
            get(issues::list_issue_reports).post(issues::create_issue_report),
        )
        .route("/meals", get(meals::list_meals).post(meals::create_meal))
        .route(
            "/meals/{id}",
            get(meals::get_meal)
                .patch(meals::update_meal)
                .delete(meals::delete_meal),
        )
        .route("/meals/log", post(meals::log_meal))
        .route(
            "/calories",
            get(calories::list_calories).post(calories::create_calorie_entry),
        )
        .route(
            "/calories/{id}",
            patch(calories::update_calorie_entry).delete(calories::delete_calorie_entry),
        )
        .route(
            "/calories/foods",
            get(calories::list_foods).post(calories::upsert_food_manual),
        )
        .route(
            "/calories/foods/{id}",
            patch(calories::update_food).delete(calories::delete_food),
        )
        .route(
            "/calories/foods/by-barcode/{barcode}",
            get(calories::get_food_by_barcode).put(calories::upsert_food_by_barcode),
        )
        .route(
            "/calories/foods/lookup/{barcode}",
            get(calories::lookup_food_by_barcode),
        )
        .route(
            "/calories/foods/lookup",
            get(calories::lookup_foods_by_query),
        )
        .route(
            "/calories/foods/extract-macros",
            get(calories::extract_macros_with_llm),
        )
        .route(
            "/calories/foods/search-usda",
            get(calories::search_usda_foods),
        )
        .route(
            "/calories/exercises",
            get(calories::list_calorie_exercises).post(calories::create_calorie_exercise),
        )
        .route(
            "/calories/exercises/{id}",
            patch(calories::update_calorie_exercise).delete(calories::delete_calorie_exercise),
        )
        .route(
            "/calories/targets",
            get(calories::get_nutrition_targets).put(calories::update_nutrition_targets),
        )
        .route(
            "/profile",
            get(profile::get_profile).put(profile::update_profile),
        )
        .route("/runs", get(runs::list_runs).delete(runs::delete_all_runs))
        .route("/runs/prs", get(runs::personal_records))
        .route("/runs/import", post(runs::import_run))
        .route("/runs/vo2max", get(runs::vo2max))
        .route("/runs/zones", get(runs::zones))
        .route("/runs/heatmap", get(runs::heatmap))
        .route("/runs/{id}/gpx", get(runs::export_gpx))
        .route("/maps/ready", get(maps::ready))
        .route("/maps/jobs", post(maps::create_job))
        .route("/maps/jobs/{id}", get(maps::job_status))
        .route("/maps/jobs/{id}/download", get(maps::job_download))
        .route(
            "/runs/{id}",
            get(runs::get_run)
                .delete(runs::delete_run)
                .patch(runs::set_invalid),
        )
        .route_layer(from_fn_with_state(state.clone(), require_auth));

    Router::new()
        .merge(public_routes)
        .merge(protected_routes)
        .route_layer(from_fn(log_payloads))
        .merge(secret_routes)
        .fallback(serve_embedded_web)
        .with_state(state.clone())
        .layer(DefaultBodyLimit::max(10 * 1024 * 1024)) // 10 MB limit
        .layer(from_fn_with_state(rate_limit_state, rate_limit_middleware))
        .layer(request_id_layer)
        .layer(from_fn(access_log))
        .layer(cors_layer(&state.config))
}
