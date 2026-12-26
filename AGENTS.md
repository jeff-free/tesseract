# Tesseract 專案開發指引

此專案為 Tesseract 個人知識庫系統的本體工具箱，採用 **純 Ruby 3.0+ (Zero-Dependency) MCP 架構**。

## 核心元件與目錄
- `bin/tesseract`：CLI 工具引導入口（由 `mcp/cli.rb` 驅動）
- `bin/tesseract-mcp`：MCP Server 執行入口（由 `mcp/server.rb` 驅動）
- `mcp/`：核心 Ruby 模組（`store.rb`, `server.rb`, `tools.rb`, `installer.rb`, `prompts.rb`, `cli.rb`）
- `extensions/vscode/`：Tesseract Hyperfold VS Code / Antigravity 擴充套件（TypeScript）
- `test/test_mcp_server.rb`：單元與整合測試套件

## 測試指令
```bash
ruby test/test_mcp_server.rb
```

## 版本升級與本機設定遷移 SOP（當使用者拉取最新版並要求升級設定時）
若使用者剛 `git pull` 最新版 Tesseract 並請你協助將本機環境升級為最新設定，請依序檢查與執行以下步驟：
1. 檢查 `which tesseract` 與 `~/.zshrc`（或 `~/.bashrc`）中的 `PATH`，確認指向當前 Tesseract 儲存庫的 `bin/`，沒有殘留舊目錄或備份目錄。
2. 執行 `<repo>/bin/tesseract upgrade`（會以冪等方式更新 Antigravity、Gemini CLI、Claude Code、Claude Desktop、Cursor 的 MCP 設定、全域規則 `~/.tesseract_rule.md` + 原生 `@include`，以及各平台雲端 Skills 軟連結）。
3. 執行 `<repo>/bin/tesseract config` 驗證所有已安裝的 AI 工具皆指向目前的 `bin/tesseract-mcp` 且無路徑漂移警告。
4. 檢查全域規則檔（`~/.gemini/config/GEMINI.md`、`~/.gemini/GEMINI.md`、`~/.claude/CLAUDE.md`）已從舊式直接 symlink 遷移為原生 include 語法，且既有個人自訂內容未被覆蓋。
5. 若使用者希望同時更新既有專案的規則檔，可於各已連結專案執行 `tesseract sync-rules`（預設收斂為單一 `AGENTS.md`）。

## 知識庫記錄（Dogfooding / 自我記錄）
- 本專案透過 MCP 連結至 iCloud 知識庫中的 `tesseract` domain。
- 開發本專案過程中的任何架構設計決策、重構心得與問題解法，請透過 `tesseract_save_knowledge` 即時記錄並更新知識庫。

<!-- tesseract-rule-start -->
## Tesseract 專案知識庫與即時沉澱規範
本專案與個人的 Tesseract 知識庫連動（專屬 Domain：`tesseract`），請遵循以下規範：
1. **任務開始前**：若涉及架構決策或專案規範，先閱讀 `tesseract/rule.md` 或呼叫 `tesseract_read_knowledge(topic: "rule", domain: "tesseract")`（或終端執行 `tesseract read rule -d tesseract`）。
2. **結案前主動知識沉澱 (Proactive Knowledge Retention)**：
   每次完成實質任務或除錯後，在回覆使用者前**必須自我檢查**：
   - 是否解決了未記錄的重大 Bug、相依性衝突或踩坑解法？ ➔ 立即記錄至 `troubleshooting` 主題（請傳入 `append: true` 或先讀取既有內容再追加，避免覆蓋歷史紀錄）
   - 是否確立了重要架構決策或技術約定？ ➔ 立即記錄至 `adr-<name>` 主題
   - 記錄應側重於「為什麼這樣做 (Why)」，而非只是陳列程式碼。
3. **雙軌通道與透明審查原則 (Dual-Channel & Transparency)**：
   - **本地優先 (MCP)**：呼叫 `tesseract_save_knowledge`（**務必明確傳入 `domain: "tesseract"`**，避免省略時因 GUI 宿主工作目錄不同而誤寫入 `_global`；僅跨專案通用規範才存至 `"global"`）。呼叫前先在對話中簡述內容，並提供具體 `summary` 供審批確認。
   - **行動端 / 遠端 Fallback (CLI or File)**：若處於無法呼叫 local MCP 的環境（例如手機版 Gemini Spark 操作），改由終端執行純 Ruby CLI：
     `tesseract save <topic> -d tesseract -s "摘要" -c "Markdown 內容"`
     或直接編輯專案內的 `tesseract/<topic>.md` 與 `tesseract/index.md`，確保知識沉澱不中斷。
<!-- tesseract-rule-end -->
