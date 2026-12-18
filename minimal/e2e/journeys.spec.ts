// Logs in to every UI through Dex the way a person would, in a real browser,
// then does one thing in it that only works if the UI is really wired up:
// data shown, an action taken, or a permission refused to the viewer.
import { readFileSync } from 'node:fs'
import { expect, type Page, test } from '@playwright/test'

test.describe.configure({ mode: 'parallel' })

const DEX = 'dex.admin.127.0.0.1.sslip.io'
const ADMIN = 'demo@admin.test'
const VIEWER = 'demo@viewer.test'
const url = (name: string, path = '/') =>
  `https://${name.includes('.') ? name : `${name}.admin`}.127.0.0.1.sslip.io${path}`

// The throwaway passwords sit in a comment above each user in the file Dex reads.
const dexValues = readFileSync(`${__dirname}/../values/dex.yaml`, "utf8")
const password = (email: string) => {
  const found = dexValues.match(new RegExp(`# password: (\\S+)\\s*\\n\\s*- email: ${email.replace('.', '\\.')}`))
  if (!found) throw new Error(`no password for ${email} in values/dex.yaml`)
  return found[1]
}

async function dexLogin(page: Page, email: string) {
  await page.waitForURL((u) => u.host === DEX)
  await page.locator('#login').fill(email)
  await page.locator('#password').fill(password(email))
  await page.locator('#submit-login').click()
  await page.waitForURL((u) => u.host !== DEX)
}

// Opens a UI, presses its sign-in button if it has one, logs in at Dex and
// waits to be back on the UI's own host.
async function signIn(page: Page, address: string, email: string, button?: RegExp) {
  await page.goto(address)
  if (button) await page.getByRole('button', { name: button }).or(page.getByRole('link', { name: button })).first().click()
  await dexLogin(page, email)
  await page.waitForURL((u) => u.host === new URL(address).host)
}

// Calls the UI's own API with the browser's session, as its pages do.
async function call(page: Page, path: string, init: { method?: string; body?: unknown; headers?: Record<string, string> } = {}) {
  return page.evaluate(
    async ({ path, method, body, headers }) => {
      const response = await fetch(path, {
        method: method ?? 'GET',
        credentials: 'include',
        headers: { 'Content-Type': 'application/json', ...headers },
        body: body === undefined ? undefined : JSON.stringify(body),
      })
      const text = await response.text()
      let json: any
      try {
        json = JSON.parse(text)
      } catch {}
      return { status: response.status, text, json }
    },
    { path, ...init },
  )
}

async function lookup(page: Page) {
  await page.getByRole('button', { name: /RFC1918:\s*10\.0\.0\.0\/24/i }).click()
  await page.getByRole('button', { name: /^lookup$/i }).click()
  const validation = page.locator('#results article').filter({ has: page.getByRole('heading', { name: /^Validation$/i }) })
  await expect(validation.locator('tr', { hasText: 'Valid' }).locator('td').first()).toHaveText(/Yes/i)
  await expect(validation.locator('tr', { hasText: 'Address' }).locator('td').first()).toHaveText(/10\.0\.0\.0\/24/)
}

for (const env of ['dev', 'uat']) {
  test(`subnetcalc.${env}: a signed-in user gets a subnet calculated`, async ({ page }) => {
    await signIn(page, url(`subnetcalc.${env}`), ADMIN)
    await expect(page.getByText(`Signed in as ${ADMIN}`)).toBeVisible()
    await lookup(page)
  })
}

test('gitea: the admin creates and deletes a repository', async ({ page }) => {
  await signIn(page, url('gitea', '/user/oauth2/dex'), ADMIN)
  const name = `e2e-${Date.now()}`
  await page.goto(url('gitea', '/repo/create'))
  await page.locator('#repo_name').fill(name)
  await page.getByRole('button', { name: /create repository/i }).click()
  await page.waitForURL(url('gitea', `/demo-admin/${name}`))
  await expect(page.locator('body')).toContainText(`demo-admin/${name}`)

  await page.goto(url('gitea', `/demo-admin/${name}/settings`))
  await page.getByRole('button', { name: /delete this repository/i }).click()
  const dialog = page.locator('#delete-repo-modal')
  await dialog.locator('input[name="repo_name"]').fill(name)
  await dialog.getByRole('button', { name: /delete repository/i }).click()
  await page.waitForURL((u) => !u.pathname.includes(name))
  const gone = await page.request.get(url('gitea', `/demo-admin/${name}`))
  expect(gone.status()).toBe(404)

  expect((await page.request.get(url('gitea', '/-/admin'))).status()).toBe(200)
})

test('gitea: the viewer is not an administrator', async ({ page }) => {
  await signIn(page, url('gitea', '/user/oauth2/dex'), VIEWER)
  await expect(page.locator('body')).toContainText('demo-viewer')
  expect((await page.request.get(url('gitea', '/-/admin'))).status()).toBe(403)
})

test('argocd: the admin sees healthy applications and may sync them', async ({ page }) => {
  await signIn(page, url('argocd', '/login'), ADMIN, /log in via dex/i)
  await page.goto(url('argocd', '/applications/argocd/dex'))
  await expect(page.locator('body')).toContainText('Healthy')
  await expect(page.locator('body')).toContainText('Synced')
  const apps = await call(page, '/api/v1/applications')
  expect(apps.status).toBe(200)
  expect(apps.json.items.length).toBeGreaterThan(30)
  expect((await call(page, '/api/v1/account/can-i/applications/sync/default/dex')).json.value).toBe('yes')
})

test('argocd: the viewer sees applications but may not sync them', async ({ page }) => {
  await signIn(page, url('argocd', '/login'), VIEWER, /log in via dex/i)
  await page.goto(url('argocd', '/applications'))
  await expect(page.locator('body')).toContainText('gitea')
  expect((await call(page, '/api/v1/account/can-i/applications/sync/default/dex')).json.value).toBe('no')
})

async function grafanaQuery(page: Page, datasource: string, expr: string) {
  const response = await call(page, '/api/ds/query', {
    method: 'POST',
    body: { from: 'now-15m', to: 'now', queries: [{ refId: 'A', datasource: { uid: datasource }, expr, instant: true, queryType: 'instant' }] },
  })
  expect(response.status, response.text).toBe(200)
  const frames = response.json.results.A.frames ?? []
  return frames.reduce((rows: number, frame: any) => rows + (frame.data?.values?.[0]?.length ?? 0), 0)
}

test('grafana: the admin sees dashboards with metrics and logs behind them', async ({ page }) => {
  await signIn(page, url('grafana'), ADMIN)
  await expect(page.locator('body')).toContainText(/launchpad/i)
  const dashboards = await call(page, '/api/search?type=dash-db')
  expect(dashboards.json.map((d: any) => d.uid)).toEqual(expect.arrayContaining(['platform-launchpad', 'platform-logs']))
  expect(await grafanaQuery(page, 'prometheus', 'up')).toBeGreaterThan(0)
  expect(await grafanaQuery(page, 'victorialogs', '*')).toBeGreaterThan(0)
  expect((await call(page, '/api/user/orgs')).json[0].role).toBe('Admin')
})

test('grafana: the viewer is only a Viewer', async ({ page }) => {
  await signIn(page, url('grafana'), VIEWER)
  expect((await call(page, '/api/user/orgs')).json[0].role).toBe('Viewer')
})

test('prometheus: a query returns series from scraped targets', async ({ page }) => {
  await signIn(page, url('prometheus', '/query?g0.expr=up&g0.tab=table'), ADMIN)
  await page.goto(url('prometheus', '/query?g0.expr=up&g0.tab=table'))
  await expect(page.locator('body')).toContainText(/job="/)
  const up = await call(page, '/api/v1/query?query=up')
  expect(up.json.data.result.length).toBeGreaterThan(0)
})

test('hubble: subnetcalc traffic shows up as flows in dev', async ({ page, context }) => {
  await signIn(page, url('hubble', '/?namespace=dev'), ADMIN)
  const app = await context.newPage()
  await signIn(app, url('subnetcalc.dev'), ADMIN)
  await expect
    .poll(
      async () => {
        await lookup(app)
        return page.locator('body').innerText()
      },
      { timeout: 120_000, intervals: [5_000] },
    )
    .toMatch(/subnetcalc-api/)
})

test('kyverno: Policy Reporter shows the platform policies', async ({ page }) => {
  await signIn(page, url('kyverno'), ADMIN)
  await page.locator('a[href="#/policies/kyverno"]').click()
  for (const policy of ['Restrict container image registries', 'Require app boundary labels in application namespaces', 'Restrict container capabilities in UAT']) {
    await expect(page.locator('body')).toContainText(policy)
  }
})

async function headlampSignIn(page: Page, email: string) {
  await page.goto(url('headlamp', '/c/main/login'))
  const popup = page.waitForEvent('popup', { timeout: 5_000 }).catch(() => null)
  await page.getByRole('button', { name: /^sign in$/i }).click()
  const login = (await popup) ?? page
  await dexLogin(login, email)
  if (login !== page) await login.waitForEvent('close').catch(() => undefined)
  await page.waitForURL((u) => u.host === new URL(url('headlamp')).host && !u.pathname.endsWith('/login'))
}

async function headlampMay(page: Page, verb: string, resource: string, namespace: string) {
  const review = await call(page, '/clusters/main/apis/authorization.k8s.io/v1/selfsubjectaccessreviews', {
    method: 'POST',
    body: { apiVersion: 'authorization.k8s.io/v1', kind: 'SelfSubjectAccessReview', spec: { resourceAttributes: { verb, resource, namespace } } },
  })
  expect(review.status, review.text).toBe(201)
  return review.json.status.allowed === true
}

test('headlamp: the admin lists the dev pods and may delete them', async ({ page }) => {
  await headlampSignIn(page, ADMIN)
  await page.goto(url('headlamp', '/c/main/pods?namespace=dev'))
  await expect(page.locator('body')).toContainText('subnetcalc-api')
  expect(await headlampMay(page, 'delete', 'pods', 'dev')).toBe(true)
})

test('headlamp: the viewer lists the dev pods but may not delete them', async ({ page }) => {
  await headlampSignIn(page, VIEWER)
  await page.goto(url('headlamp', '/c/main/pods?namespace=dev'))
  await expect(page.locator('body')).toContainText('subnetcalc-api')
  expect(await headlampMay(page, 'delete', 'pods', 'dev')).toBe(false)
})
