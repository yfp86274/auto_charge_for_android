#!/data/data/com.termux/files/usr/bin/bash
set -euo pipefail

BIN="$HOME/scripts/battery_guard.sh"
DIR="$HOME/battery_guard"
BOOT="$HOME/.termux/boot/01-battery_guard"
JOB_ID=2080

pkill -f "$BIN" && sleep 1 || true

if [[ ${1:-} == uninstall ]]; then
  timeout 15 termux-job-scheduler --cancel --job-id "$JOB_ID" >/dev/null || true
  rm -f "$BIN" "$BOOT"
  echo "已移除，設定與紀錄保留在 $DIR"
  exit 0
fi

for cmd in jq curl termux-battery-status; do
  command -v "$cmd" >/dev/null || { pkg install -y jq curl termux-api; break; }
done
timeout 15 termux-battery-status >/dev/null ||
  { echo "✗ 呼叫不到 Termux:API，請先安裝 Termux:API App 並打開一次" >&2; exit 1; }

mkdir -p "${BIN%/*}" "${BOOT%/*}" "$DIR"
install -m 755 "$(dirname "$0")/battery_guard.sh" "$BIN"

[[ -f $DIR/config ]] || cat >"$DIR/config" <<EOF
TASMOTA_IP=${TASMOTA_IP:-192.168.31.92}
LEVEL_ON=${LEVEL_ON:-20}
LEVEL_OFF=${LEVEL_OFF:-80}
INTERVAL=${INTERVAL:-60}
EOF

printf '#!%s/bin/sh\nexec %s\n' "$PREFIX" "$BIN" >"$BOOT"
chmod 755 "$BOOT"

timeout 15 termux-job-scheduler --job-id "$JOB_ID" --script "$BIN" --period-ms 900000 \
  --persisted true --network none --battery-not-low false >/dev/null

grep -qF "scripts:\$PATH" "$HOME/.bashrc" 2>/dev/null ||
  echo "export PATH=\$HOME/scripts:\$PATH" >>"$HOME/.bashrc"

nohup "$BIN" >/dev/null 2>&1 &
sleep 3
"$BIN" status
