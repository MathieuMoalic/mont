mod common;

use common::TestApp;
use mont::ble::{
    parsers::{SleepSession, SleepStage},
    store::store_sleep_sessions,
};
use serde_json::{Value, json};

const MIDNIGHT: i64 = 1_767_308_400; // 2026-01-01T23:00Z, midnight in Warsaw

fn session(ts: i64, start: u16, end: u16, light: u16) -> SleepSession {
    SleepSession {
        ts,
        midnight_ts: MIDNIGHT,
        sleep_start_min: start,
        sleep_end_min: end,
        avg_hr: 50,
        score: 90,
        stages: vec![SleepStage {
            start_min: start,
            end_min: end,
            raw_type: 4,
        }],
        deep_min: 0,
        light_min: light,
        rem_min: 0,
        wake_min: 0,
    }
}

async fn count(app: &TestApp, table: &str) -> i64 {
    sqlx::query_scalar(&format!("SELECT COUNT(*) FROM {table}"))
        .fetch_one(&app.pool)
        .await
        .unwrap()
}

#[tokio::test]
async fn a_night_is_kept_once_in_its_latest_version() {
    let app = TestApp::spawn().await;
    for s in [
        session(100, 1400, 1800, 400),
        session(300, 1400, 1850, 450),
        session(200, 1400, 1820, 420),
        session(400, 2845, 2869, 24),
        session(500, 0, 65535, 0),
    ] {
        store_sleep_sessions(&app.pool, &[s]).await.unwrap();
    }
    assert_eq!(count(&app, "sleep_sessions").await, 2);
    assert_eq!(count(&app, "sleep_stages").await, 2);

    let nights: Value = app.get("/health/sleep").await.json().await.unwrap();
    assert_eq!(
        nights,
        json!([{"date":"2026-01-02","start_min":1400,"end_min":1850,"asleep_min":450,
                "deep_min":0,"light_min":450,"rem_min":0,"awake_min":0,"score":90}])
    );
}

async fn add_run(app: &TestApp, started_at: &str, avg_hr: i64, max_hr: i64, route: Value) -> i64 {
    sqlx::query(
        "INSERT INTO runs (started_at, duration_s, distance_m, avg_hr, max_hr, route_json) \
         VALUES (?, 180, 500, ?, ?, ?)",
    )
    .bind(started_at)
    .bind(avg_hr)
    .bind(max_hr)
    .bind(route.to_string())
    .execute(&app.pool)
    .await
    .unwrap()
    .last_insert_rowid()
}

#[tokio::test]
async fn zones_follow_the_profiles_maximum() {
    let app = TestApp::spawn().await;
    let empty: Value = app
        .get("/runs/zones?since=2026-01-01")
        .await
        .json()
        .await
        .unwrap();
    assert_eq!(empty, json!({"runs":[]}));
    assert_eq!(app.get("/runs/zones?since=soon").await.status(), 400);

    let route = json!([
        {"lat":0.0,"lon":0.0,"hr":130,"t":0},
        {"lat":0.0,"lon":0.0,"hr":170,"t":50},
        {"lat":0.0,"lon":0.0,"hr":170,"t":60}
    ]);
    add_run(&app, "2025-12-01T10:00:00Z", 150, 200, route.clone()).await;
    let id = add_run(&app, "2026-01-05T10:00:00Z", 150, 180, route).await;

    let zones: Value = app
        .get("/runs/zones?since=2026-01-01")
        .await
        .json()
        .await
        .unwrap();
    assert_eq!(
        zones,
        json!({"max_hr":200,"max_from_profile":false,"custom":false,"limits":[120,140,160,180],
               "runs":[{"run_id":id,"seconds":[0,50,0,10,0]}]})
    );

    app.put("/profile", json!({"max_hr":180})).await;
    let run: Value = app.get(&format!("/runs/{id}")).await.json().await.unwrap();
    assert_eq!(
        run["hr_zones"],
        json!({"max_hr":180,"max_from_profile":true,"custom":false,"limits":[108,126,144,162],
               "seconds":[0,0,50,0,10]})
    );
    assert_eq!(run["hr_samples"], json!([]));

    let own = json!({"max_hr":180,"zone_limits":[100,110,120,130]});
    app.put("/profile", own).await;
    let run: Value = app.get(&format!("/runs/{id}")).await.json().await.unwrap();
    assert_eq!(run["hr_zones"]["seconds"], json!([0, 0, 0, 0, 60]));
}

#[tokio::test]
async fn a_treadmill_run_uses_its_own_heart_rate_or_the_watchs_minutes() {
    let app = TestApp::spawn().await;
    let start = chrono::DateTime::parse_from_rfc3339("2026-01-05T10:00:00Z").unwrap();
    let local = start.with_timezone(&chrono::Local).naive_local().and_utc();
    for (minute, hr) in [(0, 110), (1, 130), (2, 255), (3, 190)] {
        sqlx::query("INSERT INTO activity_samples (ts, kind, steps, hr) VALUES (?, 0, 0, ?)")
            .bind(local.timestamp() + minute * 60)
            .bind(hr)
            .execute(&app.pool)
            .await
            .unwrap();
    }
    app.put("/profile", json!({"max_hr":200})).await;
    let matching = add_run(&app, "2026-01-05T10:00:00Z", 122, 135, json!([])).await;
    let other = add_run(&app, "2026-01-05T10:00:00Z", 150, 160, json!([])).await;
    for (id, seconds) in [(matching, json!([60, 60, 0, 0, 0])), (other, Value::Null)] {
        let run: Value = app.get(&format!("/runs/{id}")).await.json().await.unwrap();
        assert_eq!(run["hr_zones"]["seconds"], seconds);
    }

    for samples in [[(0, 150), (60, 150)], [(0, 90), (60, 90)]] {
        sqlx::query("UPDATE runs SET source_file = 'treadmill' WHERE id = ?")
            .bind(matching)
            .execute(&app.pool)
            .await
            .unwrap();
        mont::ble::store::add_run_hr(&app.pool, "treadmill", &samples)
            .await
            .unwrap();
    }
    let run: Value = app
        .get(&format!("/runs/{matching}"))
        .await
        .json()
        .await
        .unwrap();
    assert_eq!(run["hr_zones"]["seconds"], json!([0, 0, 60, 0, 0]));
    assert_eq!(run["hr_samples"], json!([[0, 150], [60, 150]]));
}
