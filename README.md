# DisplayToggle

輕量級 macOS 小工具，原理同 BetterDisplay 的「軟斷線（soft-disconnect）」：透過 `SkyLight.framework` 的 `CGSConfigureDisplayEnabled` 包在 `CGBeginDisplayConfiguration` / `CGCompleteDisplayConfiguration(.permanently)` 交易裡，切換連接中的螢幕開/關。

提供：
- **Top bar 選單列 App**：每台螢幕對應一個原生 `NSSwitch` 開關，不含 Dock 圖示（`LSUIElement = true`）。
- **CLI 工具**：同一個執行檔帶參數即以 CLI 模式執行，並透過 `DistributedNotificationCenter` 與 `~/.config/displaytoggle/state.json` 即時同步選單列狀態。

## 系統需求

- macOS 13.0+
- Xcode Command Line Tools（`xcode-select --install`）

## 編譯與安裝（在 macOS 上執行）

```bash
cd DisplayToggle
chmod +x build.sh
./build.sh
```

啟動選單列 App：

```bash
open build/DisplayToggle.app
```

建立 `displaytoggle` CLI 指令（推薦直接點選選單列的 **「安裝 CLI 指令…」**，或手動執行以下任一指令）：

```bash
mkdir -p ~/.local/bin && ln -sf "$(pwd)/build/DisplayToggle.app/Contents/MacOS/DisplayToggle" ~/.local/bin/displaytoggle
# 或
sudo ln -sf "$(pwd)/build/DisplayToggle.app/Contents/MacOS/DisplayToggle" /usr/local/bin/displaytoggle
```

## CLI 用法

```bash
# 列出所有螢幕（含已軟斷線記住的螢幕）
displaytoggle list

# 如果剛好只有 1 台外接螢幕，可直接省略目標
displaytoggle toggle
displaytoggle off
displaytoggle on

# 指定 ID、名稱（支援部分比對）或 UUID 前綴
displaytoggle off 2
displaytoggle on "DELL"
displaytoggle toggle "37D8832A"

# 查詢狀態（輸出 on / off）
displaytoggle status
displaytoggle status "DELL"

# 全部重新開啟
displaytoggle on all

# 重新偵測螢幕（呼叫 SLSDetectDisplays）
displaytoggle detect

# 強制關閉內建螢幕或最後一個啟用中的螢幕（請小心使用）
displaytoggle off 1 --force
```

## 安全與恢復說明

- **預設防呆**：不會直接關閉內建螢幕或最後一個啟用中的螢幕；選單列會跳出確認視窗，CLI 需明確加上 `--force`。
- **狀態保存（Memento）**：軟斷線前會將螢幕 ID、UUID、名稱寫入 `~/.config/displaytoggle/state.json`，斷線後仍可從選單列或 `displaytoggle on` 開回來。
- **若不小心黑屏無法恢復**：可重插外接螢幕線材、蓋上並打開 MacBook 螢幕蓋，或透過 SSH 執行 `displaytoggle on all`。
