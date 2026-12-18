#!/usr/bin/env python3
import argparse
from pathlib import Path
from python_runtime_archive import prepare

parser = argparse.ArgumentParser()
for name in ('input', 'output', 'inputs', 'lock', 'helpers', 'patchelf', 'cxx', 'cxx-provenance'):
    parser.add_argument('--' + name, type=Path, required=True)
args = parser.parse_args()
result = prepare(args.input, args.output, args.inputs, args.lock, args.helpers, args.patchelf, args.cxx, args.cxx_provenance)
print('Prepared Python', result['python'], 'Chaquopy', result['chaquopy'], result['abi'], 'with verified 16 KB native payloads')
