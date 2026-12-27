#![deny(
    warnings,
    clippy::all,
    clippy::pedantic,
    clippy::nursery,
    clippy::cargo
)]
#![allow(clippy::multiple_crate_versions)]

pub mod app;
pub mod auth_middleware;
pub mod ble;
pub mod config;
pub mod db;
pub mod embedded_web;
pub mod error;
pub mod hr_zones;
pub mod logging;
pub mod map_styles;
pub mod maps;
pub mod models;
pub mod pagination;
pub mod profile;
pub mod rate_limit;
pub mod routes;
pub mod vo2max;
pub mod weather;
