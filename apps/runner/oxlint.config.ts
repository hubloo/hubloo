import { defineConfig } from 'oxlint';

import { base } from '../../oxlint.base.mts';

export default defineConfig({
  ...base,
  ignorePatterns: ['build/', 'coverage/', 'src/gen/'],
});
