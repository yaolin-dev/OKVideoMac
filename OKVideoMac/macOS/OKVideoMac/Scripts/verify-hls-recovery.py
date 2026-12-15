#!/usr/bin/env python3
"""Inject short responses and transient outages into the local HLS fixture."""
import argparse
import ctypes as C
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import runpy
import subprocess
import tempfile
import threading

HERE = Path(__file__).resolve().parent
native = runpy.run_path(str(HERE / 'verify-dash-playback.py'))


class Packet(C.Structure):
    # Public AVPacket prefix in the pinned FFmpeg 7.1 build.
    _fields_ = [('buf', C.c_void_p), ('pts', C.c_int64), ('dts', C.c_int64),
                ('data', C.c_void_p), ('size', C.c_int), ('stream', C.c_int)]


def packets(directory, url):
    fmt = native['load_library'](directory / 'libavformat.61.dylib')
    codec = native['load_library'](directory / 'libavcodec.61.dylib')
    util = native['load_library'](directory / 'libavutil.59.dylib')
    ptr = C.c_void_p
    ctx = ptr()
    fmt.avformat_open_input.argtypes = [C.POINTER(ptr), C.c_char_p, ptr, ptr]
    fmt.avformat_close_input.argtypes = [C.POINTER(ptr)]
    fmt.av_read_frame.argtypes = [ptr, C.POINTER(Packet)]
    codec.av_packet_alloc.restype = C.POINTER(Packet)
    codec.av_packet_unref.argtypes = [C.POINTER(Packet)]
    codec.av_packet_free.argtypes = [C.POINTER(C.POINTER(Packet))]
    util.av_log_set_level(-8)  # The server intentionally generates HTTP errors.
    assert fmt.avformat_open_input(C.byref(ctx), url.encode(), None, None) == 0
    packet = codec.av_packet_alloc()
    result = []
    try:
        while fmt.av_read_frame(ctx, packet) >= 0:
            p = packet.contents
            result.append((p.stream, p.pts, p.dts, sha256(C.string_at(p.data, p.size)).digest()))
            codec.av_packet_unref(packet)
        return result
    finally:
        codec.av_packet_free(C.byref(packet))
        fmt.avformat_close_input(C.byref(ctx))


def encrypted_fixture(source, destination):
    """Keep the generated test key and CBC segments local to a temporary directory."""
    key = bytes(range(16))
    (destination / 'fixture.key').write_bytes(key)
    lines = (source / 'manifest.m3u8').read_text().splitlines()
    index = next(i for i, line in enumerate(lines) if line.startswith('#EXTINF:'))
    lines.insert(index, '#EXT-X-KEY:METHOD=AES-128,URI="fixture.key"')
    (destination / 'manifest.m3u8').write_text('\n'.join(lines) + '\n')
    sequence = next((int(line.split(':')[1]) for line in lines
                     if line.startswith('#EXT-X-MEDIA-SEQUENCE:')), 0)
    for line in lines:
        if not line or line.startswith('#'):
            continue
        assert Path(line).name == line and line.endswith('.ts')
        subprocess.run(['/usr/bin/openssl', 'enc', '-aes-128-cbc', '-K', key.hex(),
                        '-iv', sequence.to_bytes(16, 'big').hex(),
                        '-in', str(source / line), '-out', str(destination / line)], check=True)
        sequence += 1


def exercise(directory, fixture, fault, protocol='HTTP/1.0', decoder=None):
    files = {'/' + f.name: f.read_bytes() for f in fixture.iterdir() if f.is_file()}
    attempts = []
    target = '/manifest3.ts'

    class Handler(BaseHTTPRequestHandler):
        protocol_version = protocol

        def log_message(self, *args):
            pass

        def do_GET(self):
            if self.path not in files:
                self.send_error(404)
                return
            data = files[self.path]
            cut = False
            if self.path == target:
                attempts.append(self.path)
                if fault == 'forbidden':
                    self.send_error(403)
                    return
                if fault == 'permanent' or (fault == 'outage' and len(attempts) <= 2):
                    self.send_error(503)
                    return
                cut = fault in ('truncated', 'changed', 'lengthless', 'aligned') and len(attempts) == 1
                if fault == 'repeated':
                    cut = True
                if fault == 'changed' and not cut:
                    data = bytes(len(data))
            self.send_response(200)
            if not cut or fault not in ('lengthless', 'aligned'):
                self.send_header('Content-Length', str(len(data)))
            self.end_headers()
            if cut:
                self.close_connection = True
                # Exercise both a partial CBC block and a full block without padding.
                half = len(data) // 32 * 16
                data = data[:half if fault == 'aligned' else half + 7]
            try:
                self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError):
                # A changed prefix is rejected before the body is complete.
                self.close_connection = True

    with ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
        threading.Thread(target=server.serve_forever, kwargs={'poll_interval': 0.02}, daemon=True).start()
        url = f'http://127.0.0.1:{server.server_port}/manifest.m3u8'
        try:
            if decoder is None:
                return packets(directory, url), len(attempts)
            player = native['Player'](directory / 'libmpv.dylib', extra_options={
                'hwdec': decoder, 'speed': '3', 'framedrop': 'no'})
            try:
                player.command('loadfile', url)
                durations = [float(line.split(':')[1].split(',')[0])
                             for line in files['/manifest.m3u8'].decode().splitlines()
                             if line.startswith('#EXTINF:')]
                player.await_position(sum(durations[:4]) + 0.3, timeout=25)
                mode = player.property('hwdec-current') or 'no'
                assert mode == decoder, (decoder, mode)
                assert int(player.property('video-params/w') or 0) > 0
                print(f'{fault} {mode} {player.property("video-format")} playback passed, attempts={len(attempts)}')
                assert len(attempts) >= 2
            finally:
                player.close()
        finally:
            server.shutdown()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('frameworks', type=Path)
    parser.add_argument('--fixture', type=Path, default=HERE.parent / 'Native/DASHSmoke/fixtures/hls')
    parser.add_argument('--play', action='store_true')
    args = parser.parse_args()
    reference, _ = exercise(args.frameworks, args.fixture, 'clean')
    assert reference and len({p[0] for p in reference}) >= 2
    print('Clean packet count:', len(reference))
    failures = []
    for fault, protocol in [('outage', 'HTTP/1.0'), ('truncated', 'HTTP/1.0'),
                            ('truncated', 'HTTP/1.1'), ('repeated', 'HTTP/1.0'),
                            ('changed', 'HTTP/1.0'), ('permanent', 'HTTP/1.0'),
                            ('forbidden', 'HTTP/1.0')]:
        actual, count = exercise(args.frameworks, args.fixture, fault, protocol)
        print(protocol, fault, 'requests:', count, 'packets:', len(actual), 'identical:', reference == actual)
        if fault in ('outage', 'truncated'):
            if reference != actual or count != (3 if fault == 'outage' else 2):
                failures.append((fault, protocol))
        elif actual == reference or count != (1 if fault == 'forbidden' else 3):
            failures.append((fault, protocol))
    with tempfile.TemporaryDirectory() as tmp:
        aes = Path(tmp)
        encrypted_fixture(args.fixture, aes)
        for fault, expected in [('clean', 1), ('truncated', 2), ('lengthless', 2),
                                ('aligned', 2), ('changed', 3), ('repeated', 3), ('forbidden', 1)]:
            actual, count = exercise(args.frameworks, aes, fault)
            same = fault in ('clean', 'truncated', 'lengthless', 'aligned')
            print('AES-128', fault, 'requests:', count, 'packets:', len(actual),
                  'identical:', reference == actual)
            if count != expected or (reference == actual) != same:
                failures.append((fault, 'AES-128'))
        if args.play:
            for mode in ('no', 'videotoolbox-copy'):
                exercise(args.frameworks, aes, 'truncated', decoder=mode)
    assert not failures, failures
    if args.play:
        for mode in ('no', 'videotoolbox-copy'):
            for fault in ('outage', 'truncated'):
                exercise(args.frameworks, args.fixture, fault, decoder=mode)


if __name__ == '__main__':
    main()
