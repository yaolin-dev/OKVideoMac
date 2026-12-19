#!/usr/bin/env python3
"""Local-only subtitle decoding and rendering gate against the exact packaged native engine."""
import argparse
import json
from pathlib import Path
import runpy
import tempfile
import time


def select_subtitle(player, path, text, encoding="utf-8"):
    path.write_bytes(("1\n00:00:00,000 --> 00:00:30,000\n" + text + "\n").encode(encoding))
    player.command("sub-add", str(path), "select")
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if player.property("sub-text") == text:
            return
        time.sleep(0.02)
    raise AssertionError(f"Subtitle decoding failed: {encoding}")


def render_rare_pair(player, video, directory):
    # Compare two formerly missing glyphs on one paused frame. Decoded text
    # alone also succeeds for two identical .notdef boxes or a blank overlay.
    player.command("loadfile", str(video))
    player.await_position(0.1, timeout=8)
    player.command("set", "pause", "yes")
    background = directory / "background.png"
    player.command("screenshot-to-file", str(background), "video")
    frames = [background.read_bytes()]
    for label, text in [("first", "𠀀"), ("second", "𠀁")]:
        select_subtitle(player, directory / (label + ".srt"), text)
        image = directory / (label + ".png")
        player.command("screenshot-to-file", str(image), "subtitles")
        frames.append(image.read_bytes())
    if len(set(frames)) != 3:
        raise AssertionError("Expected two visible, distinct extension B subtitles")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--library', type=Path, required=True)
    parser.add_argument('--fonts', type=Path, required=True)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    scripts = Path(__file__).resolve().parent
    player_type = runpy.run_path(str(scripts / 'verify-dash-playback.py'))['Player']
    video = scripts.parent / 'Native/DASHSmoke/fixtures/legacy.mp4'
    samples = {'utf-8': '简体中文字幕测试；繁體中文字幕測試 English 123',
               'gb18030': '简体中文字幕测试；繁體中文字幕測試 English 123',
               'big5': '繁體中文字幕測試，今天播放正常。 English 123'}
    results = []
    with tempfile.TemporaryDirectory(prefix='OKVideoSubtitleGate-') as temporary:
        for encoding, choice in [('utf-8', 'auto'), ('gb18030', 'auto'), ('big5', 'auto'),
                                 ('gb18030', '+gb18030'), ('big5', '+big5')]:
            player = player_type(args.library, extra_options=dict(sub_codepage=choice, sub_fonts_dir=str(args.fonts), sub_font='Noto Sans CJK SC'))
            try:
                player.command('loadfile', str(video))
                player.await_position(0.1, timeout=8)
                select_subtitle(player, Path(temporary) / 'fixture.srt', samples[encoding], encoding)
                results.append(dict(encoding=encoding, selection=choice, status='passed'))
            finally:
                player.close()
        for provider in ('none', 'auto'):
            directory = Path(temporary) / provider
            directory.mkdir()
            player = player_type(args.library, extra_options=dict(
                sub_font_provider=provider, sub_fonts_dir=str(args.fonts), sub_font='Noto Sans CJK SC'))
            try:
                render_rare_pair(player, video, directory)
                results.append(dict(provider=provider, sample='extension-b', status='passed'))
            finally:
                player.close()
    if args.report:
        args.report.write_text(json.dumps(dict(status='passed', tests=results), indent=2) + '\n')
    print('PASS: packaged subtitle decoding (UTF-8, GB18030, Big5; automatic and explicit)')
    print('PASS: distinct extension B subtitle frames with and without system fonts')


if __name__ == '__main__':
    main()
