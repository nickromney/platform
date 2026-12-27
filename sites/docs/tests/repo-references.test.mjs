import { describe, expect, test } from 'bun:test'

import {
  checkMake,
  checkWorkflowCommand,
  comparePins,
  expandBraces,
  minimalPins,
  quotedPins,
  repoPathsIn,
} from '../scripts/check-repo-references.mjs'

const collect = run => {
  const problems = []
  run(message => problems.push(message))
  return problems
}

describe('repo reference checks', () => {
  test('a Make target that does not exist is reported', () => {
    expect(collect(report => checkMake('make -C minimal up', '.', report))).toEqual([])
    expect(collect(report => checkMake('make -C minimal help', '.', report))).toEqual([
      'no target "help" in minimal/Makefile',
    ])
    expect(collect(report => checkMake('make -C sd-wan/lima up', '.', report))).toHaveLength(1)
  })

  test('removed workflow flags, stages, and presets are reported', () => {
    const options = {
      variants: [{ id: 'kind' }],
      stages: [{ id: '900' }],
      actions: ['plan'],
      preset_groups: [{ id: 'resource_profile', presets: ['minimal'] }],
    }
    const script = ['variant', 'target', 'stage', 'action', 'preset'].map(name => `    --${name})`).join('\n')
    const check = flags =>
      collect(report => checkWorkflowCommand(`scripts/platform-workflow.sh preview --execute ${flags}`, options, script, report))
    expect(check('--variant kind --stage 900 --action plan --preset resource-profile=minimal')).toEqual([])
    expect(check('--target kind')).toHaveLength(1)
    expect(check('--stage 950-local-idp')).toHaveLength(1)
    expect(check('--preset resource-profile=huge')).toHaveLength(1)
    expect(check('--gone')).toHaveLength(1)
  })

  test('a pin the page misquotes, omits, or still lists is reported', () => {
    const pins = minimalPins(
      'NODE_IMAGE ?= kindest/node:v1.2.3@sha256:abc\nCILIUM := 1.0.0\nARGOCD_CHART := 2.0.0\nGATEWAY_API := v3\nAGENTGATEWAY := v4\n',
      '          - {name: dex, namespace: sso, repo: "x", chart: dex, version: 0.1.0, hold: "why"}\n'
    )
    expect(pins.get('NODE_IMAGE')).toBe('v1.2.3')
    expect(pins.get('dex')).toBe('0.1.0')
    const row = (name, version) => `| \`${name}\` | \`${version}\` | |`
    const rows = [...pins].map(([name, version]) => row(name, version))
    const page = lines => `## Version Pins\n\n${lines.join('\n')}\n`
    expect(collect(report => comparePins(page(rows), pins, report))).toEqual([])
    expect(collect(report => comparePins(page([...rows.slice(1), row('CILIUM', '9')]), pins, report))).toHaveLength(1)
    expect(collect(report => comparePins(page(rows.slice(1)), pins, report))).toHaveLength(1)
    expect(collect(report => comparePins(page([...rows, row('gone', '1')]), pins, report))).toHaveLength(1)
  })

  test('image tags and commit SHAs are picked out of code', () => {
    const sha = 'a'.repeat(40)
    expect(quotedPins(`docker pull dhi.io/dex:1.2.3-debian13 # ${sha}`)).toEqual(['dhi.io/dex:1.2.3-debian13', sha])
    expect(quotedPins('docker login dhi.io')).toEqual([])
  })

  test('paths are found and braces expanded', () => {
    expect(repoPathsIn('edit ./minimal/kind.yaml, then docs')).toEqual(['minimal/kind.yaml'])
    expect(expandBraces('kubernetes/{kind,lima}/Makefile')).toEqual(['kubernetes/kind/Makefile', 'kubernetes/lima/Makefile'])
  })
})
