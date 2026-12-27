#![allow(dead_code)]

use std::path::PathBuf;

use jsonwebtoken::{Algorithm, EncodingKey, Header};
use mont::{app::build_app, config::Config, db::make_pool, models::AppState};
use serde::{Deserialize, Serialize};
use tokio::net::TcpListener;

const TEST_JWT_SECRET: &str = "test-jwt-secret-for-integration-tests!!";

#[derive(Serialize, Deserialize)]
struct Claims {
    sub: i64,
    exp: u64,
    token_type: String,
}

use sqlx::SqlitePool;

type TestConfigCustomizer = Box<dyn FnOnce(&mut Config)>;

pub struct TestApp {
    pub client: reqwest::Client,
    pub base_url: String,
    pub token: String,
    pub pool: SqlitePool,
    // Kept alive so the temp file isn't deleted while the server is running.
    _db: tempfile::NamedTempFile,
}

impl TestApp {
    pub async fn spawn() -> Self {
        Self::spawn_inner(None, None).await
    }

    pub async fn spawn_with_password_hash(hash: String) -> Self {
        Self::spawn_inner(Some(hash), None).await
    }

    /// Spawn with arbitrary config overrides (e.g. enabling the BLE relay).
    pub async fn spawn_custom(customize: impl FnOnce(&mut Config) + 'static) -> Self {
        Self::spawn_inner(None, Some(Box::new(customize))).await
    }

    async fn spawn_inner(
        password_hash: Option<String>,
        customize: Option<TestConfigCustomizer>,
    ) -> Self {
        let db = tempfile::NamedTempFile::new().expect("temp db");
        let pool = make_pool(db.path().to_str().unwrap().to_string())
            .await
            .expect("pool");

        let mut config = Config {
            verbose: 0,
            quiet: 0,
            bind: "127.0.0.1:0".parse().unwrap(),
            database_path: db.path().to_str().unwrap().to_string(),
            log_file: PathBuf::from("/dev/null"),
            cors_origin: None,
            jwt_secret: Some(TEST_JWT_SECRET.to_string()),
            password_hash,
            usda_api_key: None,
            llm_api_url: "https://openrouter.ai/api/v".to_string(),
            llm_api_key: None,
            llm_model: "deepseek/deepseek-v4-flash".to_string(),
            ble_enabled: false,
            ble_watch_name: "Amazfit Cheetah".to_string(),
            ble_watch_mac: None,
            ble_auth_key: None,
            ble_settle_secs: 30,
            ble_fetch_enabled: false,
            // Tests opt in per-test: the full connect-init adds the ECDH
            // handshake, which only the dedicated test drives.
            ble_full_init: false,
            ble_fetch_lookback_days: 30,
            ble_sessions_dir: None,
            ble_session_timeout_secs: 300,
            ble_timeouts: mont::config::BleTimeouts::default(),
            mkgmap_jar: None,
            osm_cache_dir: None,
        };
        if let Some(customize) = customize {
            customize(&mut config);
        }
        let config = config;

        let pool2 = pool.clone();
        let state = AppState {
            pool,
            jwt_encoding: EncodingKey::from_secret(TEST_JWT_SECRET.as_bytes()),
            config,
            http: reqwest::Client::new(),
            maps_jobs: mont::maps::Jobs::new(),
            ble_session_lock: std::sync::Arc::new(tokio::sync::Mutex::new(())),
        };

        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            axum::serve(
                listener,
                build_app(state).into_make_service_with_connect_info::<std::net::SocketAddr>(),
            )
            .await
            .unwrap();
        });

        let exp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_secs()
            + 3600;
        let token = jsonwebtoken::encode(
            &Header::new(Algorithm::HS256),
            &Claims {
                sub: 1,
                exp,
                token_type: "access".to_string(),
            },
            &EncodingKey::from_secret(TEST_JWT_SECRET.as_bytes()),
        )
        .unwrap();

        Self {
            client: reqwest::Client::new(),
            base_url: format!("http://{addr}"),
            token,
            pool: pool2,
            _db: db,
        }
    }

    pub fn url(&self, path: &str) -> String {
        format!("{}{}", self.base_url, path)
    }

    // ── Authenticated helpers ─────────────────────────────────────────────────

    pub async fn get(&self, path: &str) -> reqwest::Response {
        self.client
            .get(self.url(path))
            .bearer_auth(&self.token)
            .send()
            .await
            .unwrap()
    }

    pub async fn post_json(&self, path: &str, body: &serde_json::Value) -> reqwest::Response {
        self.client
            .post(self.url(path))
            .bearer_auth(&self.token)
            .json(body)
            .send()
            .await
            .unwrap()
    }

    pub async fn post_empty(&self, path: &str) -> reqwest::Response {
        self.client
            .post(self.url(path))
            .bearer_auth(&self.token)
            .header(reqwest::header::CONTENT_LENGTH, "0")
            .send()
            .await
            .unwrap()
    }

    pub async fn patch_empty(&self, path: &str) -> reqwest::Response {
        self.client
            .patch(self.url(path))
            .bearer_auth(&self.token)
            .header(reqwest::header::CONTENT_LENGTH, "0")
            .send()
            .await
            .unwrap()
    }

    pub async fn patch(&self, path: &str, body: serde_json::Value) -> reqwest::Response {
        self.client
            .patch(self.url(path))
            .bearer_auth(&self.token)
            .json(&body)
            .send()
            .await
            .unwrap()
    }

    pub async fn put(&self, path: &str, body: serde_json::Value) -> reqwest::Response {
        self.client
            .put(self.url(path))
            .bearer_auth(&self.token)
            .json(&body)
            .send()
            .await
            .unwrap()
    }

    pub async fn put_empty(&self, path: &str) -> reqwest::Response {
        self.client
            .put(self.url(path))
            .bearer_auth(&self.token)
            .header(reqwest::header::CONTENT_LENGTH, "0")
            .send()
            .await
            .unwrap()
    }

    pub async fn delete(&self, path: &str) -> reqwest::Response {
        self.client
            .delete(self.url(path))
            .bearer_auth(&self.token)
            .send()
            .await
            .unwrap()
    }

    // ── Unauthenticated helpers ───────────────────────────────────────────────

    pub async fn get_public(&self, path: &str) -> reqwest::Response {
        self.client.get(self.url(path)).send().await.unwrap()
    }

    pub async fn post_json_public(
        &self,
        path: &str,
        body: &serde_json::Value,
    ) -> reqwest::Response {
        self.client
            .post(self.url(path))
            .json(body)
            .send()
            .await
            .unwrap()
    }

    // ── Domain shortcuts ──────────────────────────────────────────────────────

    pub async fn create_exercise(&self, name: &str) -> serde_json::Value {
        self.post_json("/exercises", &serde_json::json!({ "name": name }))
            .await
            .json()
            .await
            .unwrap()
    }

    pub async fn create_workout(&self) -> serde_json::Value {
        self.post_empty("/workouts").await.json().await.unwrap()
    }

    pub async fn add_set(
        &self,
        workout_id: i64,
        exercise_id: i64,
        set_number: i64,
        reps: i64,
        weight_kg: f64,
    ) -> serde_json::Value {
        self.post_json(
            &format!("/workouts/{workout_id}/sets"),
            &serde_json::json!({
                "exercise_id": exercise_id,
                "set_number": set_number,
                "reps": reps,
                "weight_kg": weight_kg,
            }),
        )
        .await
        .json()
        .await
        .unwrap()
    }
}

pub fn hash_password(password: &str) -> String {
    use argon2::Argon2;
    use argon2::password_hash::{PasswordHasher, SaltString};
    use rand::rngs::OsRng;
    let salt = SaltString::generate(&mut OsRng);
    Argon2::default()
        .hash_password(password.as_bytes(), &salt)
        .unwrap()
        .to_string()
}
