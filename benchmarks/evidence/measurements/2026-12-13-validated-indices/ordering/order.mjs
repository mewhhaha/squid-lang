import { strictEqual } from 'node:assert'
import { readFileSync } from 'node:fs'
import { cpuUsage, versions } from 'node:process'

const runs = {}
for (const name of ['comparison', 'ink', 'typed']) {
    const bytes = readFileSync(process.argv[2] + '/' + name + '.wasm')
    const { exports } = new WebAssembly.Instance(new WebAssembly.Module(bytes))
    runs[name] = n => {
        const hash = exports.run(n)
        exports['squid:finish_invocation']()
        return hash
    }
}

const samples = {}
const key = i => (Math.imul(i % 8192, 2654435761) ^ ((i % 8192) >>> 1)) >>> 0
for (const n of [0, 1, 7, 64, 32, 65, 1024, 32768]) {
    const expected = Array.from({length: n}, (_, i) => i)
        .sort((i, j) => key(i) - key(j))
        .reduce((hash, i) => (Math.imul(hash, 31) + i) | 0, 0)
    const order = Object.keys(runs)
    for (const tag of order) strictEqual(runs[tag](n), expected)
    if (![32, 65, 1024, 32768].includes(n)) continue
    const calls = Math.ceil(131072 / n)
    const row = samples[n] = { calls, comparison: [], ink: [], typed: [] }
    for (let round = -6; round < 36; round++) {
        for (const tag of order) {
            let hash = 0
            const start = cpuUsage()
            for (let i = 0; i < calls; i++) hash += runs[tag](n)
            const { user, system } = cpuUsage(start)
            strictEqual(hash, expected * calls)
            if (round >= 0) row[tag].push(user + system)
        }
        order.push(order.shift())
        if ((round + 1) % 3 === 0) order.reverse()
    }
}
console.log(JSON.stringify({ node: versions.node, v8: versions.v8, samples }))
