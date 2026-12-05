// npm run db:reset：重建「本機」的資料庫。清空所有資料表，從 000 起照順序重跑全部 Migration，再放入種子資料。
// 會刪掉本機資料庫裡的所有資料，所以只在 APP_ENV=development、而且 DATABASE_URL 的主機是
// 127.0.0.1 或 localhost 時才執行；其他情況（例如連到 Staging）一律拒絕。
// 有種子檔、卻還沒設定 SEED_USER_PASSWORD 時，清空之前就先停下來，資料庫不會被清成空的。
//
// 另一個用法（老師重設線上測試環境的資料，讓測試訂單的日期跟著當天重算）：
//
//   npm run db:reset -- --confirm <資料庫的主機名稱>
//
// - --confirm 後面一定要填 DATABASE_URL 的主機名稱（例如 ep-xxxx.ap-southeast-1.aws.neon.tech），填錯就拒絕：
//   確定你知道清的是哪一個資料庫。
// - 刪掉 public 裡這個帳號建立的資料表（不刪 public 本身），再從 000 起重跑 Migration、放入種子資料。
//   不刪 public：技術導師用 SQL 建的唯讀帳號（staging_reader）對 public 的權限，以及之後新資料表的預設權限都還在，
// - 登入紀錄（sessions）也一起清掉：每個人都要重新登入。測試帳號的密碼是這次的 SEED_USER_PASSWORD。
import type { Db } from '../src/db.js';
import { isMainModule, readDatabaseUrl, runCli } from './cli.js';
import { migrate } from './migrate.js';
import { readSeedFiles, readSeedPassword, seed, seedPasswordProblem } from './seed.js';

const LOCAL_HOSTS = new Set(['127.0.0.1', 'localhost', '::1', '[::1]']);

function numberRange(names: string[]): string {
  const numbers = names.map((name) => name.slice(0, 3));
  if (numbers.length === 0) return '（沒有 Migration）';
  return numbers.length === 1 ? numbers[0]! : `${numbers[0]}–${numbers[numbers.length - 1]}`;
}

function hostOf(databaseUrl: string): string {
  try {
    return new URL(databaseUrl).hostname;
  } catch {
    return '（網址格式不對）';
  }
}

function databaseNameOf(databaseUrl: string): string {
  try {
    return new URL(databaseUrl).pathname.replace(/^\//, '');
  } catch {
    return '';
  }
}

/**
 * --confirm 的值：沒有給回 undefined；給了卻沒有值（--confirm 後面沒東西）回 ''。
 * 支援 --confirm 主機 與 --confirm=主機 兩種寫法。
 */
export function confirmArg(argv: string[]): string | undefined {
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i]!;
    if (arg === '--confirm') {
      const next = argv[i + 1];
      return next === undefined || next.startsWith('--') ? '' : next.trim();
    }
    if (arg.startsWith('--confirm=')) return arg.slice('--confirm='.length).trim();
  }
  return undefined;
}

export type ResetTarget =
  | { ok: true; mode: 'local' | 'confirmed'; host: string }
  | { ok: false; reason: string };

/** 這一次可以重設哪一種資料庫：本機（模板的做法），或用 --confirm 確認過主機名稱的資料庫。 */
export function resetTarget(databaseUrl: string, appEnv: string, confirm: string | undefined): ResetTarget {
  const host = hostOf(databaseUrl);
  if (confirm !== undefined) {
    if (confirm === '') {
      return { ok: false, reason: `--confirm 後面要填這個資料庫的主機名稱（DATABASE_URL 的主機是 ${host}）` };
    }
    if (confirm.toLowerCase() !== host.toLowerCase()) {
      return {
        ok: false,
        reason: `--confirm 填的是 ${confirm}，和 DATABASE_URL 的主機 ${host} 不一樣；確認要清的是哪一個資料庫，再執行一次`,
      };
    }
    return { ok: true, mode: 'confirmed', host };
  }
  if (appEnv !== 'development' || !LOCAL_HOSTS.has(host)) {
    return {
      ok: false,
      reason:
        `只能重建本機的資料庫（APP_ENV 要是 development，DATABASE_URL 的主機要是 127.0.0.1 或 localhost）；現在 APP_ENV=${appEnv}、主機是 ${host}。` +
        '要重設線上的測試環境，加上 -- --confirm <主機名稱>',
    };
  }
  return { ok: true, mode: 'local', host };
}

/**
 * 刪掉 public 裡「這個帳號建立的」資料表、檢視、序號、函式與型別（不刪 public 本身，也不動擴充套件的東西）。
 * 回傳刪了幾個。全部在一個交易裡：任何一個刪不掉，什麼都不刪。
 */
export async function dropOwnedPublicObjects(db: Db): Promise<number> {
  return db.tx(async (client) => {
    const notExtensionMember = (catalog: string, column: string) =>
      `NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = '${catalog}'::regclass AND d.objid = ${column} AND d.deptype = 'e')`;
    const relations = await client.query<{ relkind: string; name: string }>(
      `SELECT c.relkind, quote_ident(c.relname) AS name
         FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public' AND c.relkind IN ('v', 'm', 'r', 'p', 'f', 'S', 'c')
          AND pg_get_userbyid(c.relowner) = current_user
          AND ${notExtensionMember('pg_class', 'c.oid')}`,
    );
    const functions = await client.query<{ signature: string }>(
      `SELECT quote_ident(p.proname) || '(' || pg_get_function_identity_arguments(p.oid) || ')' AS signature
         FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public' AND p.prokind IN ('f', 'p') AND pg_get_userbyid(p.proowner) = current_user
          AND ${notExtensionMember('pg_proc', 'p.oid')}`,
    );
    const types = await client.query<{ name: string }>(
      `SELECT quote_ident(t.typname) AS name
         FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
        WHERE n.nspname = 'public' AND t.typtype IN ('e', 'd') AND pg_get_userbyid(t.typowner) = current_user
          AND ${notExtensionMember('pg_type', 't.oid')}`,
    );
    // 先刪檢視，再刪資料表（CASCADE 會一起刪索引、限制與 SERIAL 的序號），最後是剩下的序號、函式與型別
    const order: [string, string][] = [
      ['v', 'VIEW'],
      ['m', 'MATERIALIZED VIEW'],
      ['f', 'FOREIGN TABLE'],
      ['r', 'TABLE'],
      ['p', 'TABLE'],
      ['S', 'SEQUENCE'],
      ['c', 'TYPE'],
    ];
    let dropped = 0;
    for (const [kind, keyword] of order) {
      for (const row of relations.rows.filter((relation) => relation.relkind === kind)) {
        await client.query(`DROP ${keyword} IF EXISTS public.${row.name} CASCADE`);
        dropped += 1;
      }
    }
    for (const row of functions.rows) {
      await client.query(`DROP ROUTINE IF EXISTS public.${row.signature} CASCADE`);
      dropped += 1;
    }
    for (const row of types.rows) {
      await client.query(`DROP TYPE IF EXISTS public.${row.name} CASCADE`);
      dropped += 1;
    }
    return dropped;
  });
}

/** 線上測試環境的重設：刪掉這個帳號在 public 建立的東西，重跑 Migration 與種子資料。 */
export async function resetKeepingSchema(
  db: Db,
  { password, print = (line: string) => console.log(line) }: { password?: string; print?: (line: string) => void },
): Promise<{ migrations: string[]; seeds: string[] }> {
  await dropOwnedPublicObjects(db);
  const migrated = await migrate(db, { print: () => {} });
  const seeded = await seed(db, { password, print: () => {} });
  print(`[reset] Migration ${numberRange(migrated.applied)}、種子資料 ${seeded.files.length} 個檔`);
  return { migrations: migrated.applied, seeds: seeded.files };
}

if (isMainModule(import.meta.url)) {
  const databaseUrl = readDatabaseUrl('[reset]');
  const appEnv = process.env.APP_ENV?.trim() || 'development';
  const confirm = confirmArg(process.argv.slice(2));
  const password = readSeedPassword();
  let passwordProblem: string | undefined;
  try {
    passwordProblem = readSeedFiles().length > 0 ? seedPasswordProblem(password) : undefined;
  } catch (err) {
    passwordProblem = err instanceof Error ? err.message : String(err); // 例如種子檔的檔名不對
  }

  if (databaseUrl) {
    const target = resetTarget(databaseUrl, appEnv, confirm);
    if (!target.ok) {
      console.log(`[reset] 已拒絕：${target.reason}`);
      process.exitCode = 1;
    } else if (passwordProblem) {
      console.log(`[reset] 沒有清空任何資料：${passwordProblem}`);
      process.exitCode = 1;
    } else if (target.mode === 'local') {
      await runCli('[reset]', async (db) => {
        await db.query('DROP SCHEMA public CASCADE; CREATE SCHEMA public;');
        const migrated = await migrate(db);
        const seeded = await seed(db, { password });
        console.log(
          `[reset] 本機資料庫已重建：Migration ${numberRange(migrated.applied)}、種子資料 ${seeded.files.length} 個檔`,
        );
      });
    } else {
      const name = `${target.host}/${databaseNameOf(databaseUrl)}`;
      console.log(`[reset] 重設 ${name} 的資料：刪掉 public 的資料表，從 000 起重跑 Migration，再放入種子資料`);
      await runCli('[reset]', async (db) => {
        await resetKeepingSchema(db, { password });
        console.log(
          `[reset] ${name} 的資料已重設：訂單的日期從今天（台灣時間）起算；登入過的人都要重新登入，測試帳號的密碼是這次的 SEED_USER_PASSWORD`,
        );
      });
    }
  }
}
