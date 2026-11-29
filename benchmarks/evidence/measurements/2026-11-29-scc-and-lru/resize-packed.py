"""Render the tested packed LRU source for a matching trace size."""
import argparse
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('medium_source', type=Path)
parser.add_argument('count', type=int)
parser.add_argument('output', type=Path)
args = parser.parse_args()
assert args.count >= 8 and args.count < 2**29
key_bits = ((args.count // 8) * 2 - 1).bit_length()
stamp_bits = args.count.bit_length()
val_bits = 64 - key_bits - stamp_bits
assert val_bits > 10
source = args.medium_source.read_text()
medium_literals = {
    '8000000 // BENCH_N': f'{args.count} // BENCH_N',
    '2097151': str((1 << key_bits) - 1),
    '1048575': str((1 << val_bits) - 1),
    '2199023255551u64': f'{(1 << (64 - stamp_bits)) - 1}u64',
    '21u64': f'{key_bits}u64',
    '41u64': f'{64 - stamp_bits}u64',
}
for builtin, selected in medium_literals.items():
    assert builtin in source or builtin == '2199023255551u64', builtin
    source = source.replace(builtin, selected)
args.output.write_text(source)
