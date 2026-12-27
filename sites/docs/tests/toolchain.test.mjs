import { expect, test } from 'bun:test'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

// Nextra loads twoslash for every page, and twoslash calls the TypeScript JS API.
// TypeScript 7 does not ship that API, so `next build` fails on every page while
// `tsc --noEmit` still passes. Widen this once twoslash accepts a newer major.
test('TypeScript stays on a major version that twoslash accepts', () => {
  const site = join(import.meta.dir, '..')
  const declared = JSON.parse(readFileSync(join(site, 'package.json'), 'utf8')).devDependencies.typescript
  expect(declared).toMatch(/^\^[56]\./)
  expect(readFileSync(join(site, 'bun.lock'), 'utf8')).toMatch(/"typescript": \["typescript@[56]\./)
})
