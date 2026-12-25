//! A restricted mode of Monitor. Only sampling moves to SSH. Each URL owns
//! its credentials, SQLite history, current_metrics and per-device counters.
use super::{
    App, AppState, HttpRequest, HttpResponse, SharedCfg, authz, capabilities_for, health_check,
    login, metrics, monitoring, web,
};
use crate::{
    core::config::{Config, MonitoringConfig, ServerConfig},
    db,
    monitoring::ssh::{Remote, Sampler},
    utils::error::Result as ApiResult,
};
use anyhow::{Context, Result, ensure};
use sbm_parser::SystemType;
use serde::Deserialize;
use std::{
    collections::HashSet,
    net::SocketAddr,
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};
use tokio::task::JoinSet;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Fleet {
    listen: SocketAddr,
    state_dir: PathBuf,
    known_hosts: PathBuf,
    interval_seconds: u64,
    timeout_seconds: u64,
    hosts: Vec<Host>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Host {
    id: String,
    name: String,
    platform: String,
    address: Option<SocketAddr>,
    user: Option<String>,
    key_file: Option<PathBuf>,
    password_hash: String,
}

struct Target {
    id: String,
    system: SystemType,
    remote: Option<Remote>,
    config: Config,
    hash: String,
    interval: Duration,
    timeout: Duration,
}

fn targets(fleet: Fleet, base: &Path) -> Result<Vec<Target>> {
    ensure!(
        fleet.listen.ip().is_loopback(),
        "SSH Monitor requires a loopback listener"
    );
    ensure!((1..=128).contains(&fleet.hosts.len()), "invalid host count");
    ensure!(
        (2..=3600).contains(&fleet.interval_seconds) && (1..=60).contains(&fleet.timeout_seconds),
        "invalid sampling interval or timeout"
    );
    let mut seen = HashSet::new();
    let mut result = Vec::new();
    let state_dir = base.join(fleet.state_dir);
    let known_hosts = base.join(fleet.known_hosts);
    ensure!(
        !known_hosts
            .to_string_lossy()
            .contains(['"', '\n', '\r', '%', '$', '\\']),
        "unsafe known_hosts path"
    );
    let sockets = PathBuf::from(format!(
        "/tmp/sbm-ssh-{}",
        crate::utils::secrets::random_hex(8)?
    ));
    for host in fleet.hosts {
        ensure!(
            (1..=64).contains(&host.id.len())
                && host
                    .id
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
                && seen.insert(host.id.clone()),
            "invalid or duplicate Monitor ID"
        );
        ensure!(!host.name.trim().is_empty(), "empty host name");
        let local = host.platform == "local";
        let system = match host.platform.as_str() {
            "linux" => SystemType::Linux,
            "bsd" | "macos" => SystemType::Bsd,
            "windows" => SystemType::Windows,
            "local" => monitoring::system_type(),
            _ => anyhow::bail!("invalid target platform"),
        };
        let remote = if local {
            ensure!(
                host.address.is_none() && host.user.is_none() && host.key_file.is_none(),
                "local host cannot have SSH options"
            );
            None
        } else {
            let address = host.address.context("missing target address")?;
            let user = host.user.context("missing login user")?;
            ensure!(
                address.port() > 0 && !user.trim().is_empty() && !user.contains(['\r', '\n']),
                "invalid SSH address or user"
            );
            ensure!(known_hosts.is_file(), "missing known_hosts file");
            let key = host.key_file.map(|k| base.join(k));
            if let Some(path) = &key {
                ensure!(path.is_file(), "missing identity for {}", host.id);
            }
            Some(Remote {
                address,
                user,
                key,
                known_hosts: known_hosts.clone(),
                control: sockets.join(format!("c{}", result.len())),
            })
        };
        let mut monitor = MonitoringConfig {
            interval_seconds: fleet.interval_seconds,
            ..Default::default()
        };
        if let Some(r) = &mut monitor.data_retention {
            r.metrics_days = 1;
            r.cleanup_interval_hours = 1;
            r.max_db_size_mb = 64;
        }
        let file = state_dir.join(&host.id).join("monitor.sqlite");
        ensure!(
            !file.to_string_lossy().contains(['?', '#', '%']),
            "unsafe state directory"
        );
        let config = Config {
            database_url: Some(format!("sqlite://{}", file.display())),
            server: Some(ServerConfig {
                name: Some(host.name),
                ..Default::default()
            }),
            monitoring: Some(monitor),
            ..Config::default()
        };
        ensure!(
            host.password_hash.parse::<bcrypt::HashParts>().is_ok(),
            "invalid password hash for {}",
            host.id
        );
        result.push(Target {
            id: host.id,
            system,
            remote,
            config,
            hash: host.password_hash,
            interval: Duration::from_secs(fleet.interval_seconds),
            timeout: Duration::from_secs(fleet.timeout_seconds),
        });
    }
    if result.iter().any(|t| t.remote.is_some()) {
        monitoring::private_dir(sockets)?;
    }
    Ok(result)
}

impl Target {
    async fn open(&mut self) -> Result<Arc<AppState>> {
        let dir = self.config.jwt_secret_path().parent().unwrap().to_owned();
        monitoring::private_dir(dir)?;
        self.config.resolve_jwt_secret()?;
        let pool = db::database::init(&self.config.get_database_url()).await?;
        if let Some(account) = db::accounts::owner(&pool).await? {
            if account.password_hash != self.hash {
                db::accounts::set_password_hash(&pool, &self.hash).await?;
            }
        } else {
            db::accounts::insert_owner(&pool, &self.hash).await?;
        }
        let retention = self
            .config
            .get_monitoring()
            .data_retention
            .unwrap_or_default();
        let cleanup = pool.clone();
        tokio::spawn(async move {
            if let Err(e) = db::cleanup::start_cleanup_scheduler(cleanup, retention, None).await {
                tracing::error!("Monitor history cleanup stopped: {e}");
            }
        });
        Ok(AppState::new(Arc::new(self.config.clone()), pool))
    }

    async fn check(self) -> Result<()> {
        let mut sampler = Sampler::default();
        let first = sampler
            .sample(
                self.remote.as_ref(),
                self.system,
                &self.config,
                None,
                true,
                self.timeout,
            )
            .await?;
        tokio::time::sleep(Duration::from_secs(1)).await;
        let m = sampler
            .sample(
                self.remote.as_ref(),
                self.system,
                &self.config,
                Some(&first),
                false,
                self.timeout,
            )
            .await?;
        ensure!(m.memory.total > 0, "missing memory reading");
        println!(
            "{} {:?} memory={} mounts={} interfaces={} cores={}",
            self.id,
            self.system,
            m.memory.total,
            m.disk_details.len(),
            m.ifaces.len(),
            m.cpu_cores.len()
        );
        Ok(())
    }

    async fn poll(self, state: Arc<AppState>) {
        let mut sampler = Sampler::default();
        let mut previous = None;
        let mut next_extended = tokio::time::Instant::now();
        let extended_interval = Duration::from_secs(
            self.config
                .get_monitoring()
                .effective_extended_interval_secs(),
        );
        let mut failures = 0u32;
        loop {
            let extended = tokio::time::Instant::now() >= next_extended;
            if extended {
                next_extended = tokio::time::Instant::now() + extended_interval;
            }
            match sampler
                .sample(
                    self.remote.as_ref(),
                    self.system,
                    &self.config,
                    previous.as_ref(),
                    extended,
                    self.timeout,
                )
                .await
            {
                Ok(m) => {
                    failures = 0;
                    if let Err(e) =
                        monitoring::store_metrics(&state.db, &m, previous.as_ref()).await
                    {
                        tracing::error!(target_id=%self.id,"Monitor history: {e}");
                    }
                    state
                        .velocity_manager
                        .write()
                        .await
                        .update_server_metrics(
                            &m.server_name,
                            m.network.rx_bytes,
                            m.network.tx_bytes,
                            m.cpu_cores.clone(),
                            m.timestamp,
                        )
                        .await;
                    *state.current_metrics.write().await = Some(m.clone());
                    previous = Some(m);
                }
                Err(e) => {
                    tracing::warn!(target_id=%self.id,"Monitor collection: {e}");
                    // A multiplexed SSH connection can disappear between
                    // samples. Retry once with the original timestamp still
                    // visible. Never store a synthetic history point.
                    if failures == 0 && previous.is_some() {
                        failures = 1;
                        tokio::time::sleep(Duration::from_secs(1)).await;
                        continue;
                    }
                    *state.current_metrics.write().await = None;
                    previous = None;
                    sampler = Sampler::default();
                    next_extended = tokio::time::Instant::now();
                    failures = (failures + 1).min(3);
                }
            }
            tokio::time::sleep(self.interval * (1 << failures)).await;
        }
    }
}

#[derive(Clone)]
struct Mount {
    id: String,
    platform: SystemType,
    ssh: bool,
    state: Arc<AppState>,
}

async fn capabilities(req: HttpRequest, mount: Mount) -> ApiResult<HttpResponse> {
    let state = &mount.state;
    if let Err(r) = authz::read_caller(&req, state).await {
        return Ok(r);
    }
    let body = capabilities_for(state, None, false, mount.platform, mount.ssh, true).await;
    Ok(HttpResponse::Ok().json(&body))
}

// Use the original credential, widget token, health, metrics and history
// handlers. Never mount the agent's administrative, shell, file or WS routes.
fn register(cfg: &mut web::ServiceConfig<()>, mounts: &[Mount]) {
    for mount in mounts {
        let user = mount.state.clone();
        let issuer = user.clone();
        let revoker = user.clone();
        let current = user.clone();
        let history = user.clone();
        let status = user.clone();
        let caps = mount.clone();
        cfg.service(
            web::scope(format!("/ssh-monitor/hosts/{}/api/v1", mount.id))
                .middleware(crate::api::protocol::Protocol)
                .middleware(crate::api::unread_body::CloseUnreadBody)
                .route("/health", web::get().to(health_check))
                .route(
                    "/login",
                    web::post().to(move |req, body| login::login(req, body, user.clone())),
                )
                .route(
                    "/capabilities",
                    web::get().to(move |req| capabilities(req, caps.clone())),
                )
                .route(
                    "/metrics",
                    web::get().to(move |req| metrics::get_metrics(req, current.clone())),
                )
                .route(
                    "/metrics/history",
                    web::get().to(move |req| metrics::get_metrics_history(req, history.clone())),
                )
                .route(
                    "/status",
                    web::get().to(move |req| metrics::get_status(req, status.clone())),
                )
                .service(
                    web::resource("/watch-token")
                        .route(web::post().to(move |req, body| {
                            login::issue_watch_token(req, issuer.clone(), body)
                        }))
                        .route(web::delete().to(move |req, body| {
                            login::revoke_watch_token(req, revoker.clone(), body)
                        })),
                ),
        );
    }
}

pub async fn serve(path: &Path, check: bool) -> Result<()> {
    let path = path.canonicalize()?;
    let base = path.parent().context("missing config directory")?;
    let fleet: Fleet = serde_json::from_slice(&std::fs::read(&path)?)?;
    let addr = fleet.listen;
    let state_dir = base.join(&fleet.state_dir);
    let targets = targets(fleet, base)?;
    if check {
        let mut checks = JoinSet::new();
        for t in targets {
            let id = t.id.clone();
            checks.spawn(async move { t.check().await.with_context(|| id) });
        }
        let mut errors = 0;
        while let Some(result) = checks.join_next().await {
            if let Err(e) = result? {
                tracing::error!("{e:#}");
                errors += 1;
            }
        }
        ensure!(errors == 0, "{errors} sample checks failed");
        return Ok(());
    }
    monitoring::private_dir(state_dir)?;
    let mut mounts = Vec::new();
    for mut t in targets {
        let state = t.open().await?;
        mounts.push(Mount {
            id: t.id.clone(),
            platform: t.system,
            ssh: t.remote.is_some(),
            state: state.clone(),
        });
        tokio::spawn(t.poll(state));
    }
    let mounts = Arc::new(mounts);
    web::HttpServer::new(async move |_| App::<()>::new().configure(|cfg| register(cfg, &mounts)))
        .workers(2)
        .affinity(ntex::server::Affinity::Disabled)
        .bind(addr, SharedCfg::default())?
        .run()
        .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn example() -> Fleet {
        let hash = bcrypt::hash("test fixture", 4).unwrap();
        serde_json::from_value(serde_json::json!({
            "listen":"127.0.0.1:19000", "stateDir":"state",
            "knownHosts":"known_hosts", "intervalSeconds":10, "timeoutSeconds":6,
            "hosts":[
                {"id":"alpha","platform":"local","name":"A","passwordHash":hash},
                {"id":"beta","platform":"local","name":"B","passwordHash":hash}
            ]
        }))
        .unwrap()
    }

    #[test]
    fn isolate_host_state_and_credentials() {
        let ts = targets(example(), Path::new(".")).unwrap();
        assert_ne!(
            ts[0].config.get_database_url(),
            ts[1].config.get_database_url()
        );
        assert_ne!(
            ts[0].config.jwt_secret_path(),
            ts[1].config.jwt_secret_path()
        );
    }

    #[test]
    fn reject_broad_listener_ambiguous_hosts_and_path_components() {
        let mut f = example();
        f.listen = "0.0.0.0:19000".parse().unwrap();
        assert!(targets(f, Path::new(".")).is_err());
        for id in ["alpha", "../x", "", "x/extra", "a%2fb"] {
            let mut f = example();
            f.hosts[1].id = id.into();
            assert!(targets(f, Path::new(".")).is_err());
        }
    }
}
