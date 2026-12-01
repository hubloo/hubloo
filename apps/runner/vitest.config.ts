import { defineConfig } from 'vitest/config';

export default defineConfig({
  test: {
    include: ['src/**/*.test.ts'],
    coverage: {
      provider: 'v8',
      include: ['src/**/*.ts'],
      exclude: ['src/gen/**', 'src/main.ts', 'src/serve.ts', 'src/**/*.test.ts'],
      thresholds: { statements: 90 },
    },
  },
});
