import { defineConfig } from '@playwright/test'

export default defineConfig({
  testDir: '.',
  timeout: 180_000,
  expect: { timeout: 30_000 },
  workers: 4,
  reporter: [['list']],
  outputDir: '../.state/e2e-results',
  use: { screenshot: 'only-on-failure', trace: 'retain-on-failure' },
})
