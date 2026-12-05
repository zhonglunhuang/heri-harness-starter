# 禾日烘焙坊預購系統（起點版本）

課程練習用（禾日烘焙坊與所有人物、資料都是虛構的）。兩家門市與廚房在同一個系統接訂製蛋糕：建單、訂金、取消、製作清單、取貨查詢、產能設定。
需求與驗收條件在 `docs/PRD.md`；系統現在做到哪裡在 `docs/SPEC.md`。`AC-02`～`AC-07` 還沒做（Day 13 的票 A、票 B）。

這個 Repo 用公司的 Agent 協作框架（v5.1，規則在 `AGENTS.md`）：Claude Code 每次開新對話會先簡報專案現況，
**沒有票不能改程式**、**開發在自己的隔離工作區**、**合併進 `stage` 前一定先問你**。

## 需要的工具

Node.js 24（24.14.1 以上）或 26、Docker Desktop、Git、Claude Code、`make`、`python3`。
Windows 請照課程說明用 WSL2（Ubuntu）做全部的事。

## 裝起來、跑起來

先在 GitHub 這個 Repo 的頁面按 **Use this template → Create a new repository**，建一個你自己的**私有** Repo，
再把它 clone 下來、進到資料夾，一行一行打：

```bash
git clone <你的 Repo 網址> heri-orders
cd heri-orders
git config core.quotepath false
git config ticket.prefix HERI
make hooks
npm install
cp .env.example .env
docker compose up -d db
npm run db:migrate
npm run db:seed
npm run dev:api
npm run dev:web
```

- `git config ticket.prefix HERI` 設定你的票號前綴（每次 clone 都要設一次，開票才會是 `HERI-04` 這種號碼）。
- `make hooks` 啟用版控裡的 git hooks（每次 clone 一次）：開發分支 commit 後自動推上 GitHub，推 `stage` 前先做幾項檢查。
- `cp` 之後打開 `.env` 填兩個值：`SESSION_SECRET` 貼上 `node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"` 印出的字串；`SEED_USER_PASSWORD` 自己取一個至少 10 個字的密碼。
- 5432 被別的資料庫佔住（`db:migrate` 出現 `role "app" does not exist`）：`.env` 的 `DB_PORT` 改成 `55432`，`DATABASE_URL` 裡的 `5432` 也改成 `55432`，`docker compose down` 再從 `docker compose up -d db` 打一次。
- `db:migrate` 出現 `ECONNREFUSED`：資料庫還在啟動，等 10 秒再打一次。
- 最後兩行各佔一個 Terminal 分頁，要一直開著。後端 http://localhost:4000 ，畫面 http://localhost:3000 。3000 被佔用：`.env` 加一行 `WEB_PORT=3001`，兩個都重開。
- 想清空重來：`npm run db:reset`（會刪掉本機資料庫的全部資料，再放種子資料）。

## 測試帳號

密碼都是你 `.env` 的 `SEED_USER_PASSWORD`。

| 帳號 | 人物 | 身分 | 門市 |
|---|---|---|---|
| `meijun@heri.example` | 何美君（老闆） | 管理者 | 不屬於門市 |
| `peishan@heri.example` | 李佩珊（店長） | 管理者 | 本店 |
| `yazhen@heri.example` | 許雅珍 | 門市人員（正職） | 分店 |
| `xiaoyun@heri.example` | 蔡小芸 | 門市人員（**兼職**） | 本店 |
| `dacheng@heri.example` | 吳大成（主廚） | 師傅 | 本店 |

種子資料有 12 張測試訂單（客人「測試客人甲」起、電話 `0900-000-101` 起），日期跟著放進去那天算。

## 檢查

```bash
make check-fast   # 開發中每次改完跑：票的格式＋專案的 node check.mjs（lint、型別、測試、打包），約 15 秒
make check        # 全套：再加上框架工具自己的測試，約 4–5 分鐘；合流進 stage 之前跑一次
```

最後出現 `[check] OK`（`make check-fast` 再多一行 `[check-fast] OK`）才算過。裝好之後先跑一次 `make check`，確認環境沒問題。
測試要連資料庫（自動建立 `app_test`，不動你的資料），先 `docker compose up -d db`。
GitHub 上開 PR 到 `stage`、推上 `stage` 時，也會自動跑 `make check-fast` 的內容（`.github/workflows/check.yml`）。

## 怎麼用 Claude Code 開發

1. 在這個資料夾打 `claude`。它會先簡報專案現況，再從你的第一句話判斷要走哪個入口（不會寫程式的你：pm；工程師：說「dev 入口」）。
2. 說你要做什麼（例如「照 PRD 做建單的伺服器端檢查 AC-02～AC-05」）。它會先問清楚、用 `make new-ticket` 開票（`tickets/HERI-04-…md`），問你「現在開發嗎？」。
3. 你說要開發，它會 `make worktree n=HERI-04` 開一個隔離工作區（`.claude/worktrees/HERI-04/`，分支 `feature/HERI-04`），在裡面寫測試、看紅燈、實作，每次改完跑 `make check-fast`。
4. 做好會問你「要不要上實機？」。你同意，它先跑一次 `make check`，才在主資料夾把分支合進 `stage`、同一次更新 `docs/SPEC.md`、推上去。
5. 收工：`make worktree-clean n=HERI-04`。

### 走查時，在工作區開後端與畫面

合流進 `stage` 之前，改動只在工作區（`.claude/worktrees/HERI-04/`），**主資料夾還是舊程式**。
Claude Code 請你打開畫面看改動時，要在工作區的資料夾開，不是主資料夾：

```bash
cd .claude/worktrees/HERI-04
npm install          # 每個工作區第一次要裝（.env 開工作區時已經自動複製過來）
npm run db:migrate   # 這張票有新的 Migration 時
npm run dev:api
npm run dev:web
```

- 兩邊用同一份 `.env`，埠一樣（4000、3000）而且不會自己換埠：主資料夾的後端與畫面還開著，工作區那邊會出現
  `EADDRINUSE`（後端）或 `Port 3000 is already in use`（畫面）。**先在主資料夾那兩個分頁按 Ctrl+C 關掉**再開。
- 想兩邊同時開來比較：工作區的 `.env` 換成和主資料夾不同的埠——`API_PORT=4001`、`API_BASE_URL=http://localhost:4001`、
  `WEB_PORT=3001`（沒有這行就加一行；主資料夾已經用 3001 就換 3002），兩個都重開，工作區的畫面就在 http://localhost:3001 。兩邊共用同一個資料庫，工作區跑了新的 Migration，主資料夾的舊程式也看得到那些變化。
- 合流是在主資料夾做的：合流進 `stage` 之後，主資料夾就是新程式（主資料夾的後端與畫面要重開才會換成新的）。

會擋住 Claude Code 的閘門（`.claude/settings.json`）：沒有「待開發／開發中」的票不能改 `backend/`、`frontend/`；
改畫面前要先套 `ui-design`；`git add -A` 這類整批提交會被擋；推分支前落後遠端會被擋；檢查指令接 `| tail` 會被擋。
另外練習專案不准它 `rm`、讀 `.env`、改 `backend/src/auth/`。

## 目錄

| 位置 | 內容 |
|---|---|
| `backend/src/orders/` | 訂單的 API：路由、門市範圍與電話（`queries.ts`）、欄位檢查（`input.ts`）、價格與產能規則（`rules.ts`、`capacity.ts`） |
| `backend/src/kitchen/` | 製作清單 |
| `backend/src/auth/` | 登入（共用程式，不要改） |
| `backend/db/` | Migration 與種子資料 |
| `backend/test/` | 測試（Vitest） |
| `frontend/src/` | 畫面（React） |
| `postman/` | 用 Postman 帶登入身分呼叫 API |
| `tickets/` | 功能票（格式見 `tickets/README.md`） |
| `AGENTS.md`、`CLAUDE.md`、`.agents/`、`.claude/`、`scripts/`、`docs/FRAMEWORK.md` | Agent 協作框架 |

## 部署

Day 14 照課程下載 `heri-deploy.zip`、解壓到這個資料夾，推上 `stage` 就會測試並部署到你的主機（`https://heri.你的網域`）。
