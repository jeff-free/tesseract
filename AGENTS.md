# Tesseract 專案開發指引

此專案為 Tesseract 個人知識庫系統的本體工具箱，採用 **純 Ruby 3.0+ (Zero-Dependency) MCP 架構**。

## 核心元件與目錄
- `bin/tesseract`：CLI 工具引導入口（由 `mcp/cli.rb` 驅動）
- `bin/tesseract-mcp`：MCP Server 執行入口（由 `mcp/server.rb` 驅動）
- `mcp/`：核心 Ruby 模組（`store.rb`, `server.rb`, `tools.rb`, `rule_sync.rb`, `safe_file.rb`, `installer.rb`, `prompts.rb`, `cli.rb`）
- `extensions/vscode/`：Tesseract Hyperfold VS Code / Antigravity 擴充套件（TypeScript）
- `test/test_mcp_server.rb`：單元與整合測試套件
- `test/test_rule_sync.rb`：規則同步、授權與檔案保護測試

## 測試指令
```bash
ruby test/test_mcp_server.rb
ruby test/test_rule_sync.rb
```
測試必須使用暫時的 `HOME` 與知識庫，不可碰到真實檔案。

## 版本升級與本機設定遷移 SOP（當使用者拉取最新版並要求升級設定時）
若使用者剛 `git pull` 最新版 Tesseract 並請你協助將本機環境升級為最新設定，請依序檢查與執行以下步驟：
1. 檢查 `which tesseract` 與 `~/.zshrc`（或 `~/.bashrc`）中的 `PATH`，確認指向當前 Tesseract 儲存庫的 `bin/`，沒有殘留舊目錄或備份目錄。
2. 執行 `<repo>/bin/tesseract upgrade`（會更新各 AI 工具的 MCP 設定與 Skills 軟連結、修復目前專案失效的 `tesseract` 連結，並更新已授權的規則檔）。
3. 執行 `<repo>/bin/tesseract config` 驗證所有已安裝的 AI 工具皆指向目前的 `bin/tesseract-mcp` 且無路徑漂移警告。
4. 將「尚未授權」的規則檔逐一告知使用者並詢問是否允許寫入。**取得使用者明確同意後**，才執行 `<repo>/bin/tesseract sync-rules --approve <檔案路徑>`；不同意則用 `--deny`。不可代替使用者決定。已授權的全域規則檔若仍是舊版寫入的全文，會自動換成 `~/.tesseract_rule.md` 的引用，不需重新授權。
5. 若出現「手動修改過」或格式錯誤等 ⚠ 提示，請向使用者說明並等待指示，不要自行覆蓋。
6. 提醒使用者重新開啟 AI 工具，新版 MCP 才會生效。其他已連結的專案會在下次開啟時各自檢查。

## 知識庫記錄（Dogfooding / 自我記錄）
- 本專案透過 MCP 連結至 iCloud 知識庫中的 `tesseract` domain。
- 開發本專案過程中的任何架構設計決策、重構心得與問題解法，請透過 `tesseract_save_knowledge` 即時記錄並更新知識庫。

<!-- tesseract-rule-start hash=011f07e44e47ac5d -->
## Tesseract 專案規則與知識庫
> 由 Tesseract 自動同步，請勿直接修改此區塊；正本為知識庫的 `tesseract/rule.md`（專案內路徑 `tesseract/rule.md`）。

本專案的 Tesseract Domain 為 `tesseract`：
1. **結案前主動沉澱知識**：解決未記錄的重大問題時，追加至 `troubleshooting` 主題（傳入 `append: true`）；確立重要架構決策時，記錄至 `adr-<name>` 主題。側重「為什麼這樣做」。
2. **寫入方式**：呼叫 `tesseract_save_knowledge`，明確傳入 `domain: "tesseract"`，並先在對話中簡述內容、提供具體 `summary`。無法使用 MCP 時，改用 `tesseract save <topic> -d tesseract -s "摘要" -c "內容"`。
3. **更新專案規則**：對 `rule` 主題使用 `append: true` 寫入知識庫，不要直接改這個區塊。

# tesseract 專案 AI 規範與知識庫指南

#rules #guidelines

此檔案定義本專案特有的 AI 行為、程式風格與 Tesseract 知識庫強化規格。

## 1. 知識庫筆記與強化規範 (Tesseract Knowledge Rules)
- 當確立重大架構或技術決策時：記錄至 `[[adr-<topic>]]`，並標記 `#architecture #adr`。
- 當解決棘手問題或相依性衝突時：提煉根本成因與除錯步驟至 `[[troubleshooting]]`。
- 格式要求：說明「為什麼這樣做（Why）」而非僅有「怎麼做（How）」，程式碼僅摘錄核心關鍵片段。

## 2. 專案開發指引 (Project Guidelines)
- 主要語言與框架：
- 測試指令：
- 建置指令：

## 提煉偏好與習慣 (Hyperfold)
- 在定義或更新 Tesseract Skill 協議時，優先遵循「差分分析 -> 規範提煉 -> 維度織網 -> Plan Review 審查 -> 原子化寫入」之標準五階段 SOP，避免跳過防呆驗證直接異動知識狀態。
<!-- tesseract-rule-end -->
