"""Run inside GDB with one module and at least three input items."""
from collections import Counter
import os
import re
import subprocess

import gdb


def pc():
    return int(gdb.parse_and_eval('$pc'))


module = gdb.execute('show args', to_string=True).split()[-1].rstrip('".')
asm = subprocess.check_output(['objdump', '-d', '-Mintel', '--no-show-raw-insn', module], text=True)
# First guest function is stats. Its first long backward jump is the loop
# backedge. Ignore jumps to the trap stubs below 0x1100.
jumps = re.findall(r'([0-9a-f]+):\s+jmp\s+([0-9a-f]+) ', asm)
min_span = int(os.environ.get("MIN_LOOP_SPAN", "1000"))
head = next(int(b, 16) for a, b in jumps
            if int(b, 16) >= 0x1100 and int(a, 16) - int(b, 16) > min_span)
sym = subprocess.check_output(['nm', '-D', module], text=True)
new = int(re.search(r'([0-9a-f]+) T wtime_aot_new', sym)[1], 16)
gdb.execute('set disassembly-flavor intel')
gdb.execute('set debuginfod enabled off')
gdb.execute('break *main')
gdb.execute('run')
gdb.execute('set breakpoint pending on')
gdb.execute('break wtime_aot_new')
gdb.execute('continue')
base = pc() - new
gdb.execute(f'break *{base + head}')
gdb.execute('continue')
gdb.execute('continue')
gdb.execute('delete breakpoints')

arch = gdb.selected_frame().architecture()
counts = Counter()
with open(module + '.trace', 'w') as f:
    for i in range(2000):
        ip = pc()
        ins = arch.disassemble(ip, count=1)[0]['asm'].split(' <')[0]
        op = ins.split()[0]
        group = op
        if op == 'mov' and '[rbp-' in ins:
            group = 'load'
            if '[rbp-' in ins.split(',')[0]:
                group = 'store'
        counts[group] += 1
        print(hex(ip - base), ins, file=f)
        gdb.execute('stepi', to_string=True)
        if pc() == base + head:
            break
    else:
        raise RuntimeError('missing backedge')
branches = sum(v for op, v in counts.items() if op.startswith('j') or op in ('call', 'ret'))
print(f"{module},{sum(counts.values())},{counts['load']},{counts['store']},"
      f"{branches},{counts['jmp']},{counts['call']},{counts['ret']}")
