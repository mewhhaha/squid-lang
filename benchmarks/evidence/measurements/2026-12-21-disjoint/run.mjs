import {readFileSync} from "node:fs"
import {performance} from "node:perf_hooks"

const variants = process.argv.slice(2).map(path => {
  const guest = new WebAssembly.Instance(new WebAssembly.Module(readFileSync(path)))
  return guest.exports
})

function batch(api, n, calls) {
  const expected = (5 * n * n + 3 * n) / 2
  const start = performance.now()
  for (let i = 0; i < calls; i++) {
    if (api.run(n) !== expected || api["squid:finish_invocation"]() !== 0) {
      throw new Error("incorrect guest result")
    }
  }
  return (performance.now() - start) * 1000 / calls
}

// Balance position and order, including both ways around each adjacent pair.
const orders = [[0,1,2], [2,1,0], [1,2,0], [0,2,1], [2,0,1], [1,0,2]]
for (const api of variants) {
  for (const n of [0, 1, 17, 1024]) batch(api, n, 8)
}
for (let round = 0; round < 30; round++) {
  const us = []
  for (const index of orders[round % orders.length]) {
    us[index] = batch(variants[index], 1024, 64).toFixed(3)
  }
  console.log([round, ...us].join(","))
}
