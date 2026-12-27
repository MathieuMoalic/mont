mod common;

use common::TestApp;
use serde_json::{Value, json};

#[tokio::test]
async fn entries_are_saved_edited_and_deleted() {
    let app = TestApp::spawn().await;
    let now = chrono::Utc::now().to_rfc3339();
    for body in [
        json!({"kind":"journal","logged_at":"2026-01-02T03:04:05+01:00","note":"slept badly"}),
        json!({"kind":"caffeine","logged_at":now,"amount":80}),
        json!({"kind":"alcohol","logged_at":now,"amount":330,"percent":5.2}),
    ] {
        assert_eq!(app.post_json("/health/log", &body).await.status(), 201);
    }
    let list: Vec<Value> = app.get("/health/log").await.json().await.unwrap();
    assert_eq!(list.len(), 3);
    let journal = list.last().unwrap();
    assert_eq!(journal["logged_at"], "2026-01-02T02:04:05Z");

    let path = format!("/health/log/{}", journal["id"]);
    assert_eq!(app.patch(&path, json!({"note":"ok"})).await.status(), 204);
    assert_eq!(app.patch(&path, json!({"note":" "})).await.status(), 400);
    assert_eq!(app.delete(&path).await.status(), 204);
    assert_eq!(app.delete(&path).await.status(), 404);
}

#[tokio::test]
async fn incomplete_entries_are_rejected() {
    let app = TestApp::spawn().await;
    for body in [
        json!({"kind":"journal","logged_at":"2026-01-02T03:04:05Z","note":""}),
        json!({"kind":"caffeine","logged_at":"2026-01-02T03:04:05Z"}),
        json!({"kind":"caffeine","logged_at":"yesterday","amount":80}),
        json!({"kind":"tea","logged_at":"2026-01-02T03:04:05Z","amount":80}),
    ] {
        assert_eq!(app.post_json("/health/log", &body).await.status(), 400);
    }
}

#[tokio::test]
async fn morning_serves_hrv_for_the_whole_day() {
    let app = TestApp::spawn().await;
    // 2026-01-02 00:00, 09:00, 23:59 and the next midnight
    for (offset, value) in [(0, 60), (32_400, 40), (86_340, 50), (86_400, 99)] {
        sqlx::query("INSERT INTO hrv_samples (ts, value) VALUES (?, ?)")
            .bind(1_767_312_000i64 + offset)
            .bind(value)
            .execute(&app.pool)
            .await
            .unwrap();
    }
    let body: Value = app
        .get("/health/morning?date=2026-01-02")
        .await
        .json()
        .await
        .unwrap();
    assert_eq!(
        body["hrv"]["day_points"],
        json!([[0, 60], [32_400, 40], [86_340, 50]])
    );
}
