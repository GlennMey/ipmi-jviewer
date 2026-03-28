#!/usr/bin/env bash
set -Eeuo pipefail

# Source functions and variables from entrypoint.sh
# (the BASH_SOURCE guard prevents main() from running)
source /usr/local/bin/entrypoint.sh

echo ""
echo "==========================================="
echo "  JViewer Launcher"
echo "==========================================="
echo "  IPMI Host: ${IPMI_HOST}"
echo "  IPMI User: ${IPMI_USER}"
echo "  KVM Port:  ${KVM_PORT}"
echo "==========================================="
echo ""

login_ipmi_with_retry
download_jnlp

launched=0

echo "Launching JViewer with OpenWebStart..."
if launch_with_javaws; then
  launched=1
else
  echo "OpenWebStart failed, trying direct Java launch..."
  if launch_manually; then
    launched=1
  fi
fi

if [[ ${launched} -eq 1 ]]; then
  echo ""
  echo "JViewer launched. Tailing log (Ctrl+C to stop)..."
  echo ""
  if [[ -f "${MANUAL_LOG}" && -s "${MANUAL_LOG}" ]]; then
    tail -f "${MANUAL_LOG}" || true
  elif [[ -f "${JAVAWS_LOG}" && -s "${JAVAWS_LOG}" ]]; then
    tail -f "${JAVAWS_LOG}" || true
  else
    echo "Waiting for JViewer... (press Ctrl+C to close this window)"
    while pgrep -af 'JViewer|com\.ami' >/dev/null 2>&1; do sleep 5; done
    echo "JViewer process exited."
  fi
else
  echo ""
  echo "All launch methods failed."
  echo "Check logs in /work/runtime/ for details."
  echo ""
  echo "Log files:"
  ls -la /work/runtime/*.log 2>/dev/null || echo "  (no log files found)"
  echo ""
  echo "Useful debug commands:"
  echo "  cat /work/runtime/jviewer.jnlp"
  echo "  cat /work/runtime/manual.log"
  echo "  ls -la /work/runtime/jars/"
  echo "  java -version"
fi

echo ""
echo "Press Enter to close this window..."
read -r || true
