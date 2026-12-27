use axum::{
    body::Body,
    extract::ConnectInfo,
    http::{Request, StatusCode, header},
    response::{IntoResponse, Response},
};
use std::{
    collections::HashMap,
    net::SocketAddr,
    sync::{Arc, Mutex, PoisonError},
    time::{Duration, Instant},
};

#[derive(Clone)]
pub struct RateLimiter {
    requests: Arc<Mutex<HashMap<String, Vec<Instant>>>>,
    max_requests: usize,
    window: Duration,
}

impl RateLimiter {
    #[must_use]
    pub fn new(max_requests: usize, window_secs: u64) -> Self {
        Self {
            requests: Arc::new(Mutex::new(HashMap::new())),
            max_requests,
            window: Duration::from_secs(window_secs),
        }
    }

    #[must_use]
    #[allow(clippy::significant_drop_tightening)]
    pub fn check(&self, key: &str) -> bool {
        let now = Instant::now();
        let cutoff = now.checked_sub(self.window).unwrap_or(now);

        let mut requests = self.requests.lock().unwrap_or_else(PoisonError::into_inner);

        let entry = requests.entry(key.to_string()).or_default();
        entry.retain(|&t| t > cutoff);

        if entry.len() >= self.max_requests {
            return false;
        }

        entry.push(now);
        true
    }
}

#[derive(Clone)]
pub struct RateLimitState {
    pub general: RateLimiter,
    pub login: RateLimiter,
}

impl RateLimitState {
    #[must_use]
    pub fn new() -> Self {
        Self {
            general: RateLimiter::new(100, 60), // 100 requests per minute
            login: RateLimiter::new(5, 60),     // 5 login attempts per minute
        }
    }
}

impl Default for RateLimitState {
    fn default() -> Self {
        Self::new()
    }
}

/// The address the rate limit counts against.
///
/// Forwarding headers are only believed from a reverse proxy on this machine,
/// and only the last `X-Forwarded-For` entry: that one was added by the proxy,
/// everything before it is whatever the client sent.
fn get_client_ip(request: &Request<Body>) -> String {
    let peer = request
        .extensions()
        .get::<ConnectInfo<SocketAddr>>()
        .map(|info| info.0.ip().to_canonical());
    if let Some(ip) = peer.filter(|ip| !ip.is_loopback()) {
        return ip.to_string();
    }
    let header = |name: &str| {
        request
            .headers()
            .get_all(name)
            .iter()
            .next_back()
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.rsplit(',').next())
            .map(str::trim)
            .filter(|v| !v.is_empty())
            .map(str::to_string)
    };
    header("x-forwarded-for")
        .or_else(|| header("x-real-ip"))
        .or_else(|| peer.map(|ip| ip.to_string()))
        .unwrap_or_else(|| "unknown".to_string())
}

pub async fn rate_limit_middleware(
    axum::extract::State(rate_limit): axum::extract::State<RateLimitState>,
    request: Request<Body>,
    next: axum::middleware::Next,
) -> Response {
    let ip = get_client_ip(&request);
    let path = request.uri().path();

    let allowed = if path == "/auth/login" {
        rate_limit.login.check(&ip)
    } else {
        rate_limit.general.check(&ip)
    };

    if !allowed {
        return (
            StatusCode::TOO_MANY_REQUESTS,
            [(header::RETRY_AFTER, "60")],
            "Rate limit exceeded. Please try again later.",
        )
            .into_response();
    }

    next.run(request).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_proxy_on_this_machine_is_believed() {
        let ip = |peer: &str| {
            let mut request = Request::builder()
                .header("x-forwarded-for", "10.0.0.1, 203.0.113.7")
                .body(Body::empty())
                .expect("request");
            let peer: SocketAddr = peer.parse().expect("address");
            request.extensions_mut().insert(ConnectInfo(peer));
            get_client_ip(&request)
        };
        assert_eq!(ip("127.0.0.1:1234"), "203.0.113.7");
        assert_eq!(ip("[::ffff:127.0.0.1]:1234"), "203.0.113.7");
        assert_eq!(ip("192.168.1.20:1234"), "192.168.1.20");
    }
}
