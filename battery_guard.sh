#!/data/data/com.termux/files/usr/bin/bash
DIR="$HOME/battery_guard"
CONF="$DIR/config"
LOG="$DIR/log"
mkdir -p "$DIR"

log() {
  (( $(stat -c %s "$LOG" 2>/dev/null || echo 0) > 1000000 )) && mv -f "$LOG" "$LOG.1"
  echo "$(date '+%F %T') $*" >>"$LOG"
}

notify() { timeout 10 termux-notification "$@" >/dev/null 2>&1; }

alert() {
  log "ERR $*"
  notify --id battery_guard_err --alert-once --priority high -t "充電控制異常" -c "$*"
}

load() {
  . "$CONF" 2>/dev/null &&
    [[ $TASMOTA_IP && $LEVEL_ON =~ ^[0-9]+$ && $LEVEL_OFF =~ ^[0-9]+$ && $INTERVAL =~ ^[0-9]+$ ]] &&
    (( LEVEL_ON < LEVEL_OFF && INTERVAL > 0 ))
}

plug() {
  curl -fs --max-time 5 --get --data-urlencode "cmnd=Power${1:+ $1}" "http://$TASMOTA_IP/cm" |
    jq -r '.POWER // empty' 2>/dev/null
}

tick() {
  local level powered status want now
  read -r level powered status < <(timeout 20 termux-battery-status 2>/dev/null |
    jq -r '"\(.percentage) \(if .plugged == "UNPLUGGED" then "OFF" else "ON" end) \(.status)"' 2>/dev/null)
  [[ $level =~ ^[0-9]+$ ]] || { alert "讀不到電量，檢查 Termux:API"; return; }

  if   (( level <= LEVEL_ON ));  then want=ON
  elif (( level >= LEVEL_OFF )); then want=OFF
  else log "$level% $status"; return
  fi

  now=$(plug)
  if [[ -z $now ]]; then
    alert "$level% 需要 $want，但 Tasmota $TASMOTA_IP 無回應"
  elif [[ $now != "$want" ]]; then
    if [[ $(plug "$want") == "$want" ]]; then
      log "$level% $status 插座 $now → $want"
      notify --id battery_guard -t "插座 $want" -c "電量 $level%"
      timeout 10 termux-notification-remove battery_guard_err >/dev/null 2>&1
    else
      alert "$level% 插座切換 $want 失敗"
    fi
  elif [[ $powered != "$want" ]]; then
    alert "$level% 插座 $now 但手機 $status，檢查充電線與插頭"
  else
    log "$level% $status 插座 $now"
  fi
}

run() {
  load || { alert "設定檔 $CONF 有誤"; exit 1; }
  termux-wake-lock
  log "啟動 Tasmota=$TASMOTA_IP ≤${LEVEL_ON}% 開 ≥${LEVEL_OFF}% 關 每${INTERVAL}秒"
  while :; do
    tick
    sleep "$INTERVAL"
  done
}

status() {
  local pid state
  load || echo "⚠ 設定檔 $CONF 有誤"
  pid=$(pgrep -f 'battery_guard.sh run' | xargs)
  state=$(plug)
  echo "設定：Tasmota $TASMOTA_IP，≤${LEVEL_ON}% 開，≥${LEVEL_OFF}% 關，每 ${INTERVAL} 秒"
  echo "常駐：${pid:-未執行}"
  echo "插座：${state:-無回應}"
  echo "排程：$(timeout 10 termux-job-scheduler -p 2>/dev/null | grep battery_guard || echo 未註冊)"
  echo "最近紀錄："
  tail -n 10 "$LOG" 2>/dev/null
}

case ${1:-} in
  run)    run ;;
  status) status ;;
  *)      pgrep -f 'battery_guard.sh run' >/dev/null || exec "$0" run ;;
esac
