import { strictEqual } from 'node:assert'
import { readFileSync } from 'node:fs'
import { cpuUsage, versions } from 'node:process'

const directory = process.argv[2]
const returned = process.argv[3] === 'returned'
const generated = returned || process.argv[3] === 'generated'
const passes = returned ? 1 : 16
const calls = returned ? 32 : 8
const input = generated ? 65537 : 1023
const totals = 65537 * 3 * passes
const runs = {}
for (const name of ['guarded', 'runtime', 'proven']) {
    const bytes = readFileSync(directory + '/' + name + '.wasm')
    const { exports } = new WebAssembly.Instance(new WebAssembly.Module(bytes))
    runs[name] = last => {
        const value = exports.answer(last)
        exports['squid:finish_invocation']()
        return value
    }
    const inputs = generated ? [0, 1, 2, 1023, input] : [0, 1, 1023, 1024, 0xffffffff]
    for (const id of inputs) {
        const expected = generated ? id * 3 * passes : (id < 1024 ? totals : 0)
        strictEqual(runs[name](id), expected)
    }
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
