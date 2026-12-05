// 專案的檢查：node check.mjs（make check、make check-fast 都會跑這一支；GitHub Actions 跑 scripts/ticket-lint.sh 與這一支）
// 依序：程式風格（lint）→ 型別 → 測試 → 打包。測試要連資料庫，先 docker compose up -d db。
// 全部通過時最後一行是「[check] OK」，結束代碼 0；有一項沒過就停下來，最後一行是「[check] 失敗」，結束代碼 1。
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";

const root = path.dirname(fileURLToPath(import.meta.url));

function fail(title, problem) {
  console.log(`✗ ${title}\n    ${problem}`);
  console.log("[check] 失敗");
  process.exit(1);
}

// npm 的四個指令；輸出照原樣印出來（票的格式由框架的 make ticket-lint 檢查）
for (const [title, script] of [
  ["程式風格", "lint"],
  ["型別", "typecheck"],
  ["測試", "test"],
  ["打包", "build"],
]) {
  console.log(`\n── ${title}：npm run ${script}`);
  const result = spawnSync("npm", ["run", script], { cwd: root, stdio: "inherit", shell: process.platform === "win32" });
  if (result.status !== 0) fail(title, `npm run ${script} 沒有通過（原因在上面）`);
  console.log(`✓ ${title}`);
}
console.log("[check] OK");
