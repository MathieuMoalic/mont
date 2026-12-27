mod common;

// ── Workout CRUD ─────────────────────────────────────────────────────────────

#[tokio::test]
async fn list_workouts_initially_empty() {
    let app = common::TestApp::spawn().await;
    let body: serde_json::Value = app.get("/workouts").await.json().await.unwrap();
    assert_eq!(body, serde_json::json!([]));
}

#[tokio::test]
async fn create_workout_returns_201() {
    let app = common::TestApp::spawn().await;
    let res = app.post_empty("/workouts").await;
    assert_eq!(res.status(), 201);
}

#[tokio::test]
async fn created_workout_has_expected_fields() {
    let app = common::TestApp::spawn().await;
    let body: serde_json::Value = app.post_empty("/workouts").await.json().await.unwrap();
    assert!(body["id"].as_i64().is_some());
    assert!(body["started_at"].as_str().is_some());
    assert!(body["finished_at"].is_null());
    assert_eq!(body["set_count"], 0);
}

#[tokio::test]
async fn list_workouts_shows_created_workout() {
    let app = common::TestApp::spawn().await;
    app.create_workout().await;
    app.create_workout().await;

    let body: Vec<serde_json::Value> = app.get("/workouts").await.json().await.unwrap();
    assert_eq!(body.len(), 2);
}

#[tokio::test]
async fn get_workout_returns_detail() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let id = w["id"].as_i64().unwrap();

    let res = app.get(&format!("/workouts/{id}")).await;
    assert_eq!(res.status(), 200);
    let body: serde_json::Value = res.json().await.unwrap();
    assert_eq!(body["id"], id);
    assert!(body["sets"].as_array().unwrap().is_empty());
}

#[tokio::test]
async fn get_nonexistent_workout_returns_404() {
    let app = common::TestApp::spawn().await;
    let res = app.get("/workouts/9999").await;
    assert_eq!(res.status(), 404);
}

// ── Sets ─────────────────────────────────────────────────────────────────────

#[tokio::test]
async fn add_set_returns_201_with_data() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let e = app.create_exercise("Bench Press").await;

    let res = app
        .post_json(
            &format!("/workouts/{}/sets", w["id"]),
            &serde_json::json!({
                "exercise_id": e["id"],
                "set_number": 1,
                "reps": 10,
                "weight_kg": 80.0,
            }),
        )
        .await;
    assert_eq!(res.status(), 201);
    let body: serde_json::Value = res.json().await.unwrap();
    assert!(body["id"].as_i64().is_some());
    assert_eq!(body["reps"], 10);
    assert_eq!(body["weight_kg"], 80.0);
    assert_eq!(body["set_number"], 1);
}

#[tokio::test]
async fn add_set_includes_exercise_name() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let e = app.create_exercise("Deadlift").await;

    let set = app
        .add_set(
            w["id"].as_i64().unwrap(),
            e["id"].as_i64().unwrap(),
            1,
            5,
            140.0,
        )
        .await;
    assert_eq!(set["exercise_name"], "Deadlift");
}

#[tokio::test]
async fn get_workout_returns_sets() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let e = app.create_exercise("Squat").await;
    let wid = w["id"].as_i64().unwrap();
    let eid = e["id"].as_i64().unwrap();

    app.add_set(wid, eid, 1, 8, 100.0).await;
    app.add_set(wid, eid, 2, 8, 100.0).await;
    app.add_set(wid, eid, 3, 6, 105.0).await;

    let body: serde_json::Value = app
        .get(&format!("/workouts/{wid}"))
        .await
        .json()
        .await
        .unwrap();
    let sets = body["sets"].as_array().unwrap();
    assert_eq!(sets.len(), 3);
    assert_eq!(sets[2]["weight_kg"], 105.0);
}

#[tokio::test]
async fn list_workouts_reflects_set_count() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let e = app.create_exercise("Row").await;
    let wid = w["id"].as_i64().unwrap();
    let eid = e["id"].as_i64().unwrap();

    app.add_set(wid, eid, 1, 12, 60.0).await;
    app.add_set(wid, eid, 2, 12, 60.0).await;

    let workouts: Vec<serde_json::Value> = app.get("/workouts").await.json().await.unwrap();
    assert_eq!(workouts[0]["set_count"], 2);
}

#[tokio::test]
async fn delete_set_returns_204() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let e = app.create_exercise("Curl").await;
    let wid = w["id"].as_i64().unwrap();
    let eid = e["id"].as_i64().unwrap();

    let set = app.add_set(wid, eid, 1, 10, 20.0).await;
    let sid = set["id"].as_i64().unwrap();

    let res = app.delete(&format!("/workouts/{wid}/sets/{sid}")).await;
    assert_eq!(res.status(), 204);
}

#[tokio::test]
async fn delete_set_removes_it_from_workout() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let e = app.create_exercise("Tricep Extension").await;
    let wid = w["id"].as_i64().unwrap();
    let eid = e["id"].as_i64().unwrap();

    let set = app.add_set(wid, eid, 1, 15, 30.0).await;
    app.delete(&format!("/workouts/{wid}/sets/{}", set["id"]))
        .await;

    let body: serde_json::Value = app
        .get(&format!("/workouts/{wid}"))
        .await
        .json()
        .await
        .unwrap();
    assert!(body["sets"].as_array().unwrap().is_empty());
}

#[tokio::test]
async fn delete_nonexistent_set_returns_404() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let wid = w["id"].as_i64().unwrap();
    let res = app.delete(&format!("/workouts/{wid}/sets/9999")).await;
    assert_eq!(res.status(), 404);
}

#[tokio::test]
async fn delete_set_from_wrong_workout_returns_404() {
    let app = common::TestApp::spawn().await;
    let w1 = app.create_workout().await;
    let w2 = app.create_workout().await;
    let e = app.create_exercise("Lunge").await;
    let w1id = w1["id"].as_i64().unwrap();
    let w2id = w2["id"].as_i64().unwrap();
    let eid = e["id"].as_i64().unwrap();

    let set = app.add_set(w1id, eid, 1, 12, 0.0).await;
    let sid = set["id"].as_i64().unwrap();

    // Try to delete set from workout 1 but via workout 2's URL
    let res = app.delete(&format!("/workouts/{w2id}/sets/{sid}")).await;
    assert_eq!(res.status(), 404);
}

#[tokio::test]
async fn add_set_with_fractional_weight() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let e = app.create_exercise("Lateral Raise").await;
    let wid = w["id"].as_i64().unwrap();
    let eid = e["id"].as_i64().unwrap();

    let set = app.add_set(wid, eid, 1, 15, 7.5).await;
    assert_eq!(set["weight_kg"], 7.5);
}

#[tokio::test]
async fn delete_workout_returns_204() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let wid = w["id"].as_i64().unwrap();
    let res = app.delete(&format!("/workouts/{wid}")).await;
    assert_eq!(res.status(), 204);
}

#[tokio::test]
async fn delete_workout_removes_it_from_list() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let wid = w["id"].as_i64().unwrap();
    app.delete(&format!("/workouts/{wid}")).await;
    let list: Vec<serde_json::Value> = app.get("/workouts").await.json().await.unwrap();
    assert!(list.iter().all(|x| x["id"] != wid));
}

#[tokio::test]
async fn delete_nonexistent_workout_returns_404() {
    let app = common::TestApp::spawn().await;
    let res = app.delete("/workouts/999").await;
    assert_eq!(res.status(), 404);
}

// ── Update Workout ──────────────────────────────────────────────────────────

#[tokio::test]
async fn update_workout_notes() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let wid = w["id"].as_i64().unwrap();

    let res = app
        .patch(
            &format!("/workouts/{wid}"),
            serde_json::json!({"notes": "Leg day"}),
        )
        .await;
    assert_eq!(res.status(), 200);

    let body: serde_json::Value = res.json().await.unwrap();
    assert_eq!(body["notes"], "Leg day");
}

#[tokio::test]
async fn update_nonexistent_workout_returns_404() {
    let app = common::TestApp::spawn().await;
    let res = app
        .patch("/workouts/999", serde_json::json!({"notes": "test"}))
        .await;
    assert_eq!(res.status(), 404);
}

// ── Update Set ──────────────────────────────────────────────────────────────

#[tokio::test]
async fn update_set_reps_and_weight() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let e = app.create_exercise("Squat").await;
    let wid = w["id"].as_i64().unwrap();
    let eid = e["id"].as_i64().unwrap();

    let set = app.add_set(wid, eid, 1, 10, 100.0).await;
    let sid = set["id"].as_i64().unwrap();

    let res = app
        .patch(
            &format!("/workouts/{wid}/sets/{sid}"),
            serde_json::json!({"reps": 12, "weight_kg": 105.0}),
        )
        .await;
    assert_eq!(res.status(), 200);

    let body: serde_json::Value = res.json().await.unwrap();
    assert_eq!(body["reps"], 12);
    assert_eq!(body["weight_kg"], 105.0);
}

#[tokio::test]
async fn update_set_partial_update() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let e = app.create_exercise("Deadlift").await;
    let wid = w["id"].as_i64().unwrap();
    let eid = e["id"].as_i64().unwrap();

    let set = app.add_set(wid, eid, 1, 5, 150.0).await;
    let sid = set["id"].as_i64().unwrap();

    // Only update reps
    let res = app
        .patch(
            &format!("/workouts/{wid}/sets/{sid}"),
            serde_json::json!({"reps": 6}),
        )
        .await;
    assert_eq!(res.status(), 200);

    let body: serde_json::Value = res.json().await.unwrap();
    assert_eq!(body["reps"], 6);
    assert_eq!(body["weight_kg"], 150.0); // unchanged
}

#[tokio::test]
async fn update_set_negative_reps_returns_400() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let e = app.create_exercise("Press").await;
    let wid = w["id"].as_i64().unwrap();
    let eid = e["id"].as_i64().unwrap();

    let set = app.add_set(wid, eid, 1, 10, 50.0).await;
    let sid = set["id"].as_i64().unwrap();

    let res = app
        .patch(
            &format!("/workouts/{wid}/sets/{sid}"),
            serde_json::json!({"reps": -1}),
        )
        .await;
    assert_eq!(res.status(), 400);
}

#[tokio::test]
async fn update_nonexistent_set_returns_404() {
    let app = common::TestApp::spawn().await;
    let w = app.create_workout().await;
    let wid = w["id"].as_i64().unwrap();

    let res = app
        .patch(
            &format!("/workouts/{wid}/sets/999"),
            serde_json::json!({"reps": 10}),
        )
        .await;
    assert_eq!(res.status(), 404);
}

#[tokio::test]
async fn previous_sets_come_from_the_last_earlier_workout_with_the_exercise() {
    let app = common::TestApp::spawn().await;
    let id = |v: serde_json::Value| v["id"].as_i64().unwrap();
    let bench = id(app.create_exercise("Bench").await);
    let row = id(app.create_exercise("Row").await);
    let first = id(app.create_workout().await);
    let second = id(app.create_workout().await);
    let third = id(app.create_workout().await);

    app.add_set(first, bench, 1, 10, 50.0).await;
    app.add_set(first, row, 1, 12, 40.0).await;
    app.add_set(second, bench, 1, 8, 60.0).await;
    app.add_set(second, bench, 2, 6, 65.0).await;
    app.add_set(third, bench, 1, 5, 70.0).await;

    let previous = async |workout: i64| -> Vec<(i64, i64, f64)> {
        let sets: Vec<serde_json::Value> = app
            .get(&format!("/workouts/{workout}/previous-sets"))
            .await
            .json()
            .await
            .unwrap();
        sets.iter()
            .map(|s| {
                (
                    s["exercise_id"].as_i64().unwrap(),
                    s["reps"].as_i64().unwrap(),
                    s["weight_kg"].as_f64().unwrap(),
                )
            })
            .collect()
    };
    assert_eq!(
        previous(third).await,
        [(bench, 8, 60.0), (bench, 6, 65.0), (row, 12, 40.0)]
    );
    assert_eq!(previous(second).await, [(bench, 10, 50.0), (row, 12, 40.0)]);
    assert!(previous(first).await.is_empty());
}

#[tokio::test]
async fn a_restored_set_returns_to_its_place() {
    let app = common::TestApp::spawn().await;
    let wid = app.create_workout().await["id"].as_i64().unwrap();
    let eid = app.create_exercise("Squat").await["id"].as_i64().unwrap();
    app.add_set(wid, eid, 1, 8, 100.0).await;

    let res = app
        .post_json(
            &format!("/workouts/{wid}/sets"),
            &serde_json::json!({
                "exercise_id": eid, "set_number": 1, "reps": 5, "weight_kg": 80.0,
                "logged_at": "2026-01-02T10:00:00.000Z"
            }),
        )
        .await;
    assert_eq!(res.status(), 201);

    let body: serde_json::Value = app
        .get(&format!("/workouts/{wid}"))
        .await
        .json()
        .await
        .unwrap();
    assert_eq!(body["sets"][0]["reps"], 5);
    assert_eq!(body["sets"][0]["logged_at"], "2026-01-02 10:00:00");
    assert_eq!(body["sets"][1]["reps"], 8);
}
