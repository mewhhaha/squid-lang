import { readFileSync } from 'node:fs'
import { strictEqual } from 'node:assert'
import { cpuUsage, versions } from 'node:process'

const [, , directory, nameOfCase] = process.argv
const perRow = nameOfCase === "props" ? 12 : 128
const size = 65539
const builds = {}
for (const name of ['runtime', 'strict']) {
    const wasm = readFileSync(directory + '/' + name + '.wasm')
    const { exports } = new WebAssembly.Instance(new WebAssembly.Module(wasm))
    builds[name] = n => {
        const value = exports.answer(n)
        exports['squid:finish_invocation']()
        return value
    }
    for (const n of [0, 1, 11, 12, 13, 23, 24, 35, 36, size]) {
        strictEqual(builds[name](n), perRow * Math.floor(n / 12))
    }
}
const order = Object.keys(builds)
function sample(name) {
    const run = builds[name]
    const before = cpuUsage()
    let sum = 0
    for (let i = 0; i < 32; i++) sum += run(size)
    const { user, system } = cpuUsage(before)
    strictEqual(sum, 32 * perRow * Math.floor(size / 12))
    return user + system
}
console.log(JSON.stringify({ node: versions.node, v8: versions.v8, size }))
for (let pair = -4; pair < 32; pair++) {
    for (const tag of order) {
        const cpu_us = sample(tag)
        if (pair >= 0) console.log(JSON.stringify({ pair, tag, cpu_us }))
    }
    order.reverse()
}
