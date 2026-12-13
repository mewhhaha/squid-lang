import { strictEqual } from 'node:assert'
import { readFileSync } from 'node:fs'

const { exports } = new WebAssembly.Instance(new WebAssembly.Module(readFileSync(process.argv[2])))
const bits = new Uint32Array(1)
const float = new Float32Array(bits.buffer)

function compare(a, b) {
    if (Number.isNaN(a)) return Number(!Number.isNaN(b))
    return Number.isNaN(b) ? -1 : a - b
}

for (const n of [0, 1, 7, 32, 33, 64, 65, 127, 128, 129, 257, 513, 8192, 65537]) {
    for (const tag of ['unsigned', 'floats']) {
        const keys = Array.from({ length: n }, (_, i) => {
            bits[0] = Math.imul(i % 257, 2654435761)
            if (tag === 'unsigned') return bits[0]
            return i % 17 === 0 ? NaN : float[0]
        })
        const ids = keys.map((_, i) => i).sort((i, j) => compare(keys[i], keys[j]))
        const expected = ids.reduce((h, i) => (Math.imul(h, 31) + i) | 0, 0)
        const got = exports[tag](n)
        exports['squid:finish_invocation']()
        strictEqual(got, expected, tag + '/' + n)
    }
}
