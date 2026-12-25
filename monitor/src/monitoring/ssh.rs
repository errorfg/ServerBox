//! Run the app's status probes over an existing OpenSSH transport. HTTP
//! callers can only read cached samples and never supply SSH arguments.
use super::SystemMetrics;
use super::adapt::{adapt_status, summary_core};
use super::script::{MAX_COMMAND_OUTPUT_BYTES, ScriptExecution};
use super::service::{NativeSampler, collect_metrics};
use crate::core::config::Config;
use anyhow::{Context, Result, ensure};
use sbm_parser::{
    SystemType,
    script::{self, ShellFunc},
    types::CpuCore,
};
use std::{collections::HashMap, net::SocketAddr, path::PathBuf, process::Stdio, time::Duration};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    process::Command,
};

pub struct Remote {
    pub address: SocketAddr,
    pub user: String,
    pub key: Option<PathBuf>,
    pub known_hosts: PathBuf,
    pub control: PathBuf,
}

impl Remote {
    fn command(&self, system: SystemType) -> Command {
        let mut cmd = Command::new("/usr/bin/ssh");
        cmd.args([
            "-F",
            "/dev/null",
            "-T",
            "-oBatchMode=yes",
            "-oStrictHostKeyChecking=yes",
            "-oGlobalKnownHostsFile=/dev/null",
            "-oUpdateHostKeys=no",
            "-oCheckHostIP=no",
            "-oClearAllForwardings=yes",
            "-oForwardAgent=no",
            "-oForwardX11=no",
            "-oControlMaster=auto",
            "-oControlPersist=45s",
            "-oConnectTimeout=6",
            "-oServerAliveInterval=10",
            "-oServerAliveCountMax=2",
            "-oLogLevel=ERROR",
        ])
        .arg("-S")
        .arg(&self.control)
        .arg("-o")
        .arg(format!(
            "UserKnownHostsFile=\"{}\"",
            self.known_hosts.display()
        ));
        if let Some(key) = &self.key {
            cmd.arg("-oIdentitiesOnly=yes").arg("-i").arg(key);
        }
        cmd.arg("-p")
            .arg(self.address.port().to_string())
            .arg("-l")
            .arg(&self.user)
            .arg(self.address.ip().to_string());
        match system {
            SystemType::Windows => {
                // Read a complete script on stdin. The endpoint may use either
                // cmd or PowerShell as its default OpenSSH shell.
                cmd.arg(script::encoded_powershell_command(
                    "& ([scriptblock]::Create([Console]::In.ReadToEnd()))",
                ));
            }
            _ => {
                cmd.arg("sh -s");
            }
        }
        cmd
    }

    async fn read(&self, system: SystemType, extended: bool, timeout: Duration) -> Result<Vec<u8>> {
        let input = script::monitor_probe(system, extended);
        let mut cmd = self.command(system);
        let mut child = cmd
            .kill_on_drop(true)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()?;
        let mut stdin = child.stdin.take().context("no SSH stdin")?;
        let stdout = child.stdout.take().context("no SSH stdout")?;
        tokio::time::timeout(timeout, async {
            let write = async move {
                stdin.write_all(input.as_bytes()).await?;
                stdin.shutdown().await
            };
            let read = async move {
                let mut data = Vec::new();
                stdout
                    .take(MAX_COMMAND_OUTPUT_BYTES + 1)
                    .read_to_end(&mut data)
                    .await?;
                Ok::<_, std::io::Error>(data)
            };
            let (_, bytes) = tokio::try_join!(write, read)?;
            ensure!(
                bytes.len() as u64 <= MAX_COMMAND_OUTPUT_BYTES,
                "SSH status output exceeds limit"
            );
            ensure!(child.wait().await?.success(), "SSH status request failed");
            Ok(bytes)
        })
        .await
        .context("SSH sampling timed out")?
    }
}

/// A separate counter baseline for each configured host, including loopback.
#[derive(Default)]
pub struct Sampler {
    native: NativeSampler,
    prev_cpu: Option<CpuCore>,
}

impl Sampler {
    pub async fn sample(
        &mut self,
        remote: Option<&Remote>,
        system: SystemType,
        config: &Config,
        previous: Option<&SystemMetrics>,
        extended: bool,
        timeout: Duration,
    ) -> Result<SystemMetrics> {
        let disk_counts_network = config.get_monitoring().disk_counts_network;
        let Some(ssh) = remote else {
            return Ok(collect_metrics(
                config,
                &mut self.prev_cpu,
                extended,
                previous,
                &mut self.native,
                previous.is_none(),
                disk_counts_network,
            )
            .await?);
        };
        let mut readings = ScriptExecution::default();
        if extended {
            match ssh.read(system, true, timeout).await {
                Ok(data) => readings.record(&ShellFunc::StatusExt, true, &data),
                Err(e) => tracing::warn!(server=%config.get_server_name(), "extended metrics: {e}"),
            }
        }
        let data = ssh.read(system, false, timeout).await?;
        readings.record(&ShellFunc::Status, true, &data);
        let mut raw = HashMap::new();
        for (key, value) in readings.segments {
            raw.entry(key).or_insert(value);
        }
        let status = sbm_parser::parse_status(system, &raw);
        ensure!(
            status.mem.is_some() || !status.cpu.is_empty(),
            "no recognizable CPU or memory sample"
        );
        let prev = self.prev_cpu.take();
        self.prev_cpu = summary_core(&status.cpu).cloned();
        Ok(adapt_status(
            system,
            status,
            config,
            prev.as_ref(),
            previous,
            readings.extended_succeeded,
            disk_counts_network,
        ))
    }
}
