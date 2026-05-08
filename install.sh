#!/data/data/com.termux/files/usr/bin/bash
# install.sh — battery_guard v2 一鍵安裝 (stateless + 雙層備援)
set -euo pipefail

TASMOTA_IP="${TASMOTA_IP:-192.168.31.92}"
LEVEL_ON="${LEVEL_ON:-20}"
LEVEL_OFF="${LEVEL_OFF:-80}"
SCRIPT_DIR="$HOME/scripts"
BOOT_DIR="$HOME/.termux/boot"
LOG_DIR="$HOME/battery_guard"

say()  { printf '\033[1;36m▸\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m✓\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m⚠\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m✗\033[0m %s\n' "$*" >&2; exit 1; }

[[ "$(uname -o 2>/dev/null)" == *Android* ]] || warn "未偵測到 Android"

# ---- 1. 依賴 ----
say "檢查依賴..."
need=()
command -v jq   >/dev/null || need+=(jq)
command -v curl >/dev/null || need+=(curl)
command -v termux-battery-status >/dev/null || need+=(termux-api)
if (( ${#need[@]} > 0 )); then
  pkg install -y "${need[@]}" || die "套件安裝失敗"
fi
ok "依賴齊全"

# ---- 2. 目錄 ----
mkdir -p "$SCRIPT_DIR" "$BOOT_DIR" "$LOG_DIR"

# ---- 3. 停舊進程 ----
if pgrep -f "battery_guard.sh" >/dev/null 2>&1; then
  pkill -f "battery_guard.sh" || true
  sleep 1
fi
termux-job-scheduler --cancel-all 2>/dev/null || true

# ---- 4. 寫主腳本 (v2: stateless) ----
say "寫入 battery_guard.sh (stateless)..."
cat > "$SCRIPT_DIR/battery_guard.sh" <<'GUARD_EOF'
#!/data/data/com.termux/files/usr/bin/bash
# battery_guard.sh v2 — Tasmota 為唯一真相來源,無 LAST_ACTION 變數
set -uo pipefail

TASMOTA_IP="${TASMOTA_IP:-192.168.31.92}"
LEVEL_ON="${LEVEL_ON:-20}"
LEVEL_OFF="${LEVEL_OFF:-80}"
INTERVAL="${INTERVAL:-60}"
LOG_DIR="${LOG_DIR:-$HOME/battery_guard}"
RETAIN_DAYS="${RETAIN_DAYS:-30}"
EVENT_LOG="$LOG_DIR/events.log"
mkdir -p "$LOG_DIR"

now()    { date '+%Y-%m-%d %H:%M:%S'; }
hb_log() { echo "$LOG_DIR/heartbeat-$(date +%Y-%m-%d).log"; }

log_event() {
  jq -cn --arg ts "$(now)" --arg a "$1" --arg s "$3" --arg d "$4" --argjson l "${2:-0}" \
    '{ts:$ts,action:$a,battery:$l,status:$s,detail:$d}' >> "$EVENT_LOG"
}
log_heartbeat() {
  jq -cn --arg ts "$(now)" --arg s "$2" --argjson l "$1" \
    '{ts:$ts,battery:$l,status:$s}' >> "$(hb_log)"
}
cleanup_heartbeats() {
  find "$LOG_DIR" -maxdepth 1 -name 'heartbeat-*.log' -mtime "+$RETAIN_DAYS" -delete 2>/dev/null
}
tasmota_cmd() {
  curl -s --max-time 5 --get --data-urlencode "cmnd=$1" "http://$TASMOTA_IP/cm" 2>/dev/null
}
parse_power() { echo "$1" | jq -r '.POWER // "UNKNOWN"' 2>/dev/null || echo "UNKNOWN"; }

# 一個 tick = 一次完整的「讀 → 比對 → 修正」週期,完全無狀態
tick() {
  local RAW LEVEL STATUS want actual arg resp new
  RAW=$(termux-battery-status 2>/dev/null)
  LEVEL=$(echo  "$RAW" | jq -r '.percentage // empty' 2>/dev/null)
  STATUS=$(echo "$RAW" | jq -r '.status // "UNKNOWN"'  2>/dev/null)

  if [[ -z "$LEVEL" ]]; then
    log_event "READ_FAIL" 0 "UNKNOWN" "battery read empty"
    return
  fi
  log_heartbeat "$LEVEL" "$STATUS"

  # 決定期望狀態,死區內不動
  if   (( LEVEL <= LEVEL_ON  )); then want="ON"
  elif (( LEVEL >= LEVEL_OFF )); then want="OFF"
  else return
  fi

  # 真實狀態 = Tasmota 當前回報
  actual=$(parse_power "$(tasmota_cmd Power)")
  if [[ "$actual" == "UNKNOWN" ]]; then
    log_event "TASMOTA_DOWN" "$LEVEL" "$STATUS" "cannot query state"
    return
  fi
  [[ "$actual" == "$want" ]] && return  # 已是期望狀態,不動

  # 真的需要切換
  [ "$want" = "ON" ] && arg="On" || arg="Off"
  resp=$(tasmota_cmd "Power $arg")
  new=$(parse_power "$resp")

  if [[ "$new" == "$want" ]]; then
    log_event "POWER_$want" "$LEVEL" "$STATUS" "from=$actual"
    termux-notification \
      --title "插座$([ "$want" = "ON" ] && echo 開啟 || echo 關閉)" \
      --content "電量 ${LEVEL}%" 2>/dev/null
  else
    log_event "POWER_${want}_FAIL" "$LEVEL" "$STATUS" "got=$new resp=${resp:-empty}"
  fi
}

# === 入口 ===
# 單發模式 (給 termux-job-scheduler 用)
if [[ "${1:-}" == "--tick" ]]; then
  tick
  exit 0
fi

# Daemon 模式
on_exit() { log_event "SHUTDOWN" 0 "EXIT" "signal received"; exit 0; }
trap on_exit SIGTERM SIGINT SIGHUP

log_event "STARTUP" 0 "INIT" "v2 ip=$TASMOTA_IP on<=$LEVEL_ON off>=$LEVEL_OFF interval=${INTERVAL}s"

LAST_CLEANUP_DAY=""
while true; do
  TODAY=$(date +%Y-%m-%d)
  if [[ "$TODAY" != "$LAST_CLEANUP_DAY" ]]; then
    cleanup_heartbeats
    LAST_CLEANUP_DAY="$TODAY"
  fi
  tick
  sleep "$INTERVAL"
done
GUARD_EOF

# ---- 5. 寫查詢工具 ----
say "寫入 blog.sh..."
cat > "$SCRIPT_DIR/blog.sh" <<'BLOG_EOF'
#!/data/data/com.termux/files/usr/bin/bash
LOG_DIR="${LOG_DIR:-$HOME/battery_guard}"
EVENT_LOG="$LOG_DIR/events.log"
fmt_event='"\(.ts) [\(.action | (. + "             ")[0:13])] battery=\(.battery)% status=\(.status) \(.detail)"'
fmt_hb='"\(.ts)  battery=\(.battery)%  status=\(.status)"'

case "${1:-events}" in
  events)  jq -r "$fmt_event" "$EVENT_LOG" 2>/dev/null ;;
  today)   grep "^{\"ts\":\"$(date +%Y-%m-%d)" "$EVENT_LOG" 2>/dev/null | jq -r "$fmt_event" ;;
  hb)      jq -r "$fmt_hb" "$LOG_DIR/heartbeat-$(date +%Y-%m-%d).log" 2>/dev/null ;;
  hb-date) jq -r "$fmt_hb" "$LOG_DIR/heartbeat-${2}.log" 2>/dev/null ;;
  tail)    tail -F "$EVENT_LOG" | jq -r --unbuffered "$fmt_event" ;;
  stats)
    today=$(date +%Y-%m-%d)
    on=$(  grep -c "\"ts\":\"$today.*\"action\":\"POWER_ON\""  "$EVENT_LOG" 2>/dev/null)
    off=$( grep -c "\"ts\":\"$today.*\"action\":\"POWER_OFF\"" "$EVENT_LOG" 2>/dev/null)
    fail=$(grep -c "\"ts\":\"$today.*FAIL"                    "$EVENT_LOG" 2>/dev/null)
    down=$(grep -c "\"ts\":\"$today.*TASMOTA_DOWN"            "$EVENT_LOG" 2>/dev/null)
    echo "今日 $today  開 $on / 關 $off / 失敗 $fail / 斷線 $down" ;;
  raw)     cat "$EVENT_LOG" ;;
  health)
    last_hb=$(tail -1 "$LOG_DIR/heartbeat-$(date +%Y-%m-%d).log" 2>/dev/null | jq -r '.ts // "無"')
    daemon_pid=$(pgrep -f "battery_guard.sh$" | head -1)
    job_count=$(termux-job-scheduler -p 2>/dev/null | grep -c 'Pending' || echo 0)
    echo "Daemon PID    : ${daemon_pid:-未在跑}"
    echo "最後心跳      : $last_hb"
    echo "JobScheduler  : $job_count 個任務排程中" ;;
  *)       echo "用法: blog.sh [events|today|hb|hb-date YMD|tail|stats|health|raw]" ;;
esac
BLOG_EOF

# ---- 6. 開機自啟 ----
say "寫入開機自啟..."
cat > "$BOOT_DIR/01-battery_guard" <<'BOOT_EOF'
#!/data/data/com.termux/files/usr/bin/bash
termux-wake-lock
exec "$HOME/scripts/battery_guard.sh"
BOOT_EOF

# ---- 7. 權限 + 語法 ----
chmod +x "$SCRIPT_DIR/battery_guard.sh" "$SCRIPT_DIR/blog.sh" "$BOOT_DIR/01-battery_guard"
bash -n "$SCRIPT_DIR/battery_guard.sh" || die "battery_guard.sh 語法錯誤"
bash -n "$SCRIPT_DIR/blog.sh"          || die "blog.sh 語法錯誤"
ok "腳本語法 OK"

# ---- 8. PATH ----
if ! grep -qF 'scripts:$PATH' "$HOME/.bashrc" 2>/dev/null; then
  echo 'export PATH=$HOME/scripts:$PATH' >> "$HOME/.bashrc"
fi

# ---- 9. Tasmota 連線測試 ----
if curl -sf --max-time 3 "http://$TASMOTA_IP/cm?cmnd=Power" >/dev/null 2>&1; then
  ok "Tasmota $TASMOTA_IP 連線正常"
else
  warn "Tasmota $TASMOTA_IP 暫時無法連線"
fi

# ---- 10. 啟動 daemon (60s 主迴圈) ----
say "啟動 daemon..."
termux-wake-lock 2>/dev/null || true
nohup "$SCRIPT_DIR/battery_guard.sh" >/dev/null 2>&1 &
PID=$!
sleep 1
kill -0 "$PID" 2>/dev/null || die "daemon 啟動失敗"
ok "daemon 已啟動 (PID $PID)"

# ---- 11. 註冊 termux-job-scheduler 備援 (15 分鐘) ----
say "註冊 Android JobScheduler 備援..."
cat > "$SCRIPT_DIR/battery_tick.sh" <<'TICK_EOF'
#!/data/data/com.termux/files/usr/bin/bash
exec "$HOME/scripts/battery_guard.sh" --tick
TICK_EOF
chmod +x "$SCRIPT_DIR/battery_tick.sh"

if termux-job-scheduler \
     --script "$SCRIPT_DIR/battery_tick.sh" \
     --period-ms 900000 \
     --persisted true 2>/dev/null
then
  ok "備援已註冊 (Android 每 15 分鐘喚醒一次)"
else
  warn "JobScheduler 註冊失敗 — 只剩 daemon 一層保護"
fi

# ---- 12. 立即跑一次 tick 驗證 ----
say "立即執行一次 tick 驗證..."
"$SCRIPT_DIR/battery_guard.sh" --tick
ok "tick 完成"

cat <<EOF

==========================================
  ✓ 安裝完成 (v2 stateless + 雙層備援)

  Tasmota IP : $TASMOTA_IP
  電量門檻   : <=$LEVEL_ON 開 / >=$LEVEL_OFF 關
  日誌位置   : $LOG_DIR/
  PID        : $PID

  健檢:
    blog.sh health     # 檢查 daemon / 心跳 / JobScheduler 三項

  常用:
    blog.sh today      # 今天事件
    blog.sh stats      # 今日統計
    blog.sh tail       # 即時跟監

  維護:
    改門檻或 IP → 編輯 $SCRIPT_DIR/battery_guard.sh 後重跑 install.sh
    完全卸載     → pkill -f battery_guard.sh; termux-job-scheduler --cancel-all
==========================================
EOF
