#!/usr/bin/env python3
"""
check_ogg.py - check the structure of Ogg audio files (Opus, Vorbis, Ogg FLAC).

Reads every page of every .opus/.ogg/.oga file under the given folders (all
sub-folders included) and reports damage that players and ffmpeg trip over.
Read-only: nothing is ever written to the audio files.

Container checks (every Ogg file):
  orphaned-data     bytes between pages that belong to no page (often what is
                    left of a page whose header was overwritten)
  bad-crc           a page whose checksum does not match its contents
  sequence-gap      page sequence numbers that skip (a page is missing)
  lost-packet       a page continues a packet whose start is missing
  cut-off-packet    a packet that claims to continue, but the next page does
                    not continue it
  taglib-lacing     the tag page lacks its end-of-packet segment - a TagLib#
                    bug; update_audio_tag.py --fix-ogg repairs it
  truncated         the file ends inside a page or a packet
  no-eos            the last page is not marked as the end of the stream

Opus checks:
  audio-on-tag-page audio packets on the last tag page (RFC 7845 requires the
                    tags to end their page); seen when tags overwrite audio
  granule-minus-one a page where audio packets end has granule position -1
                    (ffmpeg: "Unsupported huge granule pos -1")
  invalid-packet    a packet that is not a valid Opus packet (RFC 6716 3.4)
                    (ffmpeg: "Error parsing the packet header")
  missing-audio     the granule positions show audio missing before a page

Files with problems are listed with each problem, plus the vendor string and
ENCODER tag from the file's tags, which name the software that made it.

orphaned-data, sequence-gap and missing-audio right after the tags are usually
the Tag&Rename bug (a tag edit that grew the tags overwrote the start of the
first audio page); update_audio_tag.py --fix-ogg repairs it without re-encoding
when the audio page's checksum confirms the repair, and says when it cannot.

Examples:
    python check_ogg.py "E:\\Music"
    python check_ogg.py "E:\\Music" --csv ogg-report.csv --show-progress
    python check_ogg.py "E:\\Music\\Album\\01 Track.opus"
"""
import argparse
import csv
import os
import shutil
import struct
import sys
import time
import zlib
from concurrent.futures import ProcessPoolExecutor

OGG_EXT = {'.opus', '.ogg', '.oga'}
MAX_LISTED = 10   # per problem kind and file; the rest are counted

# Ogg's CRC-32 (polynomial 0x04C11DB7, not reflected, initial 0) through zlib:
# reverse the bits of each byte, run zlib's reflected CRC, reverse back.
_BITSWAP = bytes(int('{:08b}'.format(i)[::-1], 2) for i in range(256))


def ogg_crc(page):
    """The 4 checksum bytes as stored in a page (checksum field zeroed in `page`)."""
    c = (~zlib.crc32(page.translate(_BITSWAP), 0xFFFFFFFF)) & 0xFFFFFFFF
    return c.to_bytes(4, 'big').translate(_BITSWAP)


# ---------------------------------------------------------------- Opus ------

def frame_samples(toc):
    """Samples per frame (48 kHz) from an Opus TOC byte."""
    c = toc >> 3
    if c < 12:
        return max(480, 960 * (c & 3))
    if c < 16:
        return 480 << (c & 1)
    return 120 << (c & 3)


def packet_samples(p):
    if not p:
        return 0
    code = p[0] & 3
    frames = 1 if code == 0 else 2 if code in (1, 2) else (p[1] & 0x3F if len(p) > 1 else 0)
    return frame_samples(p[0]) * frames


def _frame_length(p, i):
    """RFC 6716 3.2.1: (length, bytes used) or None if it runs past the end."""
    if i >= len(p):
        return None
    if p[i] < 252:
        return p[i], 1
    if i + 1 >= len(p):
        return None
    return p[i + 1] * 4 + p[i], 2


def opus_packet_problem(p):
    """None for a well-formed Opus packet, else why not (RFC 6716 3.4)."""
    if not p:
        return 'empty packet'
    code, n = p[0] & 3, len(p) - 1
    if code == 0:
        return 'frame longer than 1275 bytes' if n > 1275 else None
    if code == 1:
        if n % 2:
            return 'two equal frames declared, but the length is odd'
        return 'frame longer than 1275 bytes' if n // 2 > 1275 else None
    if code == 2:
        r = _frame_length(p, 1)
        if r is None:
            return 'frame length missing'
        a, used = r
        rest = n - used
        if a > rest:
            return 'first frame longer than the packet'
        return 'frame longer than 1275 bytes' if max(a, rest - a) > 1275 else None
    if len(p) < 2:
        return 'frame count missing'
    vbr, pad, m = p[1] & 0x80, p[1] & 0x40, p[1] & 0x3F
    if m == 0:
        return 'zero frames declared'
    if m * frame_samples(p[0]) > 5760:
        return '%d frames declared, more than 120 ms' % m
    i, padding = 2, 0
    if pad:
        while True:
            if i >= len(p):
                return 'padding length runs past the end'
            b = p[i]
            i += 1
            padding += 254 if b == 255 else b
            if b != 255:
                break
    rest = len(p) - i - padding
    if rest < 0:
        return 'padding longer than the packet'
    if not vbr:
        if rest % m:
            return '%d bytes cannot be split into %d equal frames' % (rest, m)
        return 'frame longer than 1275 bytes' if rest // m > 1275 else None
    total = 0
    for _ in range(m - 1):
        r = _frame_length(p, i)
        if r is None:
            return 'frame lengths run past the end'
        a, used = r
        i += used
        rest -= used
        total += a
        if a > 1275:
            return 'frame longer than 1275 bytes'
    if rest < 0 or total > rest:
        return 'frames longer than the packet'
    return 'frame longer than 1275 bytes' if rest - total > 1275 else None


def comment_info(packet, magic_len):
    """'vendor (ENCODER=...)' from an OpusTags / Vorbis comment packet."""
    try:
        i = magic_len
        vlen = struct.unpack('<I', packet[i:i + 4])[0]
        vendor = packet[i + 4:i + 4 + vlen].decode('utf-8', 'replace')
        i += 4 + vlen
        count = struct.unpack('<I', packet[i:i + 4])[0]
        i += 4
        encoder = []
        for _ in range(min(count, 10000)):
            clen = struct.unpack('<I', packet[i:i + 4])[0]
            c = packet[i + 4:i + 4 + clen]
            i += 4 + clen
            if c[:8].upper() == b'ENCODER=':
                encoder.append(c[8:].decode('utf-8', 'replace'))
        return vendor + (' (ENCODER=%s)' % '; '.join(encoder) if encoder else '')
    except (struct.error, IndexError):
        return None


# ------------------------------------------------------------- check --------

class Stream:
    def __init__(self, serial, seq):
        self.serial = serial
        self.seq = seq
        self.codec = None          # 'opus', 'vorbis', 'flac' or 'other'
        self.headers = 0           # header packets (Opus 2, Vorbis 3)
        self.packets = 0           # complete packets so far
        self.pending = []          # parts of a packet continuing onto the next page;
                                   # None = a packet whose start was lost
        self.pending_page = None   # byte offset of the page that left `pending` open
        self.tag_page = None       # page index where the tag packet ended
        self.last_gp = 0           # last granule position seen (Opus)
        self.since = 0             # samples of valid audio packets since last_gp
        self.audio_pages = 0
        self.lost = False          # a page or data was lost since last_gp
        self.eos = False


def check_file(path):
    """(path, vendor or None, [(kind, detail)], error or None)."""
    try:
        with open(path, 'rb') as fh:
            d = fh.read()
    except OSError as e:
        return path, None, [], '%s: %s' % (type(e).__name__, e)

    problems = []
    add = lambda kind, detail: problems.append((kind, detail))
    if d[:4] != b'OggS':
        return path, None, [('not-ogg', 'the file does not start with an Ogg page')], None

    streams, vendor = {}, [None]
    pos, idx = 0, 0

    def take_comment(st, pkt):
        if st.codec == 'opus' and pkt[:8] == b'OpusTags':
            vendor[0] = vendor[0] or comment_info(pkt, 8)
        elif st.codec == 'vorbis' and pkt[:7] == b'\x03vorbis':
            vendor[0] = vendor[0] or comment_info(pkt, 7)

    while pos < len(d):
        if d[pos:pos + 4] != b'OggS':
            nxt = d.find(b'OggS', pos)
            end = nxt if nxt >= 0 else len(d)
            add('orphaned-data', '%d bytes at byte %d are not part of any page' % (end - pos, pos))
            for st in streams.values():
                st.lost = True
                if st.pending:
                    st.pending = None    # whatever continued it went with the lost data
            if nxt < 0:
                break
            pos = nxt
            continue
        if pos + 27 > len(d):
            add('truncated', 'the file ends inside a page header at byte %d' % pos)
            break
        flags = d[pos + 5]
        gp = struct.unpack('<q', d[pos + 6:pos + 14])[0]
        serial, seq = struct.unpack('<II', d[pos + 14:pos + 22])
        n = d[pos + 26]
        lacing = d[pos + 27:pos + 27 + n]
        size = 27 + n + sum(lacing)
        if len(lacing) < n or pos + size > len(d):
            add('truncated', 'the file ends inside page %d (byte %d)' % (idx, pos))
            break
        page = bytearray(d[pos:pos + size])
        stored = bytes(page[22:26])
        page[22:26] = b'\0\0\0\0'
        if ogg_crc(bytes(page)) != stored:
            add('bad-crc', 'page %d at byte %d' % (idx, pos))

        st = streams.get(serial)
        if st is None or flags & 0x02:
            st = streams[serial] = Stream(serial, seq)
            if not flags & 0x02:
                add('lost-packet', 'page %d at byte %d belongs to a stream with no first page' % (idx, pos))
        else:
            if seq != st.seq + 1:
                add('sequence-gap', 'page sequence jumps from %d to %d at byte %d' % (st.seq, seq, pos))
                st.lost = True
            st.seq = seq
        continued = bool(flags & 0x01)

        # A packet left open on the previous page must be continued by this one.
        if not continued:
            if st.pending:
                if st.codec in ('opus', 'vorbis') and st.packets < st.headers:
                    add('taglib-lacing', 'tag page at byte %d is missing its end-of-packet segment'
                        % st.pending_page)
                    if st.codec == 'opus' and st.packets == 1:   # count the cut-off tags as the tag packet
                        take_comment(st, b''.join(st.pending))
                        st.packets, st.tag_page = 2, idx - 1
                else:
                    add('cut-off-packet', 'packet left open on the page at byte %d is never finished'
                        % st.pending_page)
            st.pending = []
        elif st.pending == []:
            add('lost-packet', 'page %d at byte %d continues a packet whose start is missing' % (idx, pos))
            st.pending = None

        # Split the page body into packet pieces: (start, end, complete).
        pieces, a, cur = [], pos + 27 + n, pos + 27 + n
        for L in lacing:
            cur += L
            if L < 255:
                pieces.append((a, cur, True))
                a = cur
        if n and lacing[-1] == 255:
            pieces.append((a, cur, False))

        ended_audio, page_samples = 0, 0
        for i, (a, b, complete) in enumerate(pieces):
            if i == 0 and continued:
                parts = None if st.pending is None else st.pending + [d[a:b]]
            else:
                parts = [d[a:b]]
            if not complete:
                st.pending, st.pending_page = parts, pos
                continue
            st.pending = []
            if parts is None:            # tail of a packet whose start was lost
                continue
            pkt = b''.join(parts)
            st.packets += 1
            if st.packets == 1:
                if pkt[:8] == b'OpusHead':
                    st.codec, st.headers = 'opus', 2
                elif pkt[:7] == b'\x01vorbis':
                    st.codec, st.headers = 'vorbis', 3
                elif pkt[:5] == b'\x7fFLAC':
                    st.codec = 'flac'
                else:
                    st.codec = 'other'
                continue
            if st.packets <= st.headers:
                take_comment(st, pkt)
                if st.codec == 'opus':
                    if pkt[:8] != b'OpusTags':
                        add('invalid-packet', 'second packet (page %d, byte %d) is not OpusTags' % (idx, pos))
                    st.tag_page = idx
                continue
            if st.codec != 'opus':
                continue
            ended_audio += 1
            why = opus_packet_problem(pkt)
            if why:
                add('invalid-packet', 'page %d at byte %d (~%.1fs): %d-byte packet, %s'
                    % (idx, pos, (st.last_gp + st.since) / 48000.0, len(pkt), why))
            else:
                page_samples += packet_samples(pkt)

        if st.codec == 'opus' and ended_audio:
            if st.tag_page == idx:
                add('audio-on-tag-page', '%d audio packet(s) on the last tag page (page %d, byte %d)'
                    % (ended_audio, idx, pos))
            if gp == -1:
                add('granule-minus-one', 'page %d at byte %d: %d audio packet(s) end here but the granule '
                    'position is -1' % (idx, pos, ended_audio))
                st.since += page_samples
            else:
                expected = st.last_gp + st.since + page_samples
                # The first audio page may start later than 0, which is allowed. After a loss,
                # or on any later page, a jump of more than one 20 ms frame is missing audio.
                if gp - expected > 960 and (st.audio_pages > 0 or st.lost):
                    add('missing-audio', 'about %.1f s of audio missing before page %d (byte %d)'
                        % ((gp - expected) / 48000.0, idx, pos))
                st.last_gp, st.since, st.lost = gp, 0, False
                st.audio_pages += 1

        if flags & 0x04:
            st.eos = True
        pos += size
        idx += 1

    for st in streams.values():
        if st.pending:
            add('truncated', 'the file ends inside a packet left open on the page at byte %d' % st.pending_page)
        if not st.eos:
            add('no-eos', 'stream %#x has no page marked end of stream' % st.serial)
    return path, vendor[0], problems, None

# ------------------------------------------------------------ driver --------

class Progress:
    """A status line on stderr, like Write-Progress: redrawn in place on a
    terminal; when stderr is redirected, a plain line every few seconds."""

    def __init__(self, enabled):
        self.enabled = enabled
        self.tty = enabled and sys.stderr.isatty()
        self.shown = False
        self.last = 0.0

    def update(self, text, force=False):
        if not self.enabled:
            return
        now = time.perf_counter()
        if self.tty:
            if not force and now - self.last < 0.1:
                return
            width = max(20, shutil.get_terminal_size((100, 20)).columns - 1)
            line = text if len(text) <= width else text[:width - 3] + '...'
            sys.stderr.write('\r' + line.ljust(width))
            self.shown = True
        else:
            if not force and now - self.last < 5:
                return
            sys.stderr.write(text + '\n')
        sys.stderr.flush()
        self.last = now

    def clear(self):
        """Remove the status line so other output starts on a clean line."""
        if self.tty and self.shown:
            width = max(20, shutil.get_terminal_size((100, 20)).columns - 1)
            sys.stderr.write('\r' + ' ' * width + '\r')
            sys.stderr.flush()
            self.shown = False


def clock(seconds):
    seconds = int(seconds)
    h, rest = divmod(seconds, 3600)
    return ('%d:%02d:%02d' % (h, rest // 60, rest % 60)) if h else ('%d:%02d' % (rest // 60, rest % 60))


def find_files(paths, progress=None):
    seen, out = set(), []
    for p in paths:
        if os.path.isfile(p):
            candidates = [p]
        elif os.path.isdir(p):
            candidates = []
            for dp, _, names in os.walk(p):
                candidates += [os.path.join(dp, n) for n in names if os.path.splitext(n)[1].lower() in OGG_EXT]
                if progress:
                    progress.update('Finding Ogg files: %d found, in %s' % (len(out) + len(candidates), dp))
        else:
            if progress:
                progress.clear()
            print('Path not found: %s' % p, file=sys.stderr)
            continue
        for c in candidates:
            full = os.path.abspath(c)
            if full.lower() not in seen:
                seen.add(full.lower())
                out.append(full)
    return sorted(out, key=str.lower)


def report(path, vendor, problems, kinds, rows):
    """Print one damaged file's problems and record them for the summary/CSV."""
    print(path)
    if vendor:
        print('    made by: %s' % vendor)
    shown = {}
    for kind, detail in problems:
        kinds[kind] = kinds.get(kind, 0) + 1
        rows.append((path, vendor or '', kind, detail))
        shown[kind] = shown.get(kind, 0) + 1
        if shown[kind] <= MAX_LISTED:
            print('    %-18s %s' % (kind, detail))
    for kind, count in shown.items():
        if count > MAX_LISTED:
            print('    %-18s ... and %d more' % (kind, count - MAX_LISTED))
    sys.stdout.flush()


def main(argv=None):
    ap = argparse.ArgumentParser(description='Check the structure of Ogg audio files (read-only).')
    ap.add_argument('paths', nargs='+', help='folders (searched with all sub-folders) and/or files')
    ap.add_argument('--csv', metavar='FILE', help='also write one row per problem to a CSV file')
    ap.add_argument('--show-progress', action='store_true',
                    help='show a status line: files checked, problems so far, elapsed and remaining time')
    ap.add_argument('-j', '--jobs', type=int, default=1,
                    help='worker processes (default 1; 0 = one per CPU). May help on slow or network drives.')
    args = ap.parse_args(argv)

    progress = Progress(args.show_progress)
    start = time.perf_counter()
    files = find_files(args.paths, progress)
    total = len(files)
    jobs = args.jobs if args.jobs > 0 else (os.cpu_count() or 1)
    jobs = max(1, min(jobs, total))

    bad = errors = done = 0
    kinds, rows = {}, []
    check_start = time.perf_counter()

    def status(current, force=False):
        elapsed = time.perf_counter() - check_start
        left = (elapsed / done * (total - done)) if done else 0
        progress.update('Checking Ogg files: %d of %d (%d%%), %d with problems, %d error(s), %s elapsed, ~%s left - %s'
                        % (done, total, (done * 100 // total) if total else 100, bad, errors,
                           clock(elapsed), clock(left), os.path.basename(current)), force)

    pool = ProcessPoolExecutor(max_workers=jobs) if jobs > 1 else None
    try:
        # Results arrive in order as they are checked, so damaged files are
        # listed straight away rather than at the end.
        results = pool.map(check_file, files, chunksize=8) if pool else (check_file(f) for f in files)
        if files:
            status(files[0], force=True)
        for path, vendor, problems, error in results:
            done += 1
            if error or problems:
                progress.clear()
                if error:
                    errors += 1
                    print('ERROR %s\n    %s' % (path, error), file=sys.stderr)
                else:
                    bad += 1
                    report(path, vendor, problems, kinds, rows)
            status(files[done] if done < total else path, force=bool(error or problems))
    finally:
        if pool:
            pool.shutdown()
        progress.clear()

    if args.csv:
        with open(args.csv, 'w', newline='', encoding='utf-8-sig') as fh:
            w = csv.writer(fh)
            w.writerow(['Path', 'MadeBy', 'Problem', 'Detail'])
            w.writerows(rows)

    summary = ', '.join('%s %d' % (k, v) for k, v in sorted(kinds.items()))
    print('\nChecked %d file(s) in %.1fs: %d OK, %d with problems, %d error(s).%s'
          % (total, time.perf_counter() - start, total - bad - errors, bad, errors,
             (' Problems: ' + summary + '.') if summary else ''), file=sys.stderr)
    if args.csv:
        print('Report written to %s' % args.csv, file=sys.stderr)
    return 1 if bad or errors else 0


if __name__ == '__main__':
    sys.exit(main())