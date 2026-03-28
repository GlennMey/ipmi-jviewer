#!/usr/bin/env bash
set -Eeuo pipefail

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >&2
}

die() {
  log "ERROR: $*"
  exit 1
}

export DISPLAY="${DISPLAY:-:1}"
export XVFB_WHD="${XVFB_WHD:-1280x1024x24}"
export VNC_PORT="${VNC_PORT:-5900}"
export VNC_PASSWORD="${VNC_PASSWORD:-ChangeMe8}"
export VNC_DISABLE_AUTH="${VNC_DISABLE_AUTH:-1}"
export KVM_PORT="${KVM_PORT:-7578}"
export IPMI_HOST="${IPMI_HOST:-192.168.10.86}"
export IPMI_USER="${IPMI_USER:-admin}"
export IPMI_PASS="${IPMI_PASS:-admin}"
export JVIEWER_LAUNCH_TIMEOUT="${JVIEWER_LAUNCH_TIMEOUT:-30}"
export AUTO_LAUNCH="${AUTO_LAUNCH:-0}"
export NOVNC_PORT="${NOVNC_PORT:-6080}"
export OWS_HOME="${OWS_HOME:-/opt/OpenWebStart}"

WORKDIR="/work"
RUNTIME_DIR="${WORKDIR}/runtime"
COOKIE_JAR="${RUNTIME_DIR}/cookies.txt"
LOGIN_JSON="${RUNTIME_DIR}/login.json"
JNLP_FILE="${RUNTIME_DIR}/jviewer.jnlp"
JAVAWS_LOG="${RUNTIME_DIR}/javaws.log"
MANUAL_LOG="${RUNTIME_DIR}/manual.log"
NATIVE_DIR="${RUNTIME_DIR}/native"
JAR_DIR="${RUNTIME_DIR}/jars"
OWS_CONFIG_DIR="/root/.config/icedtea-web"
mkdir -p "${RUNTIME_DIR}" "${JAR_DIR}" "${NATIVE_DIR}" "${OWS_CONFIG_DIR}"

cleanup() {
  set +e
  log "Shutting down..."
  pkill -TERM -P $$ || true
  pkill -TERM Xvfb || true
  pkill -TERM x11vnc || true
  pkill -TERM openbox || true
  pkill -TERM -f 'xfce4|xfdesktop|xfwm4|xfce4-panel|startxfce4' || true
  pkill -TERM -f 'javaws|JViewer|com.ami' || true
  pkill -TERM -f 'websockify' || true
  sleep 1
  pkill -KILL Xvfb || true
  pkill -KILL x11vnc || true
  pkill -KILL openbox || true
  pkill -KILL -f 'xfce4|xfdesktop|xfwm4|xfce4-panel|startxfce4' || true
  pkill -KILL -f 'javaws|JViewer|com.ami' || true
  pkill -KILL -f 'websockify' || true
}

configure_ows() {
  log "Configuring OpenWebStart deployment.properties"
  local ows_cfg="${OWS_CONFIG_DIR}/deployment.properties"

  # Detect the installed JVM path (eclipse-temurin)
  local java_bin
  java_bin="$(readlink -f "$(command -v java)")"
  local java_home
  java_home="$(dirname "$(dirname "${java_bin}")")"
  log "Detected JAVA_HOME: ${java_home}"

  # --- System-level config (cannot be overwritten by OWS) ---
  local sys_cfg_dir="/etc/.java/deployment"
  mkdir -p "${sys_cfg_dir}"

  # Point OWS to system-level properties (mandatory = fail if missing)
  cat >"${sys_cfg_dir}/deployment.config" <<EOF
deployment.system.config=file\:${sys_cfg_dir}/deployment.properties
deployment.system.config.mandatory=true
EOF

  # Write system-level properties with .locked to prevent user override
  cat >"${sys_cfg_dir}/deployment.properties" <<EOF
# === Security: permissive for legacy AMI BMC JARs ===
deployment.security.level=ALLOW_UNSIGNED
deployment.security.level.locked

deployment.nosecurity=true
deployment.nosecurity.locked

deployment.manifest.attributes.check=NONE
deployment.manifest.attributes.check.locked

deployment.security.askgrantdialog.show=false
deployment.security.askgrantdialog.show.locked

# === Whitelist the IPMI host (all protocols and ports) ===
deployment.security.whitelist=http://${IPMI_HOST}:*, https://${IPMI_HOST}:*
deployment.security.whitelist.locked

deployment.https.noenforce=true
deployment.https.noenforce.locked

# === Console and logging ===
deployment.console.startup.mode=SHOW
deployment.log=true
deployment.log.file=true

# === JVM: use the locally installed JVM, don't download ===
ows.jvm.manager.searchLocalAtStartup=true
ows.jvm.manager.updateStrategy=NO_REMOTE
ows.jvm.manager.vendor=*
ows.jvm.manager.customSearchLocation=${java_home}
ows.jvm.manager.excludeDefaultSearchLocation=false
ows.jvm.manager.versionRange=1.7+

# === Cache ===
deployment.cache.max.size=-1

# === No OWS auto-update in container ===
ows.update.activated=false
EOF

  # --- Also write user-level config (belt and suspenders) ---
  # OWS loads user config AFTER system config, but locked props take precedence
  cat >"${ows_cfg}" <<EOF
deployment.security.level=ALLOW_UNSIGNED
deployment.nosecurity=true
deployment.manifest.attributes.check=NONE
deployment.security.askgrantdialog.show=false
deployment.security.whitelist=http://${IPMI_HOST}:*, https://${IPMI_HOST}:*
deployment.https.noenforce=true
deployment.console.startup.mode=SHOW
deployment.log=true
deployment.log.file=true
ows.jvm.manager.searchLocalAtStartup=true
ows.jvm.manager.updateStrategy=NO_REMOTE
ows.jvm.manager.vendor=*
ows.jvm.manager.customSearchLocation=${java_home}
ows.jvm.manager.excludeDefaultSearchLocation=false
ows.jvm.manager.versionRange=1.7+
deployment.cache.max.size=-1
ows.update.activated=false
EOF

  log "OpenWebStart system config written to ${sys_cfg_dir}/deployment.properties"
  log "OpenWebStart user config written to ${ows_cfg}"

  # Ensure OWS cache dir exists
  local ows_cache="/root/.cache/icedtea-web"
  mkdir -p "${ows_cache}"
}

normalize_vnc_password() {
  local raw="$1"
  local cleaned normalized

  cleaned="${raw//$'\r'/}"
  cleaned="${cleaned//$'\n'/}"
  normalized="$cleaned"

  if [[ "$raw" != "$cleaned" ]]; then
    log "WARNING: VNC_PASSWORD contained CR/LF characters. They were removed."
  fi

  if [[ -z "$normalized" ]]; then
    die "VNC_PASSWORD is empty after normalization"
  fi

  if [[ ${#normalized} -gt 8 ]]; then
    log "WARNING: classic VNC auth only uses the first 8 characters of VNC_PASSWORD; truncating for deterministic behavior."
    normalized="${normalized:0:8}"
  fi

  if [[ ${#normalized} -lt 6 ]]; then
    log "WARNING: VNC_PASSWORD is shorter than 6 characters. Many VNC clients/servers expect at least 6."
  fi

  printf '%s' "$normalized"
}

log_vnc_password_summary() {
  local p="$1"
  local n first last
  n=${#p}

  if [[ $n -eq 1 ]]; then
    first="$p"
    last="$p"
  else
    first="${p:0:1}"
    last="${p: -1}"
  fi

  log "Effective VNC password prepared (length=${n}, first='${first}', last='${last}')."
}

configure_xfce() {
  log "Configuring XFCE4 desktop"
  local xfconf_dir="/root/.config/xfce4/xfconf/xfce-perchannel-xml"
  mkdir -p "${xfconf_dir}"

  # Disable compositing (no GPU in container)
  cat > "${xfconf_dir}/xfwm4.xml" <<'XFWM4'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfwm4" version="1.0">
  <property name="general" type="empty">
    <property name="use_compositing" type="bool" value="false"/>
  </property>
</channel>
XFWM4

  # Disable power management / screen blanking
  cat > "${xfconf_dir}/xfce4-power-manager.xml" <<'POWER'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfce4-power-manager" version="1.0">
  <property name="xfce4-power-manager" type="empty">
    <property name="dpms-enabled" type="bool" value="false"/>
    <property name="blank-on-ac" type="int" value="0"/>
  </property>
</channel>
POWER

  # Disable screensaver
  cat > "${xfconf_dir}/xfce4-screensaver.xml" <<'SCREENSAVER'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfce4-screensaver" version="1.0">
  <property name="saver" type="empty">
    <property name="enabled" type="bool" value="false"/>
  </property>
  <property name="lock" type="empty">
    <property name="enabled" type="bool" value="false"/>
  </property>
</channel>
SCREENSAVER
}

create_desktop_shortcuts() {
  log "Creating desktop shortcuts"
  local desktop_dir="/root/Desktop"
  mkdir -p "${desktop_dir}"

  cat > "${desktop_dir}/launch-jviewer.desktop" <<DEOF
[Desktop Entry]
Version=1.0
Type=Application
Name=Launch JViewer
Comment=Login to IPMI and launch JViewer KVM console
Exec=xfce4-terminal --title="JViewer Launcher" -e "/usr/local/bin/launch-jviewer.sh"
Icon=utilities-terminal
Terminal=false
Categories=System;
StartupNotify=true
DEOF
  chmod +x "${desktop_dir}/launch-jviewer.desktop"

  cat > "${desktop_dir}/bmc-web-ui.desktop" <<DEOF
[Desktop Entry]
Version=1.0
Type=Application
Name=BMC Web UI (${IPMI_HOST})
Comment=Open Firefox to the BMC management interface
Exec=firefox http://${IPMI_HOST}
Icon=firefox
Terminal=false
Categories=Network;WebBrowser;
StartupNotify=true
DEOF
  chmod +x "${desktop_dir}/bmc-web-ui.desktop"

  cat > "${desktop_dir}/terminal.desktop" <<DEOF
[Desktop Entry]
Version=1.0
Type=Application
Name=Terminal
Comment=Open a terminal session
Exec=xfce4-terminal
Icon=utilities-terminal
Terminal=false
Categories=System;TerminalEmulator;
StartupNotify=true
DEOF
  chmod +x "${desktop_dir}/terminal.desktop"

  # OWS Settings shortcut for debugging
  if [[ -x "${OWS_HOME}/itw-settings" ]]; then
    cat > "${desktop_dir}/ows-settings.desktop" <<DEOF
[Desktop Entry]
Version=1.0
Type=Application
Name=OpenWebStart Settings
Comment=Configure OpenWebStart (JVM, security, cache, proxy)
Exec=${OWS_HOME}/itw-settings
Icon=preferences-system
Terminal=false
Categories=Settings;
StartupNotify=true
DEOF
    chmod +x "${desktop_dir}/ows-settings.desktop"
  fi

  # Mark desktop files as trusted for XFCE
  for f in "${desktop_dir}"/*.desktop; do
    gio set "${f}" metadata::xfce-exe-checksum \
      "$(sha256sum "${f}" | cut -d' ' -f1)" 2>/dev/null || true
  done
}

start_novnc() {
  log "Starting noVNC on port ${NOVNC_PORT}"
  local novnc_dir="/usr/share/novnc"
  if [[ -d "${novnc_dir}" ]]; then
    websockify --web="${novnc_dir}" "${NOVNC_PORT}" "localhost:${VNC_PORT}" \
      >/tmp/novnc.log 2>&1 &
    log "noVNC available at http://localhost:${NOVNC_PORT}/vnc.html"
  else
    log "WARNING: noVNC not found at ${novnc_dir}; skipping"
  fi
}

start_x() {
  log "Starting Xvfb on ${DISPLAY} (${XVFB_WHD})"
  Xvfb "${DISPLAY}" -screen 0 "${XVFB_WHD}" -ac +extension RANDR >/tmp/xvfb.log 2>&1 &

  local display_num="${DISPLAY#:}"
  for _ in $(seq 1 40); do
    [[ -S "/tmp/.X11-unix/X${display_num}" ]] && break
    sleep 0.25
  done
  [[ -S "/tmp/.X11-unix/X${display_num}" ]] || die "Xvfb did not create /tmp/.X11-unix/X${display_num}"

  # Start dbus (required for XFCE4)
  log "Starting dbus session"
  eval "$(dbus-launch --sh-syntax)"
  export DBUS_SESSION_BUS_ADDRESS

  # Configure XFCE4 before starting
  configure_xfce

  # Start XFCE4 desktop environment
  log "Starting XFCE4 desktop environment"
  startxfce4 >/tmp/xfce4.log 2>&1 &
  sleep 3
}

set_vnc_password() {
  log "Configuring VNC password"
  local passfile="${RUNTIME_DIR}/vnc.pass"
  local effective_password
  effective_password="$(normalize_vnc_password "${VNC_PASSWORD}")"
  x11vnc -storepasswd "${effective_password}" "${passfile}" >/dev/null 2>&1 || die "x11vnc -storepasswd failed"
  [[ -s "${passfile}" ]] || die "VNC password file was not created: ${passfile}"
  log_vnc_password_summary "${effective_password}"
  echo "${passfile}"
}

login_ipmi() {
  log "Authenticating to http://${IPMI_HOST}/rpc/WEBSES/create.asp"
  curl --silent --show-error --fail \
    --request POST \
    --header 'Content-Type: application/x-www-form-urlencoded' \
    --data-urlencode "WEBVAR_USERNAME=${IPMI_USER}" \
    --data-urlencode "WEBVAR_PASSWORD=${IPMI_PASS}" \
    "http://${IPMI_HOST}/rpc/WEBSES/create.asp" \
    >"${LOGIN_JSON}" || die "Login request failed"

  python3 - "${LOGIN_JSON}" "${COOKIE_JAR}" "${IPMI_HOST}" <<'PY'
import json, pathlib, re, sys
login_file, cookie_jar, host = sys.argv[1:4]
raw = pathlib.Path(login_file).read_text(encoding='utf-8', errors='replace').strip()

def rx(name):
    m = re.search(rf"['\"]?{re.escape(name)}['\"]?\s*[:=]\s*['\"]([^'\"]+)['\"]", raw)
    return m.group(1) if m else ''

def rxi(name):
    m = re.search(rf"['\"]?{re.escape(name)}['\"]?\s*[:=]\s*([0-9]+)", raw)
    return int(m.group(1)) if m else None

data = None
try:
    data = json.loads(raw)
except Exception:
    try:
        data = json.loads(raw.replace("'", '"'))
    except Exception:
        data = None

status = None
session_cookie = ''
bmc_ip_addr = ''
csrf_token = ''

if isinstance(data, dict):
    status = data.get('HAPI_STATUS')
    ws = data.get('WEBVAR_JSONVAR_WEB_SESSION', {}).get('WEBVAR_STRUCTNAME_WEB_SESSION', [])
    if ws:
        row = ws[0] or {}
        session_cookie = row.get('SESSION_COOKIE', '') or session_cookie
        bmc_ip_addr = row.get('BMC_IP_ADDR', '') or bmc_ip_addr
        csrf_token = row.get('CSRFTOKEN', '') or csrf_token

if status is None:
    status = rxi('HAPI_STATUS')
if not session_cookie:
    session_cookie = rx('SESSION_COOKIE')
if not bmc_ip_addr:
    bmc_ip_addr = rx('BMC_IP_ADDR')
if not csrf_token:
    csrf_token = rx('CSRFTOKEN')

if status not in (None, 0):
    print(f"Login failed: HAPI_STATUS={status}", file=sys.stderr)
    sys.exit(10)
if not session_cookie:
    print("Login did not return SESSION_COOKIE", file=sys.stderr)
    sys.exit(11)

lines = ["# Netscape HTTP Cookie File"]
def add(name, value):
    if value:
        lines.append(f"{host}\tFALSE\t/\tFALSE\t0\t{name}\t{value}")
add('SessionCookie', session_cookie)
add('BMC_IP_ADDR', bmc_ip_addr)
add('CSRFTOKEN', csrf_token)
pathlib.Path(cookie_jar).write_text("\n".join(lines) + "\n", encoding='utf-8')

print(session_cookie)
PY
}

login_ipmi_with_retry() {
  local max_attempts=10
  local attempt=1
  local wait=15
  while [[ ${attempt} -le ${max_attempts} ]]; do
    log "Login attempt ${attempt}/${max_attempts}..."
    if login_ipmi >/tmp/session_cookie.out 2>&1; then
      log "Authenticated to IPMI; session cookie saved"
      return 0
    fi
    log "Login failed (attempt ${attempt}/${max_attempts}). BMC session pool may be full. Waiting ${wait}s..."
    sleep "${wait}"
    wait=$(( wait < 120 ? wait * 2 : 120 ))
    attempt=$(( attempt + 1 ))
  done
  log "ERROR: All ${max_attempts} login attempts failed. Sleeping 300s before exit to avoid hammering the BMC."
  sleep 300
  die "Could not authenticate to IPMI after ${max_attempts} attempts"
}

download_jnlp() {
  # Some AMI BMC firmware serves a fully-populated JNLP (with session args) only
  # when the JNLPSTR query parameter is present. Try that first, then fall back
  # to the bare path.
  local -a try_urls=(
    "http://${IPMI_HOST}/Java/jviewer.jnlp?JNLPSTR=JViewer"
    "http://${IPMI_HOST}/Java/jviewer.jnlp"
  )
  local ok=0
  for url in "${try_urls[@]}"; do
    log "Trying JNLP URL: ${url}"
    if curl --silent --show-error --fail --location \
        --cookie "${COOKIE_JAR}" \
        --header "Referer: http://${IPMI_HOST}/page/jviewer_launch.html?JNLPSTR=JViewer&JNLPNAME=/Java/jviewer.jnlp" \
        "${url}" >"${JNLP_FILE}" 2>/dev/null \
        && grep -qi '<jnlp' "${JNLP_FILE}"; then
      ok=1
      log "JNLP fetched from: ${url}"
      break
    fi
  done
  [[ ${ok} -eq 1 ]] || die "Could not download a valid JNLP descriptor from any URL"

  # AMI firmware bug: codebase can contain literal '(null)' when the BMC
  # cannot resolve its own hostname.  Replace it with the real IP.
  if grep -q '(null)' "${JNLP_FILE}"; then
    log "WARNING: JNLP codebase contains '(null)'; replacing with ${IPMI_HOST}"
    sed -i "s|(null)|${IPMI_HOST}|g" "${JNLP_FILE}"
  fi

  log "JNLP content:"
  cat "${JNLP_FILE}" >&2
}

launch_with_javaws() {
  : >"${JAVAWS_LOG}"
  log "Attempting Strategy A: OpenWebStart javaws"

  # Find the OWS javaws binary
  local javaws_bin=""
  if [[ -x "${OWS_HOME}/javaws" ]]; then
    javaws_bin="${OWS_HOME}/javaws"
  elif command -v javaws &>/dev/null; then
    javaws_bin="$(command -v javaws)"
  else
    log "WARNING: javaws not found — OpenWebStart may not be installed"
    return 1
  fi
  log "Using javaws: ${javaws_bin}"

  # Launch with OWS javaws (it handles security internally via deployment.properties)
  "${javaws_bin}" -nosecurity "${JNLP_FILE}" >"${JAVAWS_LOG}" 2>&1 &
  local javaws_pid=$!
  log "javaws started with PID ${javaws_pid}, waiting ${JVIEWER_LAUNCH_TIMEOUT}s..."
  sleep "${JVIEWER_LAUNCH_TIMEOUT}"

  if pgrep -af 'JViewer|JViewer-SOC|com\.ami' >/dev/null 2>&1; then
    log "Strategy A appears to have launched a JViewer process"
    return 0
  fi

  # javaws itself may still be running (e.g. showing an error dialog) — kill it
  # before falling back so it doesn't interfere with Strategy B
  kill "${javaws_pid}" 2>/dev/null || true
  pkill -TERM -f 'javaws' 2>/dev/null || true
  sleep 1
  pkill -KILL -f 'javaws' 2>/dev/null || true

  log "Strategy A did not produce a live JViewer process; falling back"
  return 1
}

launch_manually() {
  : >"${MANUAL_LOG}"
  log "Attempting Strategy B: manual JAR execution"
  python3 - "${JNLP_FILE}" "${COOKIE_JAR}" "${IPMI_HOST}" "${JAR_DIR}" "${NATIVE_DIR}" "${KVM_PORT}" >"${RUNTIME_DIR}/launch.json" <<'PY'
import json, pathlib, re, sys, urllib.parse, xml.etree.ElementTree as ET
jnlp_path, cookie_jar, host, jar_dir, native_dir, kvm_port = sys.argv[1:7]
jar_dir = pathlib.Path(jar_dir)
native_dir = pathlib.Path(native_dir)
jar_dir.mkdir(parents=True, exist_ok=True)
native_dir.mkdir(parents=True, exist_ok=True)

raw = pathlib.Path(jnlp_path).read_text(encoding='utf-8', errors='replace')
# AMI firmware injects an HTML error page inside <application-desc> when the
# BMC cannot resolve its external IP. This makes the XML truncated/unparseable.
# Strategy: extract everything we need via regex FIRST, then rebuild valid XML.

# Find where the HTML injection begins (if any)
html_m = re.search(r'<html[\s>]', raw)
pre_html = raw[:html_m.start()] if html_m else raw

# Extract <argument> elements only from the clean (pre-HTML) portion
pre_html_args = re.findall(r'<argument>(.*?)</argument>', pre_html, re.DOTALL)

# Rebuild a valid XML document: keep everything up to <application-desc>,
# inject a clean version of that element, then close </jnlp>.
app_m = re.search(r'<application-desc([^>]*)>', raw)
if app_m:
    before_app = raw[:app_m.start()]
    arg_xml = ''.join(f'<argument>{a}</argument>' for a in pre_html_args)
    clean_raw = before_app + app_m.group(0) + arg_xml + '</application-desc>\n</jnlp>'
else:
    clean_raw = pre_html.rstrip()
    if not clean_raw.endswith('</jnlp>'):
        clean_raw += '\n</jnlp>'

root = ET.fromstring(clean_raw)
codebase = root.attrib.get('codebase', f'http://{host}/Java')
# Guard against firmware bug where codebase is literally "http://(null):80/Java"
codebase = codebase.replace('(null)', host)

def local(tag):
    return tag.split('}', 1)[-1]

jar_hrefs = []
native_hrefs = []
main_class = None
arguments = []

for elem in root.iter():
    name = local(elem.tag)
    if name == 'jar':
        href = elem.attrib.get('href')
        if href:
            jar_hrefs.append(href)
    elif name == 'nativelib':
        href = elem.attrib.get('href')
        if href:
            native_hrefs.append(href)
    elif name == 'application-desc':
        if elem.attrib.get('main-class'):
            main_class = elem.attrib['main-class']
        for child in elem:
            if local(child.tag) == 'argument':
                arguments.append(child.text or '')

if not jar_hrefs:
    raise SystemExit('No <jar> entries found in JNLP')

chosen_native = None
for href in native_hrefs:
    low = href.lower()
    if 'linux' in low and ('x86_64' in low or 'amd64' in low):
        chosen_native = href
        break
if not chosen_native and native_hrefs:
    chosen_native = native_hrefs[0]

def absolutize(href):
    return urllib.parse.urljoin(codebase.rstrip('/') + '/', href)

# Ensure we have at least a host and auth argument.
# From JViewer.jar bytecode, the correct argument names are:
#   -hostname, -kvmport, -kvmtoken, -webcookie, -webport, -kvmsecure, -vmsecure
# The usage string is:
#   java -jar JViewer.jar <apptype> <ip> <KVM port> <token> <ssl kvm> <ssl vmedia>
#     <fdcount> <cdcount> <hdcount> <cdport> <fdport> <hdport> <privs> <lang> <token>
session_cookie = ''
try:
    for line in pathlib.Path(cookie_jar).read_text().splitlines():
        parts = line.split('\t')
        if len(parts) == 7 and parts[5] == 'SessionCookie':
            session_cookie = parts[6]
            break
except Exception:
    pass

if not arguments:
    print('WARNING: JNLP had no arguments; synthesising fallback set', file=sys.stderr)
    arguments = ['-apptype', 'JViewer']

has_host  = any(a in ('-hostname', '-H', '-host') for a in arguments)
has_kport = any(a in ('-kvmport', '-port') for a in arguments)
has_kauth = any(a in ('-kvmtoken', '-webcookie') for a in arguments)
has_wport = any(a == '-webport' for a in arguments)

if not has_host:
    print(f'WARNING: injecting -hostname {host}', file=sys.stderr)
    arguments += ['-hostname', host]
if not has_kport:
    print(f'WARNING: injecting -kvmport {kvm_port}', file=sys.stderr)
    arguments += ['-kvmport', kvm_port]
if not has_kauth and session_cookie:
    print('WARNING: injecting -kvmtoken / -webcookie', file=sys.stderr)
    arguments += ['-kvmtoken', session_cookie, '-webcookie', session_cookie]
if not has_wport:
    arguments += ['-webport', '80', '-kvmsecure', '0', '-vmsecure', '0']

print(f'Final JViewer args: {arguments}', file=sys.stderr)

payload = {
    'codebase': codebase,
    'jars': [absolutize(h) for h in jar_hrefs],
    'native': absolutize(chosen_native) if chosen_native else '',
    'main_class': main_class or '',
    'args': arguments,
    'cookie_jar': cookie_jar,
    'host': host,
    'jar_dir': str(jar_dir),
    'native_dir': str(native_dir),
}
print(json.dumps(payload))
PY

  python3 - "${RUNTIME_DIR}/launch.json" <<'PY'
import json, pathlib, subprocess, sys, zipfile
p = pathlib.Path(sys.argv[1])
plan = json.loads(p.read_text())
jar_dir = pathlib.Path(plan['jar_dir'])
native_dir = pathlib.Path(plan['native_dir'])
cookie_jar = plan['cookie_jar']
for url in plan['jars']:
    target = jar_dir / url.rsplit('/', 1)[-1]
    subprocess.run(['curl', '--silent', '--show-error', '--fail', '--location', '--cookie', cookie_jar, url, '-o', str(target)], check=True)
if plan.get('native'):
    native_target = jar_dir / plan['native'].rsplit('/', 1)[-1]
    subprocess.run(['curl', '--silent', '--show-error', '--fail', '--location', '--cookie', cookie_jar, plan['native'], '-o', str(native_target)], check=True)
    with zipfile.ZipFile(native_target) as zf:
        zf.extractall(native_dir)
if not plan.get('main_class'):
    main_jar = jar_dir / 'JViewer.jar'
    if not main_jar.exists():
        jars = sorted(jar_dir.glob('*.jar'))
        if not jars:
            raise SystemExit('No jars downloaded')
        main_jar = jars[0]
    with zipfile.ZipFile(main_jar) as zf:
        manifest = zf.read('META-INF/MANIFEST.MF').decode('utf-8', errors='replace')
    for line in manifest.splitlines():
        if line.lower().startswith('main-class:'):
            plan['main_class'] = line.split(':', 1)[1].strip()
            break
    if not plan.get('main_class'):
        raise SystemExit('Could not determine Main-Class from JAR manifest or JNLP')
    p.write_text(json.dumps(plan))
PY

  local main_class
  main_class="$(python3 - "${RUNTIME_DIR}/launch.json" <<'PY'
import json, pathlib, sys
plan = json.loads(pathlib.Path(sys.argv[1]).read_text())
print(plan['main_class'])
PY
  )"

  local cp
  cp="$(python3 - "${JAR_DIR}" <<'PY'
import pathlib, sys
d = pathlib.Path(sys.argv[1])
jars = sorted(str(p) for p in d.glob('*.jar') if p.name.lower() != 'linux_x86_64.jar')
print(':'.join(jars))
PY
  )"

  python3 - "${RUNTIME_DIR}/launch.json" <<'PY' >"${RUNTIME_DIR}/args.txt"
import json, pathlib, sys
plan = json.loads(pathlib.Path(sys.argv[1]).read_text())
for arg in plan['args']:
    print(arg)
PY

  mapfile -t jargs <"${RUNTIME_DIR}/args.txt"
  if [[ -z "${main_class}" ]]; then
    die "Manual launch could not resolve the JViewer main class"
  fi
  if [[ -z "${cp}" ]]; then
    die "Manual launch classpath is empty"
  fi

  log "Launching: java -Djava.library.path=${NATIVE_DIR} -cp <classpath> ${main_class} ${jargs[*]}"
  java -Djava.library.path="${NATIVE_DIR}" -cp "${cp}" "${main_class}" "${jargs[@]}" >"${MANUAL_LOG}" 2>&1 &
  sleep 5
  if pgrep -af 'JViewer|com\.ami' >/dev/null 2>&1; then
    log "Strategy B launched a Java process"
    return 0
  fi
  log "Strategy B did not create a detectable JViewer process"
  return 1
}

start_vnc() {
  local passfile="$1"
  log "Starting x11vnc on port ${VNC_PORT}"

  if [[ "${VNC_DISABLE_AUTH}" =~ ^(1|true|yes|TRUE|YES)$ ]]; then
    log "WARNING: VNC_DISABLE_AUTH is enabled. x11vnc will accept connections WITHOUT a password."
    exec x11vnc \
      -display "${DISPLAY}" \
      -rfbport "${VNC_PORT}" \
      -nopw \
      -forever \
      -shared \
      -noxdamage \
      -o /tmp/x11vnc.log
  else
    exec x11vnc \
      -display "${DISPLAY}" \
      -rfbport "${VNC_PORT}" \
      -rfbauth "${passfile}" \
      -forever \
      -shared \
      -noxdamage \
      -o /tmp/x11vnc.log
  fi
}

main() {
  cd "${WORKDIR}"
  configure_ows
  start_x
  create_desktop_shortcuts
  local passfile
  passfile="$(set_vnc_password)"
  start_novnc

  if [[ "${AUTO_LAUNCH}" =~ ^(1|true|yes|TRUE|YES)$ ]]; then
    log "AUTO_LAUNCH enabled — logging in and launching JViewer..."
    login_ipmi_with_retry
    download_jnlp
    if ! launch_with_javaws; then
      log "OpenWebStart javaws failed; trying direct Java fallback..."
      launch_manually || log "Direct Java launch also failed; inspect logs in ${RUNTIME_DIR}"
    fi
  else
    log "──────────────────────────────────────────────────"
    log " XFCE4 Desktop Ready"
    log "──────────────────────────────────────────────────"
    log "  VNC:   port ${VNC_PORT}"
    log "  noVNC: http://<host>:${NOVNC_PORT}/vnc.html"
    log "  BMC:   http://${IPMI_HOST}"
    log ""
    log "  Desktop shortcuts:"
    log "    - Launch JViewer  — IPMI login + JViewer"
    log "    - BMC Web UI      — Firefox to BMC"
    log "    - Terminal         — xfce4-terminal"
    log ""
    log "  Set AUTO_LAUNCH=1 to auto-launch JViewer on start"
    log "──────────────────────────────────────────────────"
  fi

  start_vnc "${passfile}"
}

# Only run main when executed directly (not when sourced)
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  trap cleanup EXIT INT TERM
  main "$@"
fi
