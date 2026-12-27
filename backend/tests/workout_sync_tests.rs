//! The workout walk against a simulated watch: it serves the first workout
//! started at or after the requested local time, like the real one.

mod common;

use std::time::Duration;

use base64::Engine as _;
use common::TestApp;
use futures_util::{SinkExt, StreamExt};
use mont::ble::codec::{ChunkedDecoder, ChunkedEncoder};
use mont::config::{BleTimeouts, Config};
use serde_json::{Value, json};
use tokio_tungstenite::connect_async;
use tokio_tungstenite::tungstenite::Message;

const AUTH: &str = "00000001-0000-3512-2118-0009af100700";
const WRITE: &str = "00000016-0000-3512-2118-0009af100700";
const READ: &str = "00000017-0000-3512-2118-0009af100700";
const DATA: &str = "00000005-0000-3512-2118-0009af100700";
const WORKOUTS: u8 = 0x06;

const HOUR: i64 = 3600;
const DAY: i64 = 24 * HOUR;

struct Workout {
    start: i64,
    payload: Vec<u8>,
}

#[derive(Default)]
struct FakeWatch {
    workouts: Vec<Workout>,
    utc_offset_secs: i32,
    /// Control actions the phone asks for.
    controls: Vec<Value>,
    /// Stay silent when asked for workouts from before this time.
    silent_before: i64,
    /// Answer this many requests with the first workout, whatever they ask.
    stuck: u32,
    /// Abort this many workout transfers halfway.
    abort: u32,
    workout_requests: u32,
    /// Answer every workout request with this error status.
    refuse: Option<u8>,
    /// Drop a packet from this many workout transfers.
    corrupt: u32,
    /// Drop a packet from this many activity transfers.
    corrupt_activity: u32,
    acks: Vec<u8>,
}

fn b64(data: &[u8]) -> String {
    base64::engine::general_purpose::STANDARD.encode(data)
}

fn now() -> i64 {
    chrono::Utc::now().timestamp()
}

fn checkpoint(ts: i64) -> Vec<u8> {
    let mut out = vec![1, 12, 0, 0, 0, 0];
    out.extend_from_slice(&(ts * 1000).to_le_bytes());
    out
}

/// A GPS run of 20 minutes ending at `end`.
fn run(end: i64) -> Workout {
    gps_workout(end, 170)
}

fn gps_workout(end: i64, cadence: i16) -> Workout {
    let mut payload = Vec::new();
    for minute in 0..=20i32 {
        payload.extend(checkpoint(end - i64::from(20 - minute) * 60));
        payload.extend_from_slice(&[2, 20, 0, 0, 0, 0, 0, 0]);
        payload.extend_from_slice(&(59_800_000 + minute * 6000).to_le_bytes());
        payload.extend_from_slice(&150_180_000i32.to_le_bytes());
        payload.extend_from_slice(&[0; 6]);
        payload.extend_from_slice(&[5, 8, 0, 0]);
        payload.extend_from_slice(&cadence.to_le_bytes());
        payload.extend_from_slice(&[100, 0, 0, 0]);
    }
    Workout {
        start: end - 1200,
        payload,
    }
}

/// A workout without GPS or treadmill samples.
fn strength(end: i64) -> Workout {
    let mut payload = checkpoint(end - 1800);
    payload.extend(checkpoint(end));
    payload.extend_from_slice(&[8, 3, 0, 0, 110]);
    Workout {
        start: end - 1800,
        payload,
    }
}

impl FakeWatch {
    fn with(workouts: Vec<Workout>) -> Self {
        Self {
            workouts,
            ..Self::default()
        }
    }

    fn requested_since(request: &[u8]) -> i64 {
        let year = i32::from(u16::from_le_bytes([request[2], request[3]]));
        let digits = chrono::NaiveDate::from_ymd_opt(year, request[4].into(), request[5].into())
            .and_then(|d| d.and_hms_opt(request[6].into(), request[7].into(), request[8].into()))
            .expect("request time")
            .and_utc()
            .timestamp();
        digits - i64::from(request[9].cast_signed()) * 900
    }

    /// Run one whole sync session against the backend.
    async fn sync(&mut self, app: &TestApp) -> Value {
        let url = format!("{}/ble/ws?token={}", app.base_url, app.token).replacen("http", "ws", 1);
        let (mut ws, _) = connect_async(url).await.expect("ws connect");
        let mut encoder = ChunkedEncoder::new(247);
        let mut decoder = ChunkedDecoder::new();
        let mut pending: Vec<u8> = Vec::new();
        let mut corrupt_now = false;
        let mut summary = Value::Null;

        ws.send(Message::Text(
            json!({"t":"evt","k":"hello","utc_offset_secs":self.utc_offset_secs,
                   "controls":self.controls})
            .to_string()
            .into(),
        ))
        .await
        .unwrap();

        loop {
            let frame = tokio::time::timeout(Duration::from_secs(20), ws.next())
                .await
                .expect("backend went silent")
                .expect("socket closed")
                .expect("socket error");
            let Message::Text(text) = frame else { continue };
            let cmd: Value = serde_json::from_str(text.as_str()).unwrap();
            let mut events = vec![json!({"k":"cmd_result","id":cmd["id"],"ok":true})];
            match cmd["k"].as_str().unwrap() {
                "scan_start" => events
                    .push(json!({"k":"scan_result","mac":"AA:BB:CC:DD:EE:FF","name":"TestWatch"})),
                "connect" => {
                    events.push(json!({"k":"connected","mtu":247}));
                    events.push(json!({"k":"mtu","mtu":247}));
                    events.push(json!({"k":"services","services":[{
                    "uuid":"0000fee0-0000-1000-8000-00805f9b34fb",
                    "characteristics":[
                        {"uuid":AUTH,"indicate":true},
                        {"uuid":WRITE,"write_without_response":true},
                        {"uuid":READ,"notify":true},
                        {"uuid":DATA,"notify":true},
                    ]}]}));
                }
                "write" => {
                    let data = base64::engine::general_purpose::STANDARD
                        .decode(cmd["data"].as_str().unwrap())
                        .unwrap();
                    let mut items = Vec::new();
                    if cmd["char_uuid"] == AUTH {
                        let reply: &[u8] = if data[0] == 0x01 {
                            &[0x10, 0x01, 0x03, 0x05]
                        } else {
                            &[0x10, 0x03, 0x05]
                        };
                        items.push((AUTH, reply.to_vec()));
                    } else if cmd["char_uuid"] == WRITE
                        && let Ok(Some(msg)) = decoder.decode(&data)
                        && msg.endpoint == 0x004b
                    {
                        let replies =
                            self.fetch_control(&msg.payload, &mut pending, &mut corrupt_now);
                        for (is_data, bytes) in replies {
                            if is_data {
                                items.push((DATA, bytes));
                            } else {
                                items.extend(
                                    encoder
                                        .encode(0x004b, &bytes)
                                        .into_iter()
                                        .map(|f| (READ, f)),
                                );
                            }
                        }
                    }
                    if !items.is_empty() {
                        let items: Vec<Value> = items
                            .iter()
                            .map(|(c, d)| json!({"char_uuid":c,"data":b64(d)}))
                            .collect();
                        events.push(json!({"k":"notify_batch","items":items}));
                    }
                }
                "session_summary" => summary = cmd.clone(),
                "shutdown" => {
                    summary["reason"] = cmd["reason"].clone();
                    // the sync log is written before the backend hangs up
                    ws.close(None).await.unwrap();
                    while let Some(Ok(_)) = ws.next().await {}
                    return summary;
                }
                _ => {}
            }
            for mut evt in events {
                evt["t"] = json!("evt");
                ws.send(Message::Text(evt.to_string().into()))
                    .await
                    .unwrap();
            }
        }
    }

    /// Answer one 0x004b message; `true` marks raw data packets.
    fn fetch_control(
        &mut self,
        msg: &[u8],
        pending: &mut Vec<u8>,
        corrupt_now: &mut bool,
    ) -> Vec<(bool, Vec<u8>)> {
        let start_response = |len: usize| {
            let mut out = vec![0x10, 0x01, 0x01];
            out.extend_from_slice(&u32::try_from(len).unwrap().to_le_bytes());
            out.extend_from_slice(&[0xea, 0x07, 1, 1, 0, 0, 0, 4]);
            out
        };
        match msg[0] {
            0x01 if msg[1] == WORKOUTS => {
                if let Some(status) = self.refuse {
                    return vec![(false, vec![0x10, 0x01, status])];
                }
                self.workout_requests += 1;
                let mut since = Self::requested_since(msg);
                if since < self.silent_before {
                    return Vec::new();
                }
                if self.stuck > 0 {
                    self.stuck -= 1;
                    since = 0;
                }
                let next = self
                    .workouts
                    .iter()
                    .filter(|w| w.start >= since)
                    .min_by_key(|w| w.start);
                *pending = next.map(|w| w.payload.clone()).unwrap_or_default();
                *corrupt_now = next.is_some() && self.corrupt > 0;
                if *corrupt_now {
                    self.corrupt -= 1;
                }
                vec![(false, start_response(pending.len()))]
            }
            0x01 if msg[1] == 0x01 && self.corrupt_activity > 0 => {
                self.corrupt_activity -= 1;
                *corrupt_now = true;
                *pending = vec![0; 8 * 120];
                vec![(false, start_response(pending.len()))]
            }
            0x01 => {
                pending.clear();
                vec![(false, start_response(0))]
            }
            0x02 if self.abort > 0 && !pending.is_empty() => {
                self.abort -= 1;
                let half = [&[0], &pending[..100]].concat();
                vec![(true, half), (false, vec![0x10, 0x02, 0x08])]
            }
            0x02 => {
                let mut out: Vec<(bool, Vec<u8>)> = pending
                    .chunks(200)
                    .enumerate()
                    .map(|(i, c)| {
                        let counter = u8::try_from(i % 256).unwrap();
                        (true, [&[counter], c].concat())
                    })
                    .collect();
                if *corrupt_now {
                    out.remove(1);
                }
                let mut end = vec![0x10, 0x02, 0x01];
                end.extend_from_slice(&crc32fast::hash(pending).to_le_bytes());
                out.push((false, end));
                out
            }
            0x03 => {
                self.acks.push(msg[1]);
                vec![(false, vec![0x10, 0x03, 0x01])]
            }
            _ => Vec::new(),
        }
    }
}

async fn app() -> TestApp {
    app_with(|_| {}).await
}

async fn app_with(customize: impl FnOnce(&mut Config) + 'static) -> TestApp {
    TestApp::spawn_custom(|c| {
        c.ble_enabled = true;
        c.ble_watch_name = "TestWatch".to_string();
        c.ble_auth_key = Some("000102030405060708090a0b0c0d0e0f".to_string());
        c.ble_settle_secs = 0;
        c.ble_fetch_enabled = true;
        c.ble_sessions_dir = Some(tempfile::tempdir().unwrap().keep());
        customize(c);
    })
    .await
}

async fn run_count(app: &TestApp) -> i64 {
    sqlx::query_scalar("SELECT COUNT(*) FROM runs")
        .fetch_one(&app.pool)
        .await
        .unwrap()
}

async fn problems(app: &TestApp) -> Vec<String> {
    sqlx::query_scalar("SELECT status FROM ble_sync_log WHERE status != 'ok' ORDER BY id")
        .fetch_all(&app.pool)
        .await
        .unwrap()
}

#[tokio::test]
async fn second_run_of_the_day_is_imported() {
    for utc_offset_secs in [-8 * 3600, 0, 2 * 3600, 5 * 3600 + 45 * 60] {
        let app = app().await;
        let morning = now() - 10 * HOUR;
        let mut watch = FakeWatch::with(vec![run(morning)]);
        watch.utc_offset_secs = utc_offset_secs;
        watch.sync(&app).await;
        watch.sync(&app).await;
        assert_eq!(run_count(&app).await, 1);

        // the same loop again in the evening: same distance, same duration
        watch.workouts.push(run(now() - 60));
        watch.sync(&app).await;
        assert_eq!(run_count(&app).await, 2, "offset {utc_offset_secs}");
        watch.sync(&app).await;
        assert_eq!(run_count(&app).await, 2);
    }
}

#[tokio::test]
async fn whole_history_is_walked_in_one_sync() {
    let app = app().await;
    let runs = (0..25).map(|i| run(now() - 25 * DAY + i * DAY)).collect();
    let mut watch = FakeWatch::with(runs);
    watch.utc_offset_secs = 2 * 3600;
    let summary = watch.sync(&app).await;
    assert_eq!(summary["reason"], "session_complete");
    assert_eq!(run_count(&app).await, 25);
    assert_eq!(watch.workout_requests, 26, "nothing is sent twice");
}

#[tokio::test]
async fn a_run_started_right_after_a_false_start_is_imported() {
    let app = app().await;
    let start = now() - DAY;
    let mut false_start = strength(start);
    false_start.start = start - 70;
    false_start.payload = checkpoint(start - 70);
    let mut watch = FakeWatch::with(vec![false_start, run(start + 1200)]);
    watch.sync(&app).await;
    assert_eq!(run_count(&app).await, 1);
}

async fn workout_pointer(app: &TestApp) -> i64 {
    sqlx::query_scalar("SELECT last_sync_ts FROM watch_sync_state WHERE data_type = 6")
        .fetch_optional(&app.pool)
        .await
        .unwrap()
        .unwrap_or(0)
}

#[tokio::test]
async fn runs_skipped_after_timeouts_are_imported_later() {
    let app = app_with(|c| {
        c.ble_timeouts.fetch_response = Duration::from_millis(500);
    })
    .await;
    let mut watch = FakeWatch::with(vec![run(now() - 10 * DAY), run(now() - 2 * DAY)]);
    watch.silent_before = now() - 8 * DAY;
    watch.sync(&app).await;
    assert_eq!(run_count(&app).await, 1);
    assert!(workout_pointer(&app).await < now() - 10 * DAY);

    watch.silent_before = 0;
    watch.sync(&app).await;
    assert_eq!(run_count(&app).await, 2);
}

#[tokio::test]
async fn a_watch_stuck_on_one_workout_does_not_hold_the_pointer_forever() {
    let app = app().await;
    let mut watch = FakeWatch::with(vec![run(now() - 40 * DAY), run(now() - 2 * DAY)]);
    sqlx::query(
        "INSERT INTO watch_sync_state (data_type, last_sync_ts, last_ack, updated_at) \
         VALUES (6, ?, 9, '')",
    )
    .bind(now() - 41 * DAY)
    .execute(&app.pool)
    .await
    .unwrap();
    watch.stuck = 4;
    watch.sync(&app).await;
    assert_eq!(run_count(&app).await, 2);
    let behind = now() - workout_pointer(&app).await;
    assert!((29 * DAY..=31 * DAY).contains(&behind), "{behind}");
}

#[tokio::test]
async fn a_transfer_the_watch_aborts_is_reported_and_retried_next_time() {
    let app = app().await;
    let mut watch = FakeWatch::with(vec![run(now() - 2 * DAY)]);
    watch.abort = 1;
    let summary = watch.sync(&app).await;
    assert_eq!(summary["reason"], "session_complete");
    assert_eq!(problems(&app).await, ["rejected"]);
    watch.sync(&app).await;
    assert_eq!(run_count(&app).await, 1);
}

#[tokio::test]
async fn a_long_sync_that_imported_everything_is_not_a_timeout() {
    let app = app_with(|c| {
        c.ble_session_timeout_secs = 1;
        c.ble_settle_secs = 2;
    })
    .await;
    let summary = FakeWatch::with(vec![run(now() - DAY)]).sync(&app).await;
    assert_eq!(summary["reason"], "session_complete");
}

#[tokio::test]
async fn a_silent_key_exchange_does_not_stop_the_sync() {
    let quick = |c: &mut Config| {
        c.ble_timeouts = BleTimeouts {
            controls_reply: Duration::from_millis(500),
            ..BleTimeouts::default()
        };
    };
    let app = app_with(move |c| {
        quick(c);
        c.ble_full_init = true;
    })
    .await;
    let mut watch = FakeWatch::with(vec![run(now() - DAY)]);
    assert_eq!(watch.sync(&app).await["reason"], "session_complete");
    assert_eq!(run_count(&app).await, 1);

    // Wi-Fi control needs the session key, so there it is an error.
    let app = app_with(quick).await;
    watch.controls = vec![json!({"k":"hotspot_stop"})];
    assert_eq!(watch.sync(&app).await["reason"], "controls_timeout");
}

#[tokio::test]
async fn unsupported_workout_does_not_block_later_runs() {
    let app = app().await;
    let mut watch = FakeWatch::with(vec![
        run(now() - 3 * DAY),
        strength(now() - 2 * DAY),
        run(now() - DAY),
    ]);
    watch.sync(&app).await;
    assert_eq!(run_count(&app).await, 2);
    assert_eq!(problems(&app).await, ["unsupported"]);
}

#[tokio::test]
async fn rides_and_walks_are_not_saved_as_runs() {
    let app = app().await;
    let mut watch = FakeWatch::with(vec![
        gps_workout(now() - 3 * DAY, 0),
        gps_workout(now() - 2 * DAY, 100),
        run(now() - DAY),
    ]);
    watch.sync(&app).await;
    assert_eq!(run_count(&app).await, 1);
    assert_eq!(problems(&app).await, ["unsupported", "unsupported"]);
}

#[tokio::test]
async fn a_late_gps_fix_does_not_move_the_start() {
    let app = app().await;
    let end = now() - DAY;
    let mut workout = run(end);
    let mut payload = checkpoint(end - 1500);
    payload.append(&mut workout.payload);
    workout.payload = payload;
    FakeWatch::with(vec![workout]).sync(&app).await;
    let (start, duration): (i64, i64) =
        sqlx::query_as("SELECT CAST(strftime('%s', started_at) AS INTEGER), duration_s FROM runs")
            .fetch_one(&app.pool)
            .await
            .unwrap();
    assert_eq!((start, duration), (end - 1500, 1500));
}

#[tokio::test]
async fn refused_request_keeps_the_pointer_and_is_reported() {
    let app = app().await;
    let mut watch = FakeWatch::with(vec![run(now() - 2 * DAY)]);
    watch.refuse = Some(0x08);
    let summary = watch.sync(&app).await;
    assert_eq!(summary["fetch_errors"], 1);
    assert_eq!(problems(&app).await, ["rejected"]);

    watch.refuse = None;
    watch.sync(&app).await;
    assert_eq!(run_count(&app).await, 1);
}

#[tokio::test]
async fn workout_that_shows_up_late_is_still_imported() {
    let app = app().await;
    let mut watch = FakeWatch::default();
    watch.sync(&app).await;
    watch.workouts.push(run(now() - 3 * HOUR));
    watch.sync(&app).await;
    assert_eq!(run_count(&app).await, 1);
}

#[tokio::test]
async fn lost_packets_are_retried_and_never_dropped_from_the_watch() {
    let app = app().await;
    let mut watch = FakeWatch::with(vec![run(now() - 2 * DAY)]);
    watch.corrupt = 1;
    watch.corrupt_activity = 1;
    watch.sync(&app).await;
    assert_eq!(run_count(&app).await, 1);
    assert!(problems(&app).await.is_empty());

    let app = self::app().await;
    watch.corrupt = 2;
    watch.acks.clear();
    watch.sync(&app).await;
    assert_eq!(run_count(&app).await, 0);
    assert_eq!(problems(&app).await, ["crc_error"]);
    assert!(!watch.acks.contains(&0x01));
    watch.sync(&app).await;
    assert_eq!(run_count(&app).await, 1);
}

#[tokio::test]
async fn deleted_run_stays_deleted() {
    let app = app().await;
    let mut watch = FakeWatch::with(vec![run(now() - 2 * HOUR)]);
    watch.sync(&app).await;
    let id: i64 = sqlx::query_scalar("SELECT id FROM runs")
        .fetch_one(&app.pool)
        .await
        .unwrap();
    assert!(
        app.delete(&format!("/runs/{id}"))
            .await
            .status()
            .is_success()
    );
    sqlx::query("DELETE FROM watch_sync_state")
        .execute(&app.pool)
        .await
        .unwrap();
    watch.sync(&app).await;
    assert_eq!(run_count(&app).await, 0);
}
