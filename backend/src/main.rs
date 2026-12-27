#![deny(
    warnings,
    clippy::all,
    clippy::pedantic,
    clippy::nursery,
    clippy::cargo
)]
#![allow(clippy::multiple_crate_versions)]

use clap::Parser;
use tokio::net::TcpListener;

use mont::{
    app::build_app,
    config::{Cli, Commands},
    db::make_pool,
    logging::init_logging,
    models::AppState,
};

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    // Load backend/.env if present (dev convenience); real env vars win.
    // dotenvy, not `source`: values may contain spaces and `$` (argon2 PHC
    // strings), which a shell would word-split or expand.
    dotenvy::dotenv().ok();

    let cli = Cli::parse();

    if let Some(command) = cli.command {
        return handle_command(command);
    }

    let mut config = cli.config;

    let _log_guards = init_logging(&config);

    if config.jwt_secret.is_none() {
        use rand::Rng;
        let secret: String = rand::thread_rng()
            .sample_iter(&rand::distributions::Alphanumeric)
            .take(32)
            .map(char::from)
            .collect();
        tracing::warn!(
            "No JWT secret provided, generated random secret (tokens will be invalid on restart)"
        );
        config.jwt_secret = Some(secret);
    }

    match config.jwt_secret.as_deref().map(str::trim) {
        // Anyone can sign tokens with an empty key.
        Some("") => anyhow::bail!("MONT_JWT_SECRET is set but empty: check the secret file"),
        Some(secret) if secret.len() < 32 => {
            tracing::warn!("MONT_JWT_SECRET is short: use at least 32 random characters");
        }
        _ => {}
    }

    log_config(&config);

    let pool = make_pool(config.database_path.clone()).await?;

    // Safe: we ensured jwt_secret is Some above
    let jwt_secret = config
        .jwt_secret
        .as_ref()
        .expect("jwt_secret was set above");
    let state = AppState {
        pool,
        jwt_encoding: jsonwebtoken::EncodingKey::from_secret(jwt_secret.as_bytes()),
        config: config.clone(),
        http: reqwest::Client::new(),
        maps_jobs: mont::maps::Jobs::new(),
        ble_session_lock: std::sync::Arc::new(tokio::sync::Mutex::new(())),
    };

    let app = build_app(state.clone());

    let listener = TcpListener::bind(config.bind).await?;
    axum::serve(
        listener,
        app.into_make_service_with_connect_info::<std::net::SocketAddr>(),
    )
    .await?;
    Ok(())
}

fn handle_command(command: Commands) -> anyhow::Result<()> {
    match command {
        Commands::HashPassword => hash_password_interactive(),
    }
}

fn hash_password_interactive() -> anyhow::Result<()> {
    use argon2::Argon2;
    use password_hash::{PasswordHasher, SaltString};
    use rand::rngs::OsRng;

    println!("Enter password to hash:");
    let password = rpassword::read_password()?;

    if password.trim().is_empty() {
        anyhow::bail!("Password cannot be empty");
    }
    if password.len() < 8 {
        anyhow::bail!("Password must be at least 8 characters");
    }

    let salt = SaltString::generate(&mut OsRng);
    let hash = Argon2::default()
        .hash_password(password.as_bytes(), &salt)
        .map_err(|e| anyhow::anyhow!("Failed to hash password: {e}"))?
        .to_string();

    println!("\nArgon2 password hash:");
    println!("{hash}");
    println!("\nAdd this to your .env file:");
    println!("MONT_PASSWORD_HASH='{hash}'");

    Ok(())
}

fn log_config(config: &mont::config::Config) {
    tracing::info!("=== Configuration ===");
    tracing::info!("Bind address: {}", config.bind);
    tracing::info!("Database path: {}", config.database_path);
    tracing::info!("Log file: {}", config.log_file.display());
    tracing::info!(
        "CORS origin: {}",
        config.cors_origin.as_deref().unwrap_or("<allow all>")
    );
    tracing::info!(
        "JWT secret: {}",
        if config.jwt_secret.is_some() {
            "<set>"
        } else {
            "<not set>"
        }
    );
    tracing::info!(
        "Password hash: {}",
        if config.password_hash.is_some() {
            "<set>"
        } else {
            "<not set>"
        }
    );
    tracing::info!(
        "USDA API key: {}",
        if config.usda_api_key.is_some() {
            "<set>"
        } else {
            "<not set>"
        }
    );
    tracing::info!("LLM API URL: {}", config.llm_api_url);
    tracing::info!(
        "LLM API key: {}",
        if config.llm_api_key.is_some() {
            "<set>"
        } else {
            "<not set>"
        }
    );
    tracing::info!("LLM model: {}", config.llm_model);
    tracing::info!("====================");
}
