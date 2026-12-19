#!/usr/bin/env python3
"""Render Chinese ASS fixtures using the exact packaged libass (no network)."""
import argparse
import hashlib
import json
import subprocess
import tempfile
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--headers', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    frameworks = args.app.resolve()/'Contents/Frameworks'
    fonts = args.app.resolve()/'Contents/Resources/SubtitleFonts/Fonts'
    font = fonts/'NotoSansCJKsc-Regular.otf'
    extension = fonts/'OKVideoHanExtension-Regular.ttf'
    if not font.is_file() or not extension.is_file():
        raise RuntimeError('Both bundled Chinese subtitle fonts are required')
    results = []
    with tempfile.TemporaryDirectory(prefix='OKVideoSubtitleGlyphs-') as temporary:
        binary = Path(temporary)/'font-smoke'
        subprocess.run(['clang', '-arch', 'arm64', '-I'+str(args.headers),
            str(ROOT/'OKVideoMac/macOS/OKVideoMac/Native/SubtitleSmoke/font-smoke.c'),
            str(frameworks/'libass.9.dylib'), '-Wl,-rpath,'+str(frameworks), '-o', str(binary)], check=True)
        cases = [('default','Noto Sans CJK SC','auto','common'),
                 ('yahei','Microsoft YaHei','auto','common'),
                 ('simhei','SimHei','auto','common'),
                 ('missing-font','DeliberatelyMissingFont194','auto','common'),
                 ('no-system-fonts','Noto Sans CJK SC','none','common'),
                 ('embedded-font','Noto Sans CJK SC','embedded','common'),
                 ('rare-glyph','Noto Sans CJK SC','none','rare'),
                 ('rare-auto','Noto Sans CJK SC','auto','rare'),
                 ('rare-missing-font','DeliberatelyMissingFont194','none','rare'),
                 ('rare-embedded','Noto Sans CJK SC','embedded-with-fallback','rare'),
                 ('rare-styled','Noto Sans CJK SC','none','styled'),
                 ('han-extensions','Noto Sans CJK SC','none','extensions')]
        for name, family, provider, sample in cases:
            ppm = args.output/(name+'.ppm')
            run = subprocess.run([str(binary),family,provider,str(ppm),str(fonts),str(font),sample], text=True, capture_output=True, check=True)
            (args.output/(name+'.log')).write_text(run.stderr)
            result = json.loads(run.stdout)
            if result['imageLayers'] <= 0 or result['fallbackFailures']:
                raise RuntimeError(f'{name}: missing image layers or unresolved glyphs')
            selected = [line for line in run.stderr.splitlines() if 'fontselect:' in line]
            used_extension = any('OKVideoHanExtension-Regular' in line for line in selected)
            if used_extension != (sample != 'common'):
                raise RuntimeError(f'{name}: unexpected supplemental font selection')
            result.update(name=name, sample=sample, usedExtension=used_extension, status='passed')
            results.append(result)
            subprocess.run(['sips','-s','format','png',str(ppm),'--out',str(ppm.with_suffix('.png'))], check=True, capture_output=True)
    report = dict(status='passed', tests=results,
                  libassSHA256=hashlib.sha256((frameworks/'libass.9.dylib').read_bytes()).hexdigest(),
                  fontSHA256=hashlib.sha256(font.read_bytes()).hexdigest(),
                  extensionSHA256=hashlib.sha256(extension.read_bytes()).hexdigest())
    (args.output/'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2)+'\n')
    print(f'PASS: {len(results)} Chinese rendering scenarios including rare glyph fallback')
if __name__ == '__main__': main()
