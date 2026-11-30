# Server Health Check (`server-health-check.sh`)

Automated Bash health-monitoring script for Linux servers (`DEVOPS-011`). It validates host identity, uptime, CPU load, memory usage, disk utilization, systemd service status, and HTTP endpoint reachability, returning structured status labels and standard monitoring exit codes.

## Repository Layout

```text
scripts/
└── bash/
    └── server-health-check.sh       # Main health check script
tests/
└── bash/
    └── test-server-health-check.sh  # Automated non-destructive test suite
```

## Prerequisites

- **OS:** Linux with `/proc/loadavg`, `/proc/meminfo`, and `df`
- **Tools:** `bash` (4.0+), `awk`, `bc`, `curl`, `systemctl` (optional; degrades gracefully to `[WARNING]` if absent)
- **Permissions:** Read access to `/proc` and standard network egress for `TEST_URL` (no `root` required for normal health checks)

## Usage

Make the script executable and run it with default settings or CLI overrides:

```bash
chmod +x scripts/bash/server-health-check.sh

# Run with defaults (checks nginx and https://example.com)
./scripts/bash/server-health-check.sh

# Run with custom service and endpoint
./scripts/bash/server-health-check.sh --service sshd --url http://localhost:8080

# Display CLI options
./scripts/bash/server-health-check.sh --help
```

### Configuration Options

All thresholds and targets can be set via **CLI flags** or **environment variables** (CLI flags take precedence):

| CLI Flag                       | Environment Variable         | Default               | Description                                         |
| :----------------------------- | :--------------------------- | :-------------------- | :-------------------------------------------------- |
| `--service NAME`               | `SERVICE_NAME`               | `nginx`               | Systemd service validated via `systemctl is-active` |
| `--url URL`                    | `TEST_URL`                   | `https://example.com` | HTTP/HTTPS endpoint checked via `curl`              |
| `--timeout SECONDS`            | `CURL_TIMEOUT`               | `5`                   | Connection and max transfer timeout for `curl`      |
| `--cpu-pass-threshold N`       | `CPU_LOAD_PASS_THRESHOLD`    | `0.7`                 | CPU load-per-core threshold for `[PASS]`            |
| `--cpu-warning-threshold N`    | `CPU_LOAD_WARNING_THRESHOLD` | `1.0`                 | CPU load-per-core threshold for `[WARNING]`         |
| `--memory-pass-threshold N`    | `MEMORY_PASS_THRESHOLD`      | `80`                  | Used memory % threshold for `[PASS]`                |
| `--memory-warning-threshold N` | `MEMORY_WARNING_THRESHOLD`   | `90`                  | Used memory % threshold for `[WARNING]`             |
| `--disk-threshold N`           | —                            | `80`                  | Sets both disk pass and warning thresholds to `N`%  |
| `--disk-pass-threshold N`      | `DISK_PASS_THRESHOLD`        | `80`                  | Disk usage % threshold for `[PASS]`                 |
| `--disk-warning-threshold N`   | `DISK_WARNING_THRESHOLD`     | `90`                  | Disk usage % threshold for `[WARNING]`              |
| `-h`, `--help`                 | —                            | —                     | Prints usage information and exits `0`              |

## Output & Exit Codes

Each check prints a status tag (`[PASS]`, `[WARNING]`, `[CRITICAL]`, or `[FAIL]`), followed by a final overall summary line. The highest severity across all checks determines the exit code:

| Exit Code | Overall Status | Trigger Condition                                                                   |
| :-------: | :------------- | :---------------------------------------------------------------------------------- |
|    `0`    | `HEALTHY`      | Every check returned `[PASS]`                                                       |
|    `1`    | `WARNING`      | At least one check returned `[WARNING]`, and none returned `[CRITICAL]` or `[FAIL]` |
|    `2`    | `CRITICAL`     | At least one check returned `[CRITICAL]` or `[FAIL]`                                |

_(Note: Invalid CLI flags or non-numeric threshold inputs exit immediately with code `1` and an error message on `stderr`.)_

### Example Output

```text
============ DevOps Server Health Check ========
Hostname: devops-boye - [PASS]
Uptime: up 1 hour, 34 minutes - [PASS]
CPU Load: 0.00 - [PASS]
Memory Usage: 344716/984544 (35.00%) - [PASS]
Disk Usage: /dev/vda1 10% - [PASS]
Service (nginx): active - [PASS]
Network (http://localhost): HTTP 200 - [PASS]
Overall Status: HEALTHY
```

## Automated Validation & Testing

Run the automated test suite with a single command:

```bash
chmod +x tests/bash/test-server-health-check.sh
./tests/bash/test-server-health-check.sh
```

If outbound HTTPS (`443`) is restricted in your environment, override `HEALTHY_URL` with a reachable local endpoint:

```bash
HEALTHY_URL="http://localhost" ./tests/bash/test-server-health-check.sh
```

### What the Test Suite Verifies

- **Static & CLI validation:** `bash -n` syntax check, `--help` output, unknown flag rejection, and non-numeric threshold rejection (`--disk-threshold abc`).
- **Severity & exit codes:** Healthy run (`0`), deterministic warning override (`1`), deterministic critical threshold breach (`2`), and mixed-result dominance (`CRITICAL` / `2` overrides `WARNING`).
- **Service & network checks:** Invalid/nonexistent service detection, stopped `nginx` detection (with `trap` cleanup to restart `nginx` on exit), reachable HTTP endpoint (`200`), and unreachable endpoint (`http://localhost:9999`).

## Troubleshooting

- **`Network (<url>): connection failed (curl exit 6 / 7 / 28)`**
  - Exit `6`: DNS resolution failed for the host in `TEST_URL`.
  - Exit `7`: Connection refused (service not listening on target port).
  - Exit `28`: Request exceeded `--timeout` (default `5s`); verify outbound firewall/proxy rules or increase `--timeout`.
- **`Service (<name>): invalid or unknown service` or `inactive`**
  - Verify the unit exists and check its status directly: `systemctl status <name>`.
- **`bc: command not found`**
  - Install `bc` (`sudo apt-get install -y bc` on Debian/Ubuntu or `sudo dnf install -y bc` on RHEL/Fedora), which is required for floating-point threshold comparisons.
- **Arithmetic syntax error on decimal thresholds**
  - Ensure threshold comparisons use `bc -l` rather than Bash integer `(( ... ))` blocks when passing fractional values (e.g., `0.5` or `99.9`).

## Scheduling with Cron (Optional)

To run the health check every 5 minutes and log failures:

```cron
*/5 * * * * /path/to/scripts/bash/server-health-check.sh --service nginx --url http://localhost >> /var/log/server-health-check.log 2>&1
```
