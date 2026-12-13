import { strictEqual } from 'node:assert'
import { readFileSync } from 'node:fs'
import { cpuUsage, versions } from 'node:process'

function load(name) {
    const bytes = readFileSync(process.argv[2] + '/' + name + '.wasm')
    const { exports } = new WebAssembly.Instance(new WebAssembly.Module(bytes))
    return n => {
        const hash = exports.run(n)
        exports['squid:finish_invocation']()
        return hash
    }
}

const mesh = ['ink', 'dynamic', 'strict']
const composition = ['guarded', 'guardedAfter', 'composed']
const run = Object.fromEntries([...mesh, ...composition].map(tag => [tag, load(tag)]))
const samples = {}
const hash = (h, i) => (Math.imul(h, 31) + i) | 0
for (const n of [0, 1, 7, 32, 33, 64, 65, 127, 128, 129, 257, 513, 4096, 65537]) {
    const ids = Array.from({ length: n }, (_, i) => i)
    const xs = ids.map(i => (n - i) % 17)
    const order = ids.toSorted((i, j) => xs[i] - xs[j])
    const joined = order.reduce((h, i) => hash(h, xs[order[i]]), 0)
    for (const tag of composition) strictEqual(run[tag](n), joined)
    const keys = ids.map(i => [95768943, 982347, 8234557].reduce(
        (k, m) => k * 31 + ((Math.imul(i, m) >>> 0) % 31), 0))
    const expected = ids.toSorted((i, j) => keys[i] - keys[j]).reduce(hash, 0)
    for (const tag of mesh) strictEqual(run[tag](n), expected)
    if (![32, 128, 4096, 65537].includes(n)) continue
    const calls = Math.ceil(131072 / n)
    const row = samples[n] = { calls, ink: [], dynamic: [], strict: [] }
    const sequence = [...mesh]
    for (let round = -6; round < 36; round++) {
        for (const tag of sequence) {
            let sum = 0
            const invoke = run[tag]
            const start = cpuUsage()
            for (let i = 0; i < calls; i++) sum += invoke(n)
            const { user, system } = cpuUsage(start)
            strictEqual(sum, calls * expected)
            if (round >= 0) row[tag].push(user + system)
        }
        sequence.push(sequence.shift())
        if ((round + 1) % 3 === 0) sequence.reverse()
    }
}
console.log(JSON.stringify({ node: versions.node, v8: versions.v8, samples }))
