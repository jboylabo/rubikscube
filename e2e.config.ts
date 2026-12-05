import type { E2EConfig } from 'e2e';
import { mobile } from '@e2e-dev/mobile';

// Debug ビルドのアプリは JS バンドルを NitroUI の dev server（:8081）から読むので、
// テスト前に dev server を起動しておく（起動済みならそれを使う）。
const devServer = {
  executable: 'bun',
  args: ['x', 'nitro-ui', 'start'],
  reuseExisting: true,
  startupTimeout: 120_000,
  log: '.e2e/logs/nitro-ui-start.log',
};

export default {
  tests: 'tests/**/*.e2e.ts',
  targets: [
    {
      name: 'ios',
      // 実機（iPhone / iPad）も booted 扱いでプールに入るので、シミュレータを名前で固定する。
      // 別の端末で動かすときは: bun run test:e2e --device '<agent-device devices の名前>'
      engine: mobile({ platform: 'ios', device: 'iPhone 18 Pro' }),
      app: {
        bundleId: 'com.example.rubikscube',
        command: devServer,
        readyUrl: 'http://localhost:8081',
      },
    },
  ],
  workers: 1,
} satisfies E2EConfig;
