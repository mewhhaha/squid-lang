import { strictEqual } from 'node:assert'
import { readFileSync } from 'node:fs'
import { cpuUsage, versions } from 'node:process'

const directory = process.argv[2]
const variant = process.argv[3]
const merging = variant === 'merging'
const radix = variant === 'radix' || variant === 'radix/stdlib'
const sorting = merging || radix || variant === 'insertion'
const generated = variant === 'returned' || variant === 'generated'
const passes = variant === 'returned' ? 1 : 16
const calls = merging ? 4096 : variant === 'returned' ? 32 : 8
const input = merging ? 127 : generated || sorting ? 65537 : 1023

function expected(n) {
    if (generated) return n * 3 * passes
    if (!sorting) return n < 1024 ? 65537 * 3 * passes : 0
    const key = radix
        ? i => (Math.imul(i % 257, 2654435761) ^ ((i % 257) >>> 1)) >>> 0
        : i => (n - i) % 5
    let hash = 0
    const width = merging || radix ? n : 16
    for (let low = 0; low < n; low += width) {
        const ids = Array.from({ length: Math.min(width, n - low) }, (_, i) => low + i)
        ids.sort((a, b) => key(a) - key(b))
        for (const id of ids) hash = (Math.imul(hash, 31) + (merging || radix ? id : id * 5 + key(id))) | 0
    }
    return hash
}

const totals = expected(input)
const runs = {}
for (const name of ['guarded', 'runtime', 'proven']) {
    const bytes = readFileSync(directory + '/' + name + '.wasm')
    const { exports } = new WebAssembly.Instance(new WebAssembly.Module(bytes))
    const invoke = sorting ? exports.run : exports.answer
    runs[name] = last => {
        const value = invoke(last)
        exports['squid:finish_invocation']()
        return value
    }
    const inputs = sorting ? [0, 1, 15, 16, 17, 41, input]
        : generated ? [0, 1, 2, 1023, input] : [0, 1, 1023, 1024, 0xffffffff]
    for (const id of inputs) strictEqual(runs[name](id), expected(id))
}

function sample(run) {
    const start = cpuUsage()
    let sum = 0
    for (let i = 0; i < calls; i++) sum += run(input)
    const { user, system } = cpuUsage(start)
    strictEqual(sum, calls * totals)
    return user + system
}

console.log(JSON.stringify({ node: versions.node, v8: versions.v8 }))
const order = Object.keys(runs)
for (let round = -6; round < 36; round++) {
    for (const tag of order) {
        const cpu_us = sample(runs[tag])
        if (round >= 0) console.log(JSON.stringify({ round, tag, cpu_us }))
    }
    order.push(order.shift())
    if ((round + 1) % 3 === 0) order.reverse()
}
