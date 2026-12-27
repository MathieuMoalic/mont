mod common;

use std::io::Write;
use std::sync::{Arc, Mutex};

use common::TestApp;

#[derive(Clone, Default)]
struct Buffer(Arc<Mutex<Vec<u8>>>);

impl Write for Buffer {
    fn write(&mut self, data: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(data);
        Ok(data.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

#[tokio::test]
async fn secrets_stay_out_of_the_payload_log() {
    const WATCH_KEY: &str = "000102030405060708090a0b0c0d0e0f";
    let buffer = Buffer::default();
    let writer = buffer.clone();
    tracing_subscriber::fmt()
        .with_max_level(tracing::Level::DEBUG)
        .with_writer(move || writer.clone())
        .init();
    let app = TestApp::spawn_custom(|c| {
        c.ble_enabled = true;
        c.ble_auth_key = Some(WATCH_KEY.to_string());
        c.password_hash = Some(common::hash_password("correct horse"));
    })
    .await;

    let login = serde_json::json!({ "password": "correct horse" });
    let tokens = app.post_json("/auth/login", &login).await;
    assert_eq!(tokens.status(), 200);
    let tokens: serde_json::Value = tokens.json().await.unwrap();
    let config = app.get("/ble/companion-config").await.text().await.unwrap();
    assert!(config.contains(WATCH_KEY));
    let weight = serde_json::json!({ "weight_kg": 71.25 });
    assert_eq!(app.post_json("/weight", &weight).await.status(), 201);

    let log = String::from_utf8(buffer.0.lock().unwrap().clone()).unwrap();
    assert!(log.contains("71.25"), "ordinary bodies are logged");
    assert!(log.contains("/ble/companion-config"), "requests are logged");
    for secret in ["correct horse", WATCH_KEY] {
        assert!(!log.contains(secret));
    }
    for token in tokens.as_object().unwrap().values() {
        let token = token.as_str().unwrap_or_default();
        assert!(token.len() < 20 || !log.contains(token));
    }
}

#[tokio::test]
async fn the_watch_key_needs_a_login() {
    let app = TestApp::spawn_custom(|c| c.ble_enabled = true).await;
    let res = reqwest::get(app.url("/ble/companion-config"))
        .await
        .unwrap();
    assert_eq!(res.status(), 401);
}
