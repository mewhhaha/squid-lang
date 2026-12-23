import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { test } from 'node:test'
import { isDeepStrictEqual } from 'node:util'

const root = resolve(import.meta.dirname, '../..')
const compiler = process.env.SQUIDC_BIN || join(root, 'compiler-goose/build/squidc-goose')
const inputs = [0, 1, 2, 3, 7]
const strict = process.env.SQUID_SPEC_STRICT === '1'

// Only for new rules whose diagnostics have yet to be assigned.
export const staticError = Symbol('static rejection')

function compile(dir, source) {
  const entry = join(dir, 'example.sq')
  const wasm = join(dir, 'example.wasm')
  writeFileSync(entry, source.trim() + '\n')
  const cmd = spawnSync(compiler, [
    'build-project', entry, wasm,
    '--std-root', join(root, 'std'), '--prelude', join(root, 'std/prelude.sq')
  ], { cwd: root, encoding: 'utf8', timeout: 30_000 })
  if (cmd.error) throw cmd.error
  assert.equal(cmd.signal, null, cmd.stderr)
  if (cmd.status !== 0) {
    const log = cmd.stdout + '\n' + cmd.stderr
    const first = log.split('\n').find(line => line.startsWith('{"kind":"diagnostic"'))
    assert.ok(first, log)
    const { stage, code } = JSON.parse(first)
    assert.ok(stage && code, first)
    return { stage, code }
  }

  const module = new WebAssembly.Module(readFileSync(wasm))
  const results = {}
  for (const { name, kind } of WebAssembly.Module.exports(module)) {
    if (kind !== 'function' || name.includes(':')) continue
    results[name] = inputs.map(n => {
      // Dispatch synchronously. A backend may also use its sequential fallback.
      const { exports } = new WebAssembly.Instance(module, {
        'squid:par': { dispatch: p => exports['squid:par_run'](p) },
        'squid:debug': { trace: () => assert.fail('unexpected trace') }
      })
      const value = exports[name](n)
      exports['squid:finish_invocation']?.()
      return value
    })
  }
  assert.ok(Object.keys(results).length, 'missing entry point')
  return results
}

// A number means a constant result. An array gives one result per input.
function values(expected) {
  if (typeof expected === 'number' || Array.isArray(expected)) expected = { run: expected }
  return Object.fromEntries(Object.entries(expected).map(([name, value]) =>
    [name, Array.isArray(value) ? value : inputs.map(() => value)]))
}

// A known gap is allowed only for its exact observed outcome. A crash, trap,
// different diagnostic or changed result must still fail the test.
export function example(name, source, expected, observed) {
  test(name, t => {
    const dir = mkdtempSync(join(tmpdir(), 'squid-spec-'))
    t.after(() => rmSync(dir, { recursive: true, force: true }))
    const actual = compile(dir, source)
    if (observed !== undefined && !strict) {
      const known = observed.code ? observed : values(observed)
      if (isDeepStrictEqual(actual, known)) {
        t.todo('implementation differs from the specification')
        return
      }
    }
    if (expected === staticError || typeof expected === 'string') {
      // A rule about a caller's type can be decided only while the generic
      // function is specialized. That is part of emission, so an unnamed
      // rejection there could just as well be a missing feature.
      const stages = ['parse-project', 'check-project', 'lower']
      if (expected !== staticError) stages.push('emit')
      assert.ok(stages.includes(actual.stage),
        'expected static rejection, got ' + JSON.stringify(actual))
      if (expected !== staticError) assert.equal(actual.code, expected)
    } else {
      assert.deepEqual(actual, values(expected))
    }
    if (observed !== undefined && !strict) {
      assert.fail('Review the fix, pin the diagnostic if applicable and remove the old observation')
    }
  })
}
