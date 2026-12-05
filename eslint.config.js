// 程式風格檢查（npm run lint，含在 node check.mjs）：TypeScript 前後端共用，前端另外檢查 React Hooks 的規則。
import js from '@eslint/js';
import { defineConfig, globalIgnores } from 'eslint/config';
import reactHooks from 'eslint-plugin-react-hooks';
import tseslint from 'typescript-eslint';

export default defineConfig([
  globalIgnores(['node_modules/', 'backend/dist/', 'frontend/dist/', 'coverage/', '.claude/worktrees/']),
  js.configs.recommended,
  tseslint.configs.recommended,
  {
    files: ['frontend/src/**/*.{ts,tsx}'],
    extends: [reactHooks.configs.flat.recommended],
  },
  {
    // 用 node 直接執行的腳本：check.mjs 與 Claude Code 的閘門（.claude/hooks/）
    files: ['*.mjs', '.claude/hooks/*.mjs'],
    languageOptions: {
      globals: { console: 'readonly', process: 'readonly' },
    },
  },
  {
    rules: {
      // 用底線開頭的參數或變數，代表「刻意不用」，例如 Express 錯誤處理的 _next。
      '@typescript-eslint/no-unused-vars': ['error', { argsIgnorePattern: '^_', varsIgnorePattern: '^_' }],
    },
  },
]);
