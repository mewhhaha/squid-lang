import { strictEqual } from 'node:assert'
import { readFileSync } from 'node:fs'
import { cpuUsage, versions } from 'node:process'

const directory = process.argv[2]
const totals = 65537 * 3 * 16
const runs = {}
for (const name of ['guarded', 'runtime', 'proven']) {
    const bytes = readFileSync(directory + '/' + name + '.wasm')
    const { exports } = new WebAssembly.Instance(new WebAssembly.Module(bytes))
    runs[name] = last => {
        const value = exports.answer(last)
        exports['squid:finish_invocation']()
        return value
    }
    for (const id of [0, 1, 1023, 1024, 0xffffffff]) {
        strictEqual(runs[name](id), id < 1024 ? totals : 0)
    }
}

function sample(run) {
    const start = cpuUsage()
    let sum = 0
    for (let i = 0; i < 8; i++) sum += run(1023)
    const { user, system } = cpuUsage(start)
    strictEqual(sum, 8 * totals)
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
