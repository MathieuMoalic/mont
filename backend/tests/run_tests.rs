mod common;

/// Imports the way the sync driver does: known workouts are skipped.
async fn import_ble_run(pool: &sqlx::SqlitePool, workout: &mont::ble::store::BleWorkout) -> bool {
    let start = chrono::DateTime::parse_from_rfc3339(&workout.started_at)
        .unwrap()
        .timestamp();
    let known = mont::ble::store::is_known_workout(
        pool,
        &workout.source_file,
        start,
        start + workout.duration_s,
    )
    .await
    .unwrap();
    if !known {
        mont::ble::store::upsert_ble_run(pool, workout)
            .await
            .unwrap();
    }
    !known
}

// A minimal valid GPX with track points every 30 seconds (realistic GPS sampling)
const SAMPLE_GPX: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="GadgetBridge"
     xmlns="http://www.topografix.com/GPX/1/1"
     xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
  <trk>
    <trkseg>
      <trkpt lat="48.8566" lon="2.3522">
        <ele>35.0</ele>
        <time>2026-01-15T09:00:00Z</time>
        <extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>140</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions>
      </trkpt>
      <trkpt lat="48.8570" lon="2.3526">
        <ele>36.0</ele>
        <time>2026-01-15T09:00:30Z</time>
        <extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>145</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions>
      </trkpt>
      <trkpt lat="48.8576" lon="2.3532">
        <ele>37.5</ele>
        <time>2026-01-15T09:01:00Z</time>
        <extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>155</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions>
      </trkpt>
      <trkpt lat="48.8580" lon="2.3536">
        <ele>36.5</ele>
        <time>2026-01-15T09:01:30Z</time>
        <extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>158</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions>
      </trkpt>
      <trkpt lat="48.8586" lon="2.3542">
        <ele>36.0</ele>
        <time>2026-01-15T09:02:00Z</time>
        <extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>160</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions>
      </trkpt>
    </trkseg>
  </trk>
</gpx>"#;

async fn import_sample(app: &common::TestApp) -> serde_json::Value {
    let part = reqwest::multipart::Part::bytes(SAMPLE_GPX.as_bytes().to_vec())
        .file_name("run.gpx")
        .mime_str("application/gpx+xml")
        .unwrap();
    let form = reqwest::multipart::Form::new().part("file", part);

    app.client
        .post(app.url("/runs/import"))
        .bearer_auth(&app.token)
        .multipart(form)
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap()
}

#[tokio::test]
async fn import_run_returns_201() {
    let app = common::TestApp::spawn().await;
    let part = reqwest::multipart::Part::bytes(SAMPLE_GPX.as_bytes().to_vec())
        .file_name("run.gpx")
        .mime_str("application/gpx+xml")
        .unwrap();
    let form = reqwest::multipart::Form::new().part("file", part);

    let res = app
        .client
        .post(app.url("/runs/import"))
        .bearer_auth(&app.token)
        .multipart(form)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 201);
}

#[tokio::test]
async fn import_run_extracts_distance_and_duration() {
    let app = common::TestApp::spawn().await;
    let body = import_sample(&app).await;

    assert!(body["id"].as_i64().is_some());
    let distance = body["distance_m"].as_f64().unwrap();
    assert!(distance > 100.0, "expected distance > 100m, got {distance}");
    assert_eq!(body["duration_s"], 120); // 2 minutes active time (4 x 30s gaps)
    assert_eq!(body["started_at"], "2026-01-15T09:00:00Z");
}

#[tokio::test]
async fn import_run_extracts_heart_rate() {
    let app = common::TestApp::spawn().await;
    let body = import_sample(&app).await;

    assert!(body["avg_hr"].as_i64().is_some());
    assert_eq!(body["max_hr"], 160);
}

#[tokio::test]
async fn import_run_extracts_elevation_gain() {
    let app = common::TestApp::spawn().await;
    let body = import_sample(&app).await;

    // ele goes 35 → 36 → 37.5 → 36.5 → 36 so gain = 1 + 1.5 = 2.5m
    let gain = body["elevation_gain_m"].as_f64().unwrap();
    assert!((gain - 2.5).abs() < 0.01, "expected ~2.5m gain, got {gain}");
}

#[tokio::test]
async fn list_runs_initially_empty() {
    let app = common::TestApp::spawn().await;
    let body: serde_json::Value = app.get("/runs").await.json().await.unwrap();
    assert_eq!(body, serde_json::json!([]));
}

#[tokio::test]
async fn list_runs_shows_imported_run() {
    let app = common::TestApp::spawn().await;
    import_sample(&app).await;
    import_sample(&app).await;

    let runs: Vec<serde_json::Value> = app.get("/runs").await.json().await.unwrap();
    assert_eq!(runs.len(), 2);
}

#[tokio::test]
async fn get_run_returns_detail_with_route() {
    let app = common::TestApp::spawn().await;
    let run = import_sample(&app).await;
    let id = run["id"].as_i64().unwrap();

    let detail: serde_json::Value = app.get(&format!("/runs/{id}")).await.json().await.unwrap();
    let route = detail["route"].as_array().unwrap();
    assert_eq!(route.len(), 5);
    assert!(route[0]["lat"].as_f64().is_some());
    assert!(route[0]["lon"].as_f64().is_some());
}

#[tokio::test]
async fn get_nonexistent_run_returns_404() {
    let app = common::TestApp::spawn().await;
    let res = app.get("/runs/9999").await;
    assert_eq!(res.status(), 404);
}

#[tokio::test]
async fn delete_run_returns_204() {
    let app = common::TestApp::spawn().await;
    let run = import_sample(&app).await;
    let id = run["id"].as_i64().unwrap();

    let res = app.delete(&format!("/runs/{id}")).await;
    assert_eq!(res.status(), 204);
}

#[tokio::test]
async fn delete_run_removes_it_from_list() {
    let app = common::TestApp::spawn().await;
    let run = import_sample(&app).await;
    let id = run["id"].as_i64().unwrap();
    app.delete(&format!("/runs/{id}")).await;

    let runs: Vec<serde_json::Value> = app.get("/runs").await.json().await.unwrap();
    assert!(runs.is_empty());
}

#[tokio::test]
async fn delete_nonexistent_run_returns_404() {
    let app = common::TestApp::spawn().await;
    let res = app.delete("/runs/9999").await;
    assert_eq!(res.status(), 404);
}

#[tokio::test]
async fn import_without_file_field_returns_400() {
    let app = common::TestApp::spawn().await;
    let form = reqwest::multipart::Form::new();
    let res = app
        .client
        .post(app.url("/runs/import"))
        .bearer_auth(&app.token)
        .multipart(form)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 400);
}

#[tokio::test]
async fn import_invalid_gpx_returns_422() {
    let app = common::TestApp::spawn().await;
    let part = reqwest::multipart::Part::bytes(b"this is not gpx".to_vec()).file_name("bad.gpx");
    let form = reqwest::multipart::Form::new().part("file", part);
    let res = app
        .client
        .post(app.url("/runs/import"))
        .bearer_auth(&app.token)
        .multipart(form)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 422);
}

// ── Personal records tests ───────────────────────────────────────────────────

async fn insert_run(
    app: &common::TestApp,
    started_at: &str,
    duration_s: i64,
    distance_m: f64,
) -> i64 {
    let row: (i64,) = sqlx::query_as(
        "INSERT INTO runs (started_at, duration_s, distance_m, route_json) VALUES (?, ?, ?, '[]') RETURNING id",
    )
    .bind(started_at)
    .bind(duration_s)
    .bind(distance_m)
    .fetch_one(&app.pool)
    .await
    .unwrap();
    row.0
}

#[tokio::test]
async fn prs_empty_when_no_runs() {
    let app = common::TestApp::spawn().await;
    let res = app.get("/runs/prs").await;
    assert_eq!(res.status(), 200);
    let body: serde_json::Value = res.json().await.unwrap();
    assert_eq!(body, serde_json::json!([]));
}

#[tokio::test]
async fn prs_returns_5k_record() {
    let app = common::TestApp::spawn().await;
    // 5 km in 25 min = 5:00/km pace
    insert_run(&app, "2026-01-01T08:00:00Z", 1500, 5000.0).await;
    let prs: Vec<serde_json::Value> = app.get("/runs/prs").await.json().await.unwrap();
    let five_k = prs.iter().find(|p| p["distance_label"] == "5 km").unwrap();
    assert_eq!(five_k["estimated_seconds"].as_f64().unwrap(), 1500.0);
}

#[tokio::test]
async fn prs_picks_fastest_run_for_distance() {
    let app = common::TestApp::spawn().await;
    // Two 5k-qualifying runs; second is faster
    insert_run(&app, "2026-01-01T08:00:00Z", 1800, 5200.0).await; // ~28 min for 5k pace
    insert_run(&app, "2026-01-02T08:00:00Z", 1500, 5100.0).await; // ~24.5 min for 5k pace
    let prs: Vec<serde_json::Value> = app.get("/runs/prs").await.json().await.unwrap();
    let five_k = prs.iter().find(|p| p["distance_label"] == "5 km").unwrap();
    // Second run is faster — estimated_seconds should be ~1470
    assert!(five_k["estimated_seconds"].as_f64().unwrap() < 1600.0);
}

#[tokio::test]
async fn prs_does_not_include_distance_without_qualifying_run() {
    let app = common::TestApp::spawn().await;
    // Only a 3 km run — should not appear for 5k/10k/etc
    insert_run(&app, "2026-01-01T08:00:00Z", 900, 3000.0).await;
    let prs: Vec<serde_json::Value> = app.get("/runs/prs").await.json().await.unwrap();
    assert!(prs.iter().find(|p| p["distance_label"] == "5 km").is_none());
    // But 1k should appear (3k > 1k * 0.95)
    assert!(prs.iter().find(|p| p["distance_label"] == "1 km").is_some());
}

#[tokio::test]
async fn mark_run_invalid_returns_204() {
    let app = common::TestApp::spawn().await;
    insert_run(&app, "2026-01-01T08:00:00Z", 1500, 5000.0).await;
    let runs: Vec<serde_json::Value> = app.get("/runs").await.json().await.unwrap();
    let id = runs[0]["id"].as_i64().unwrap();
    let res = app
        .patch(
            &format!("/runs/{id}"),
            serde_json::json!({"is_invalid": true}),
        )
        .await;
    assert_eq!(res.status(), 204);
}

#[tokio::test]
async fn invalid_run_is_excluded_from_prs() {
    let app = common::TestApp::spawn().await;
    insert_run(&app, "2026-01-01T08:00:00Z", 1500, 5000.0).await;
    let runs: Vec<serde_json::Value> = app.get("/runs").await.json().await.unwrap();
    let id = runs[0]["id"].as_i64().unwrap();
    // Mark as invalid
    app.patch(
        &format!("/runs/{id}"),
        serde_json::json!({"is_invalid": true}),
    )
    .await;
    // Should not appear in PRs
    let prs: Vec<serde_json::Value> = app.get("/runs/prs").await.json().await.unwrap();
    assert!(prs.iter().find(|p| p["distance_label"] == "5 km").is_none());
}

#[tokio::test]
async fn invalid_run_still_appears_in_list() {
    let app = common::TestApp::spawn().await;
    insert_run(&app, "2026-01-01T08:00:00Z", 1500, 5000.0).await;
    let runs: Vec<serde_json::Value> = app.get("/runs").await.json().await.unwrap();
    let id = runs[0]["id"].as_i64().unwrap();
    app.patch(
        &format!("/runs/{id}"),
        serde_json::json!({"is_invalid": true}),
    )
    .await;
    let runs: Vec<serde_json::Value> = app.get("/runs").await.json().await.unwrap();
    assert_eq!(runs.len(), 1);
    assert_eq!(runs[0]["is_invalid"], true);
}

#[tokio::test]
async fn can_unmark_invalid_run() {
    let app = common::TestApp::spawn().await;
    insert_run(&app, "2026-01-01T08:00:00Z", 1500, 5000.0).await;
    let runs: Vec<serde_json::Value> = app.get("/runs").await.json().await.unwrap();
    let id = runs[0]["id"].as_i64().unwrap();
    app.patch(
        &format!("/runs/{id}"),
        serde_json::json!({"is_invalid": true}),
    )
    .await;
    app.patch(
        &format!("/runs/{id}"),
        serde_json::json!({"is_invalid": false}),
    )
    .await;
    let runs: Vec<serde_json::Value> = app.get("/runs").await.json().await.unwrap();
    assert_eq!(runs[0]["is_invalid"], false);
    // Should be back in PRs
    let prs: Vec<serde_json::Value> = app.get("/runs/prs").await.json().await.unwrap();
    assert!(prs.iter().find(|p| p["distance_label"] == "5 km").is_some());
}

#[tokio::test]
async fn mark_nonexistent_run_invalid_returns_404() {
    let app = common::TestApp::spawn().await;
    let res = app
        .patch("/runs/9999", serde_json::json!({"is_invalid": true}))
        .await;
    assert_eq!(res.status(), 404);
}

#[tokio::test]
async fn ble_run_import_skips_duplicate_of_existing_run() {
    let app = common::TestApp::spawn().await;

    // A run previously imported through another source (Gadgetbridge zip).
    sqlx::query(
        "INSERT INTO runs (started_at, duration_s, distance_m, route_json, source_file) \
         VALUES ('2026-10-14T12:06:11Z', 4756, 12415.3, '[]', '2026-10-14T14_06_11+02_00.bin')",
    )
    .execute(&app.pool)
    .await
    .unwrap();

    // The same physical workout coming in through the BLE importer with a
    // different source_file: same distance and duration must NOT insert.
    let workout = mont::ble::store::BleWorkout {
        source_file: "ble-2026-10-14T12:06:11Z".to_string(),
        started_at: "2026-10-14T12:06:11Z".to_string(),
        duration_s: 4756,
        distance_m: 12415.31,
        avg_hr: Some(133),
        max_hr: Some(159),
        avg_cadence: None,
        avg_stride_m: None,
        calories: None,
        treadmill: false,
    };
    let inserted = import_ble_run(&app.pool, &workout).await;
    assert!(!inserted, "duplicate of an existing run must be skipped");

    let runs: Vec<serde_json::Value> = app.get("/runs?limit=500").await.json().await.unwrap();
    assert_eq!(runs.len(), 1, "no second copy should exist");

    // A genuinely new run still inserts.
    let fresh = mont::ble::store::BleWorkout {
        source_file: "ble-2026-10-20T07:00:00Z".to_string(),
        started_at: "2026-10-20T07:00:00Z".to_string(),
        duration_s: 1800,
        distance_m: 5000.0,
        avg_hr: Some(140),
        max_hr: Some(160),
        avg_cadence: None,
        avg_stride_m: None,
        calories: None,
        treadmill: false,
    };
    let inserted = import_ble_run(&app.pool, &fresh).await;
    assert!(inserted, "a new run must insert");
    let runs: Vec<serde_json::Value> = app.get("/runs?limit=500").await.json().await.unwrap();
    assert_eq!(runs.len(), 2);
}

#[test]
fn treadmill_details_payload_decodes() {
    let data = std::fs::read("tests/fixtures/treadmill_details.bin").expect("fixture");
    let parsed = mont::routes::runs::parse_zeppos_treadmill_details_bin(&data)
        .expect("real treadmill payload should decode");

    // Values from the captured session (2026-12-01, ~51 min on the treadmill).
    assert!(
        (9700.0..=9950.0).contains(&parsed.distance_m),
        "distance {}",
        parsed.distance_m
    );
    assert!(
        (3040..=3060).contains(&parsed.duration_s),
        "duration {} s",
        parsed.duration_s
    );
    let cadence = parsed.avg_cadence.expect("cadence");
    assert!((170..=180).contains(&cadence), "avg cadence {cadence}");
    let hr = parsed.avg_hr.expect("avg hr");
    assert!((135..=150).contains(&hr), "avg hr {hr}");
    assert_eq!(parsed.max_hr, Some(165), "max hr");
    assert_eq!(parsed.hr_samples.len(), 3015);
    let (first, last) = (parsed.hr_samples[0], parsed.hr_samples[3014]);
    assert!(first.0 < 30 && (3000..=3060).contains(&last.0));
}

// ── TLV 4 pause markers ──────────────────────────────────────────────────────

/// One details-payload TLV: `[type][len][body…]`.
fn tlv(t: u8, body: &[u8]) -> Vec<u8> {
    let mut v = vec![t, body.len() as u8];
    v.extend_from_slice(body);
    v
}

/// Checkpoint: 4 unknown bytes + timestamp ms LE.
fn tlv1(ts_ms: i64) -> Vec<u8> {
    let mut b = vec![0u8; 4];
    b.extend_from_slice(&ts_ms.to_le_bytes());
    tlv(1, &b)
}

/// Absolute GPS fix (huami units = degrees × 3 000 000).
fn tlv2(lon_deg: f64, lat_deg: f64) -> Vec<u8> {
    let mut b = vec![0u8; 20];
    b[6..10].copy_from_slice(&((lon_deg * 3_000_000.0) as i32).to_le_bytes());
    b[10..14].copy_from_slice(&((lat_deg * 3_000_000.0) as i32).to_le_bytes());
    tlv(2, &b)
}

/// Delta sample: window-offset ms + lon/lat deltas (+ 2 unused bytes).
fn tlv3(off_ms: i64, dlon: i16, dlat: i16) -> Vec<u8> {
    let mut b = Vec::new();
    b.extend_from_slice(&(off_ms as i16).to_le_bytes());
    b.extend_from_slice(&dlon.to_le_bytes());
    b.extend_from_slice(&dlat.to_le_bytes());
    b.extend_from_slice(&[0, 0]);
    tlv(3, &b)
}

/// Pause-state marker: window-offset ms + code (1 start, 4 pause, 5 resume, 6 end).
fn tlv4(off_ms: i64, code: u8) -> Vec<u8> {
    let mut b = Vec::new();
    b.extend_from_slice(&(off_ms as i16).to_le_bytes());
    b.push(code);
    b.push(0);
    tlv(4, &b)
}

#[test]
fn gps_details_duration_excludes_pauses() {
    let t0 = 1_000_000_000_000i64;
    let mut p = Vec::new();
    p.extend(tlv1(t0));
    p.extend(tlv4(0, 1)); // start
    p.extend(tlv2(18.0, 54.0));
    for s in 1..=5i64 {
        p.extend(tlv3(s * 1000, 30, 30));
    }
    p.extend(tlv4(5000, 4)); // pause at t0+5 s
    p.extend(tlv4(30_000, 5)); // resume at t0+30 s (25 s paused)
    for s in 31..=32i64 {
        p.extend(tlv3(s * 1000, 30, 30));
    }
    p.extend(tlv1(t0 + 33_000)); // second checkpoint
    p.extend(tlv3(1000, 30, 30));
    p.extend(tlv3(2000, 30, 30));
    p.extend(tlv4(2500, 6)); // end marker at t0+35.5 s

    let parsed = mont::routes::runs::parse_zeppos_raw_details_bin(&p).expect("decode");
    // Active = [0→5 s] + [30→35.5 s]; the 25 s pause is excluded. The route
    // keeps its wall-clock offsets for map/pace-per-point uses.
    assert_eq!(parsed.duration_s, 10, "active duration");
    assert_eq!(parsed.route.last().unwrap().t, Some(35), "wall-clock route");
}

#[test]
fn gps_details_without_markers_keeps_wall_span() {
    let t0 = 1_000_000_000_000i64;
    let mut p = Vec::new();
    p.extend(tlv1(t0));
    p.extend(tlv2(18.0, 54.0));
    for s in 1..=10i64 {
        p.extend(tlv3(s * 1000, 30, 30));
    }
    let parsed = mont::routes::runs::parse_zeppos_raw_details_bin(&p).expect("decode");
    assert_eq!(parsed.duration_s, 10, "no markers → full wall span");
}

#[tokio::test]
async fn treadmill_import_stores_flagged_run_without_route() {
    let app = common::TestApp::spawn().await;
    let workout = mont::ble::store::BleWorkout {
        source_file: "ble-2026-12-01T17:13:42Z".to_string(),
        started_at: "2026-12-01T17:13:42Z".to_string(),
        duration_s: 3052,
        distance_m: 10028.0,
        avg_hr: Some(142),
        max_hr: Some(165),
        avg_cadence: Some(176),
        avg_stride_m: None,
        calories: Some(650),
        treadmill: true,
    };
    let inserted = import_ble_run(&app.pool, &workout).await;
    assert!(inserted);

    // route stays empty (heatmap skips it), treadmill flag set
    let (route, treadmill): (String, bool) =
        sqlx::query_as("SELECT route_json, treadmill FROM runs")
            .fetch_one(&app.pool)
            .await
            .unwrap();
    assert_eq!(route, "[]");
    assert!(treadmill);

    // a second identical treadmill session dedupes instead of duplicating
    let inserted = import_ble_run(&app.pool, &workout).await;
    assert!(!inserted, "duplicate treadmill session must be skipped");
}

#[tokio::test]
async fn dedupe_ignores_same_distance_duration_on_a_different_date() {
    let app = common::TestApp::spawn().await;

    // Regression: a Feb 22 run (11.44 km / 3631 s) shadowed the Nov 29 run
    // of the same distance+duration because dedupe ignored dates.
    let existing = mont::ble::store::BleWorkout {
        source_file: "gadgetbridge-track-2026-02-22T09_01_35+01_00.gpx".to_string(),
        started_at: "2026-02-22T08:01:35Z".to_string(),
        duration_s: 3631,
        distance_m: 11440.0,
        avg_hr: None,
        max_hr: None,
        avg_cadence: None,
        avg_stride_m: None,
        calories: None,
        treadmill: false,
    };
    sqlx::query(
        "INSERT INTO runs (started_at, duration_s, distance_m, source_file) \
         VALUES (?, ?, ?, ?)",
    )
    .bind(&existing.started_at)
    .bind(existing.duration_s)
    .bind(existing.distance_m)
    .bind(&existing.source_file)
    .execute(&app.pool)
    .await
    .unwrap();

    let incoming = mont::ble::store::BleWorkout {
        source_file: "ble-2026-11-29T14:53:16Z".to_string(),
        started_at: "2026-11-29T14:53:16Z".to_string(),
        duration_s: 3638,
        distance_m: 11390.0,
        avg_hr: None,
        max_hr: None,
        avg_cadence: None,
        avg_stride_m: None,
        calories: None,
        treadmill: false,
    };
    let inserted = import_ble_run(&app.pool, &incoming).await;
    assert!(
        inserted,
        "a same distance+duration run on a different date must insert"
    );
}

#[tokio::test]
async fn exported_gpx_imports_as_the_same_run() {
    let app = common::TestApp::spawn().await;
    let original = import_sample(&app).await;
    let id = original["id"].as_i64().unwrap();
    let before: serde_json::Value = app.get(&format!("/runs/{id}")).await.json().await.unwrap();

    let res = app.get(&format!("/runs/{id}/gpx")).await;
    assert_eq!(res.status(), 200);
    assert_eq!(res.headers()["content-type"], "application/gpx+xml");
    let gpx = res.bytes().await.unwrap().to_vec();
    assert!(mont::ble::gpx_route::parse_gpx_route(&gpx).is_ok());

    let other = common::TestApp::spawn().await;
    let form = reqwest::multipart::Form::new().part(
        "file",
        reqwest::multipart::Part::bytes(gpx).file_name("run.gpx"),
    );
    let res = other
        .client
        .post(other.url("/runs/import"))
        .bearer_auth(&other.token)
        .multipart(form)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), 201);
    let copy: serde_json::Value = res.json().await.unwrap();
    let id = copy["id"].as_i64().unwrap();
    let after: serde_json::Value = other
        .get(&format!("/runs/{id}"))
        .await
        .json()
        .await
        .unwrap();
    for field in ["started_at", "duration_s", "distance_m", "route"] {
        assert_eq!(before[field], after[field], "{field}");
    }
}

#[tokio::test]
async fn gpx_export_without_a_track_is_404() {
    let app = common::TestApp::spawn().await;
    assert_eq!(app.get("/runs/999/gpx").await.status(), 404);

    let id = import_sample(&app).await["id"].as_i64().unwrap();
    sqlx::query("UPDATE runs SET route_json = '[]' WHERE id = ?")
        .bind(id)
        .execute(&app.pool)
        .await
        .unwrap();
    let res = app.get(&format!("/runs/{id}/gpx")).await;
    assert_eq!(res.status(), 404);
}
