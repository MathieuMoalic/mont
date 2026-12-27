mod common;

use common::TestApp;
use mont::{ble::user_info, profile::Profile};
use serde_json::{Value, json};

#[tokio::test]
async fn profile_is_saved_and_takes_the_latest_weight() {
    let app = TestApp::spawn().await;
    let empty: Value = app.get("/profile").await.json().await.unwrap();
    assert_eq!(
        empty,
        json!({"birth_date":null,"height_cm":null,"sex":null,"max_hr":null,"zone_limits":null,"weight_kg":null})
    );

    // As text, "2026-01-02T08…" sorts after "2026-01-02 21…".
    for (measured_at, kg) in [
        ("2026-01-02 21:00:00", 71.5),
        ("2026-01-02T08:00:00Z", 80.0),
    ] {
        sqlx::query("INSERT INTO weight_entries (measured_at, weight_kg) VALUES (?, ?)")
            .bind(measured_at)
            .bind(kg)
            .execute(&app.pool)
            .await
            .unwrap();
    }
    let body = json!({"birth_date":"1985-12-31","height_cm":183,"sex":"male","max_hr":192,"zone_limits":[115,140,155,172]});
    assert_eq!(app.put("/profile", body).await.status(), 204);
    let saved: Value = app.get("/profile").await.json().await.unwrap();
    assert_eq!(
        saved,
        json!({"birth_date":"1985-12-31","height_cm":183,"sex":"male","max_hr":192,"zone_limits":[115,140,155,172],"weight_kg":71.5})
    );

    let sent = user_info::encode(&Profile::load(&app.pool).await.unwrap());
    assert_eq!(&sent[5..10], &[0xc1, 0x07, 12, 31, 0]);
    assert_eq!(&sent[10..14], &[183, 0, 0xdc, 0x37]);
}

#[tokio::test]
async fn implausible_profiles_are_rejected() {
    let app = TestApp::spawn().await;
    for body in [
        json!({"height_cm":18}),
        json!({"max_hr":300}),
        json!({"zone_limits":[120,120,150,170]}),
        json!({"zone_limits":[120,130,150,190],"max_hr":190}),
        json!({"sex":"unknown"}),
        json!({"birth_date":"1885-01-01"}),
        json!({"birth_date":"2999-01-01"}),
        json!({"birth_date":"31/12/1985"}),
    ] {
        assert_eq!(app.put("/profile", body).await.status(), 400);
    }
}

#[tokio::test]
async fn morning_places_the_night_in_the_phones_timezone() {
    let app = TestApp::spawn().await;
    // Midnight of 2026-01-02 at UTC+13, which is still 2026-01-01 in UTC.
    let midnight = 1_767_312_000i64 - 13 * 3600;
    sqlx::query(
        "INSERT INTO sleep_sessions (ts, midnight_ts, sleep_start_min, sleep_end_min, \
         deep_min, light_min, rem_min, wake_min) VALUES (?, ?, 0, 420, 100, 200, 100, 20)",
    )
    .bind(midnight + 420 * 60)
    .bind(midnight)
    .execute(&app.pool)
    .await
    .unwrap();
    for (date, asleep_min) in [("2026-01-01", 0), ("2026-01-02", 400)] {
        let path = format!("/health/morning?date={date}&utc_offset_secs=46800");
        let body: Value = app.get(&path).await.json().await.unwrap();
        assert_eq!(body["sleep"]["total_min"], asleep_min, "{date}: {body}");
    }
}
