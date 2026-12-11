# auto_charge_for_android

用 Termux 讀手機電量，透過 Tasmota 智慧插座把電量維持在 20%～80%。

- 電量 ≤ 20% 開插座，≥ 80% 關插座，中間不動作
- 常駐程式每 60 秒檢查一次；Android 排程每 15 分鐘確認常駐程式還活著，死了就拉起來；開機自動啟動
- 插座連不到、切換失敗、插座開了手機卻沒在充電，都會跳通知

## 前置

1. 從 F-Droid 安裝 **Termux**、**Termux:API**、**Termux:Boot**，三個都打開過一次
2. 系統設定裡把 Termux 和 Termux:API 的電池最佳化關掉（小米、三星等還要允許自啟動、省電策略設為無限制）

## 安裝

```bash
pkg install -y git
git clone https://github.com/yfp86274/auto_charge_for_android
cd auto_charge_for_android
bash install.sh
```

第一次安裝可以順便帶參數：`TASMOTA_IP=192.168.1.50 LEVEL_ON=30 bash install.sh`

## 日常

| 要做什麼 | 指令 |
|---|---|
| 看狀態 | `battery_guard.sh status` |
| 即時看紀錄 | `tail -f ~/battery_guard/log` |
| 只看異常 | `grep ERR ~/battery_guard/log` |
| 改 IP 或門檻 | 編輯 `~/battery_guard/config`，再跑一次 `bash install.sh` |
| 更新程式 | `git pull && bash install.sh` |
| 移除 | `bash install.sh uninstall` |

重跑 `install.sh` 不會覆蓋設定檔。紀錄超過 1 MB 會自動換到 `log.1`，大約保留一個多月。
