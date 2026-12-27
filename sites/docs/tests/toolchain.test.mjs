import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'

// Nextra loads twoslash for every page, and twoslash calls the TypeScript JS API.
// TypeScript 7 does not ship that API, so `next build` fails on every page while
// `tsc --noEmit` still passes. Widen this once twoslash accepts a newer major.
test('TypeScript stays on a major version that twoslash accepts', () => {
  const site = join(import.meta.dirname, '..')
  const declared = JSON.parse(readFileSync(join(site, 'package.json'), 'utf8')).devDependencies.typescript
  assert.match(declared, /^\^[56]\./)
  assert.match(readFileSync(join(site, 'bun.lock'), 'utf8'), /"typescript": \["typescript@[56]\./)
})
