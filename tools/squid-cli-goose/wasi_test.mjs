// A deliberately slow Preview 1 device. Real pipes can return short reads
// and writes at any byte, including in the middle of a UTF-8 character.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const [file, readLimit, writeLimit] = process.argv.slice(2);
const input = readFileSync(0);
const output = [];
let pos = 0;
let reads = 0;
const module = new WebAssembly.Module(readFileSync(file));
assert.deepEqual(WebAssembly.Module.exports(module).map(e => e.name).sort(), ["_start", "memory"]);
const { exports: guest } = new WebAssembly.Instance(module, {
  wasi_snapshot_preview1: {
    fd_read(fd, iov, count, result) {
      assert.equal(fd, 0);
      assert.equal(count, 1);
      const memory = new DataView(guest.memory.buffer);
      const len = Math.min(input.length - pos, memory.getUint32(iov + 4, true), Number(readLimit));
      new Uint8Array(memory.buffer, memory.getUint32(iov, true), len).set(input.subarray(pos, pos + len));
      memory.setUint32(result, len, true);
      reads++;
      pos += len;
      return 0;
    },
    fd_write(fd, iov, count, result) {
      assert.equal(fd, 1);
      assert.equal(count, 1);
      const memory = new DataView(guest.memory.buffer);
      const len = Math.min(memory.getUint32(iov + 4, true), Number(writeLimit));
      output.push(Buffer.from(new Uint8Array(memory.buffer, memory.getUint32(iov, true), len)));
      memory.setUint32(result, len, true);
      return 0;
    },
  },
});
guest._start();
process.stdout.write(Buffer.concat(output));
process.stderr.write(String(reads));
