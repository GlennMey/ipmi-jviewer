# IPMI JViewer VNC Container

> **Authorized-use only:** This project is intended for equipment you own or administer. Update the BMC password on the IPMI itself and use a strong VNC password before exposing the container over VPN.

This project builds an Ubuntu-based container that:

- starts a headless X11 session with **Xvfb**
- runs a full **XFCE4** desktop environment for easy debugging
- includes **Firefox** browser to access the BMC web UI directly
- includes **OpenWebStart 1.13.0** as a modern JNLP launcher (replacement for Java Web Start)
- provides **noVNC** (port 6080) for browser-based VNC access — no VNC client needed
- authenticates to an **AMI MegaRAC / iKVM** IPMI endpoint over HTTP
- fetches a **fresh protected** `jviewer.jnlp`
- launches **JViewer** via **OpenWebStart (`javaws`)** first, then falls back to direct `java` execution if needed
- exposes the desktop through **x11vnc** on port **5900**

## Files

- `Dockerfile` – Eclipse Temurin 8 / Ubuntu Jammy image with XFCE4, Firefox, OpenWebStart, noVNC
- `entrypoint.sh` – all startup logic (Xvfb, XFCE4, OpenWebStart config, IPMI login, JNLP retrieval, Java launch, VNC)
- `launch-jviewer.sh` – interactive JViewer launcher (available as desktop shortcut)
- `docker-compose.yml` – convenient runtime definition
- `README.md` – usage and troubleshooting

## Quick start

### 1) Build

```bash
docker build -t ipmi-jviewer .
```

### 2) Run with `docker run`

```bash
docker run -d \
  --name ipmi-jviewer \
  -p 5900:5900 \
  -p 6080:6080 \
  -e IPMI_HOST=192.168.10.86 \
  -e IPMI_USER=admin \
  -e IPMI_PASS='change-me' \
  -e VNC_PASSWORD='abc12345' \
  ipmi-jviewer
```

### 3) Or run with Compose

```bash
export IPMI_HOST=192.168.10.86
export IPMI_USER=admin
export IPMI_PASS='change-me'
export VNC_PASSWORD='abc12345'

docker compose up -d --build
```

### 4) Connect to the desktop

**Option A — Browser (noVNC, no client needed):**

```text
http://<docker-host-ip>:6080/vnc.html
```

**Option B — VNC client:**

```text
<docker-host-ip>:5900
```

Use the VNC password you supplied in `VNC_PASSWORD`.

### 5) Launch JViewer

By default the container starts in **interactive desktop mode** — connect via noVNC or VNC and use the desktop shortcuts:

- **Launch JViewer** — logs into the BMC, downloads the JNLP, and launches JViewer via OpenWebStart
- **BMC Web UI** — opens Firefox to `http://<IPMI_HOST>`
- **OpenWebStart Settings** — opens the OWS JVM/security/cache configuration panel
- **Terminal** — opens xfce4-terminal

Alternatively, set `AUTO_LAUNCH=1` to automatically launch JViewer on container start.

## Important VNC password note

Classic VNC authentication effectively uses only the **first 8 characters** of the password. This project truncates longer `VNC_PASSWORD` values to the first 8 characters on purpose and logs a warning so the behavior is deterministic.

For best results, use:

- exactly **8 ASCII characters**
- letters/numbers only while testing
- example: `abc12345`

## How it works

1. `entrypoint.sh` starts **Xvfb** on display `:1`.
2. It configures **OpenWebStart** with system-level locked properties:
   - IPMI host whitelisted (all ports/protocols) so JAR downloads are not blocked
   - Security set to `nosecurity` and `ALLOW_UNSIGNED` for legacy unsigned AMI JARs
   - JVM Manager configured to find the container's Java 8 (Temurin) at `/opt/java/openjdk`
   - JVM version range set to `1.7+` to match the JNLP's `<j2se version="1.7+"/>` requirement
   - Auto-updates disabled (container environment)
3. It starts a **dbus session** and the **XFCE4 desktop environment**.
4. It creates **desktop shortcuts** for JViewer, BMC Web UI (Firefox), OWS Settings, and Terminal.
5. It starts **noVNC** (websockify) on port 6080 for browser-based access.
6. When JViewer is launched (via shortcut or `AUTO_LAUNCH=1`), it POSTs credentials to:

   ```text
   http://<IPMI_HOST>/rpc/WEBSES/create.asp
   ```

7. It extracts `SESSION_COOKIE` (plus `BMC_IP_ADDR` / `CSRFTOKEN` when present).
8. It writes a curl-compatible cookie jar and downloads:

   ```text
   http://<IPMI_HOST>/Java/jviewer.jnlp
   ```

9. It tries **Strategy A** — OpenWebStart:

   ```bash
   javaws -nosecurity /work/runtime/jviewer.jnlp
   ```

10. If `javaws` does not leave a live Java/JViewer process after `JVIEWER_LAUNCH_TIMEOUT` seconds, it switches to **Strategy B**:
    - parse the JNLP
    - download the required JARs
    - extract Linux native libraries
    - discover `Main-Class` from the JAR manifest if needed
    - launch `java` directly with `-Djava.library.path=...`

11. Finally, it starts **x11vnc** and keeps the container alive.

## Environment variables

| Variable | Default | Meaning |
|---|---|---|
| `IPMI_HOST` | `192.168.10.86` | IPMI endpoint on the LAN |
| `IPMI_USER` | `admin` | IPMI username |
| `IPMI_PASS` | `admin` | IPMI password |
| `VNC_PASSWORD` | `ChangeMe8` | VNC password (only first 8 chars are used) |
| `VNC_DISABLE_AUTH` | `0` | Set to `1` to disable VNC password |
| `XVFB_WHD` | `1280x1024x24` | Xvfb geometry/depth |
| `KVM_PORT` | `555` | IPMI KVM port |
| `JVIEWER_LAUNCH_TIMEOUT` | `30` | Seconds to wait before falling back from `javaws` |
| `AUTO_LAUNCH` | `0` | Set to `1` to auto-launch JViewer on startup |
| `NOVNC_PORT` | `6080` | noVNC websocket port |

## OpenWebStart configuration

OpenWebStart is configured at **two levels** to prevent settings from being overwritten:

### System level (locked, cannot be changed by the user)

Location: `/etc/.java/deployment/deployment.config` → `/etc/.java/deployment/deployment.properties`

Key properties:

- `deployment.security.whitelist` — whitelists `http://<IPMI_HOST>:*` and `https://<IPMI_HOST>:*`
- `deployment.nosecurity=true` — disables security manager for unsigned legacy JARs
- `deployment.manifest.attributes.check=NONE` — skips manifest attribute validation
- `ows.jvm.manager.customSearchLocation` — points to `/opt/java/openjdk` (container Temurin 8)
- `ows.jvm.manager.versionRange=1.7+` — matches the JNLP's `<j2se version="1.7+"/>` requirement
- `ows.jvm.manager.updateStrategy=NO_REMOTE` — no JVM downloads, use local only

### User level (belt-and-suspenders)

Location: `/root/.config/icedtea-web/deployment.properties`

Same values as above without `.locked` — ensures compatibility if the system config path changes.

### Debugging OWS from the desktop

Use the **OpenWebStart Settings** desktop shortcut (runs `itw-settings`) to inspect JVM Manager, security, cache, proxy, and logging configuration interactively.

## Troubleshooting

### View logs

```bash
docker logs ipmi-jviewer
```

Runtime logs are also written inside the container under:

```text
/work/runtime/
```

Useful files include:

- `/work/runtime/login.json` — raw IPMI login response
- `/work/runtime/jviewer.jnlp` — downloaded JNLP descriptor
- `/work/runtime/javaws.log` — OpenWebStart javaws output
- `/work/runtime/manual.log` — direct Java fallback output
- `/tmp/x11vnc.log` — VNC server log
- `/tmp/xvfb.log` — Xvfb log
- `/tmp/xfce4.log` — XFCE4 desktop log
- `/tmp/novnc.log` — noVNC/websockify log
- `/root/.config/icedtea-web/log/` — OpenWebStart stage logs

### Enter the container for debugging

```bash
docker exec -it ipmi-jviewer bash
```

### Check OpenWebStart configuration

```bash
docker exec ipmi-jviewer cat /etc/.java/deployment/deployment.properties
docker exec ipmi-jviewer cat /root/.config/icedtea-web/deployment.properties
```

### Check the effective VNC password behavior

```bash
docker exec -it ipmi-jviewer printenv VNC_PASSWORD
```

If you set more than 8 characters, only the first 8 are used by classic VNC auth.

### Common issues

#### 1) Login fails

- verify `IPMI_HOST`, `IPMI_USER`, and `IPMI_PASS`
- confirm the Docker host can reach the IPMI over the LAN
- inspect `/work/runtime/login.json` for the returned payload

#### 2) JNLP download fails

- confirm the login response returned a valid `SESSION_COOKIE`
- check whether the BMC also expects `BMC_IP_ADDR` or `CSRFTOKEN`
- inspect `/work/runtime/cookies.txt` and `/work/runtime/jviewer.jnlp`

#### 3) `Server URL not in whitelist` error

The OpenWebStart whitelist must include the IPMI host. The entrypoint auto-configures this based on `IPMI_HOST`. Verify with:

```bash
docker exec ipmi-jviewer grep whitelist /etc/.java/deployment/deployment.properties
```

If you need to add more hosts, edit the system-level config inside the container.

#### 4) `No suitable JVM was found`

OpenWebStart needs to find a local JVM matching the JNLP version requirement (`1.7+`). The container symlinks Temurin 8 into `/usr/lib/jvm/temurin-8` and registers `/opt/java/openjdk` as a custom search location. Verify with:

```bash
docker exec ipmi-jviewer ls -la /usr/lib/jvm/
docker exec ipmi-jviewer grep customSearch /etc/.java/deployment/deployment.properties
```

#### 5) OpenWebStart security prompts

The system-level config locks `deployment.nosecurity=true` and whitelists the IPMI host. If prompts still appear, check the OWS stage logs:

```bash
docker exec ipmi-jviewer cat /root/.config/icedtea-web/log/*.log | tail -50
```

#### 6) Manual fallback fails with native library errors

- inspect `/work/runtime/native/` for extracted `.so` files
- inspect `/work/runtime/launch.json` for the resolved JAR list and `main_class`

#### 7) VNC connects but says password is wrong

- set `VNC_PASSWORD` to exactly 8 simple ASCII characters, e.g. `abc12345`
- recreate the container completely (`docker rm -f ...` then `docker run ...`)
- inspect `/tmp/x11vnc.log`

## Security considerations

- **Do not leave the IPMI at default credentials.** Change them on the BMC itself.
- **Use a strong 8-character VNC password** and expose it only through VPN/SSH tunneling.
- **Prefer VPN-only exposure.** Avoid publishing ports `5900` and `6080` directly to the internet.
- The IPMI login and JNLP retrieval are performed over plain HTTP because many legacy IPMI implementations still use that path on the management LAN.
- The JNLP contains **ephemeral session values** (for example `-kvmtoken` and `-webcookie`), so the container always performs a fresh login before each launch.
- OpenWebStart security is **explicitly disabled** (`nosecurity=true`) because AMI BMC JARs are unsigned legacy code. This is safe within a containerized environment on a trusted management LAN.
