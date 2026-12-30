#!/usr/bin/env python3
"""
update_audio_tag.py - a native Python (mutagen) version of Update-AudioTag.

Cleans up audio file tags. Each fix is opt-in; give at least one option.

  Years (--fix-years)
      Year and original-year tags holding several years, extra spaces, or no
      valid year are cleaned up. The tag is split into entries at '/', '\\',
      ';', ',' and '-' (not inside a valid date), each entry is trimmed, and
      the oldest entry is kept exactly as written:
        '1991/1991', '1991\\1991', '1991\\\\1991', '1991-1991' -> '1991';
        '1979; 2006' -> '1979'
        ' 1991 ' -> '1991';  '0000/1991' -> '1991'
      A tag with no valid year at all ('0000', '91', 'unknown') is removed.
      Dates are never rewritten by this option: '1991-05-12' is left as it is,
      and '1991-05-12/1993' keeps '1991-05-12'. Valid years run from 1000 to
      next year.

  Dates (--strip-dates)
      Every valid date in a year tag is replaced by its year:
        '1991-05-12', '1991-05-12T10:30', '19910512', '1991-05', '01-1991',
        '05/1991', '12.05.1991', '1991/05/12' -> '1991'
      Nothing else is changed. With --fix-years too, dates are stripped first,
      so '1991-05-12/1993' becomes '1991'.

  Tags checked by both:
        ID3v2 (MP3, WAV, AIFF)   : TDRC, TYER, TDOR, TORY
        Xiph (FLAC, Ogg, Opus)   : DATE, YEAR, ORIGINALDATE, ORIGINALYEAR
        APEv2 (APE, WavPack)     : Year, Original Year
        ASF (WMA)                : WM/Year, WM/OriginalReleaseYear
        MP4 (M4A)                : (c)day

  Ratings (--remove-rating)
      ID3v2 POPM frames (a frame that also holds a play count is kept with
      rating 0) and TXXX rating frames; Xiph/APE RATING and FMPS_RATING fields;
      WMA WM/SharedUserRating; MP4 rate atom and ----:com.apple.iTunes:RATING.

  Broken Ogg pages (--fix-ogg)
      Repairs Ogg/Opus files that TagLib# saved with a header page missing its
      end-of-packet segment, which TagLib# can then no longer read ("Value
      cannot be null. (Parameter 'data')"). Only that page changes; the audio
      is untouched.

Previews by default; add --apply to change files. Only files that need a fix
are rewritten. ID3v2 tags are saved in their own version (v2.3 or v2.4), and
frames that are not changed keep their exact text.

Examples:
    python update_audio_tag.py "D:\\Music" --recurse --fix-years
    python update_audio_tag.py "D:\\Incoming\\Album" --fix-years --strip-dates --remove-rating --apply
    python update_audio_tag.py "D:\\Music" --recurse --fix-ogg --apply
"""
import argparse
import datetime
import io
import os
import re
import sys
import time
from concurrent.futures import ProcessPoolExecutor

import mutagen
from mutagen.aiff import AIFF
from mutagen.apev2 import APEv2File
from mutagen.asf import ASF
from mutagen.id3 import ID3, Frames, ID3NoHeaderError, TextFrame
from mutagen.mp4 import MP4
from mutagen.wave import WAVE

AUDIO_EXT = {'.mp3', '.flac', '.opus', '.ogg', '.oga', '.m4a', '.aac', '.wav',
             '.wma', '.ape', '.wv', '.aiff', '.aif', '.alac', '.mka'}
# Formats whose tags are ID3v2; None means a bare ID3 tag at the start (MP3).
ID3_TYPES = {'.mp3': None, '.wav': WAVE, '.aiff': AIFF, '.aif': AIFF}

RATING = re.compile(r'^(?:rating(?:[ :_\-].*)?|fmps_rating.*|wm/shareduserrating)$', re.I)
MIN_YEAR, MAX_YEAR = 1000, datetime.date.today().year + 1

ID3_YEAR_IDS = ('TDRC', 'TYER', 'TDOR', 'TORY')
XIPH_YEAR_KEYS = ('date', 'year', 'originaldate', 'originalyear')
APE_YEAR_KEYS = ('year', 'original year')
ASF_YEAR_KEYS = ('WM/Year', 'WM/OriginalReleaseYear')
MP4_DAY = '\xa9day'
MP4_ITUNES = '----:com.apple.iTunes:'

# mutagen parses ID3 date frames into timestamps and loses text it cannot parse
# ('1991\\1991' and '1979; 2006' both read as ''). To see the raw text, read the
# year frames as plain text frames, with no v2.3 -> v2.4 translation.
RAW_FRAMES = dict(Frames)
RAW_FRAMES.update({fid: type(fid, (TextFrame,), {}) for fid in ID3_YEAR_IDS})


# ------------------------------------------------------------- years --------

# A date somewhere in a string. Which part is the year depends on the form.
DATE = re.compile(r'''(?<!\d)(?:
      (?P<y1>\d{4})-(?P<m1>\d{1,2})-(?P<d1>\d{1,2})          # 1991-05-12, optionally with a time
          (?:T\d{2}(?::\d{2}){0,2}|\ \d{2}:\d{2}(?::\d{2})?)?
    | (?P<y2>\d{4})[/.](?P<m2>\d{1,2})[/.](?P<d2>\d{1,2})    # 1991/05/12, 1991.05.12
    | (?P<a3>\d{1,2})[-/.](?P<b3>\d{1,2})[-/.](?P<y3>\d{4})  # 12.05.1991, 05/12/1991
    | (?P<y4>\d{4})(?P<m4>\d{2})(?P<d4>\d{2})                # 19910512
    | (?P<m5>\d{1,2})[-/.](?P<y5>\d{4})                      # 01-1991, 05/1991
    | (?P<y6>\d{4})-(?P<m6>\d{1,2})                          # 1991-05
)(?!\d)''', re.X)
# Between entries; ignored inside a valid date, so '1991-05-12' stays one entry.
SEPARATOR = re.compile(r'[/\\;,\-]+')
FOUR_DIGITS = re.compile(r'(?<!\d)\d{4}(?!\d)')


def valid_year(y):
    return MIN_YEAR <= y <= MAX_YEAR


def date_year(m):
    """The year of a DATE match, or None when it is not a real date."""
    g = m.groupdict()
    if g['y3']:   # day and month in either order
        a, b, y = int(g['a3']), int(g['b3']), int(g['y3'])
        ok = 1 <= a <= 31 and 1 <= b <= 31 and min(a, b) <= 12
    else:
        n = next(i for i in (1, 2, 4, 5, 6) if g['y%d' % i])
        y, month = int(g['y%d' % n]), int(g['m%d' % n])
        day = int(g['d%d' % n]) if g.get('d%d' % n) else 1
        ok = 1 <= month <= 12 and 1 <= day <= 31
    return y if ok and valid_year(y) else None


def split_entries(value):
    """Entries of one tag value, split at / \\ ; , - outside of any date, trimmed."""
    spans = [m.span() for m in DATE.finditer(value) if date_year(m)]
    entries, start = [], 0
    for s in SEPARATOR.finditer(value):
        if any(a <= s.start() < b for a, b in spans):
            continue
        entries.append(value[start:s.start()])
        start = s.end()
    entries.append(value[start:])
    return [e.strip() for e in entries if e.strip()]


def entry_year(entry):
    """The year an entry stands for: a plain year, a date's year, or the oldest
    valid four-digit year inside other text. None when it has no valid year."""
    m = DATE.fullmatch(entry)
    if m and date_year(m):
        return date_year(m)
    years = [int(x) for x in FOUR_DIGITS.findall(entry) if valid_year(int(x))]
    return min(years) if years else None


def clean_year(values, fix_years, strip_dates):
    """(changed, new values or None to remove the tag)."""
    old = [str(v) for v in values]
    new = old
    if strip_dates:
        new = [DATE.sub(lambda m: str(date_year(m)) if date_year(m) else m.group(0), v) for v in new]
    if fix_years:
        entries = [e for v in new for e in split_entries(v)]
        if not entries:
            return False, old            # only blank values: leave alone
        dated = [(entry_year(e), i, e) for i, e in enumerate(entries)]
        dated = [d for d in dated if d[0] is not None]
        if not dated:
            return True, None
        new = [min(dated)[2]]            # oldest, first one on a tie, as written
    if new == old:
        return False, old
    return True, new


def describe(label, old, new):
    shown = '(removed)' if new is None else "'%s'" % '/'.join(new)
    return "%s: '%s' -> %s" % (label, '/'.join(str(v) for v in old), shown)


# ---------------------------------------------------------------- ID3 -------

def id3_ratings(tags, apply):
    found = []
    for f in list(tags.getall('POPM')):
        if not f.rating:
            continue  # already unrated
        found.append('Rating removed: ID3v2 POPM (%s) = %d' % (f.email, f.rating))
        if apply:
            if getattr(f, 'count', 0):
                f.rating = 0
            else:
                del tags[f.HashKey]
    for f in list(tags.getall('TXXX')):
        if RATING.match(f.desc):
            found.append('Rating removed: ID3v2 TXXX:%s = %s' % (f.desc, '; '.join(map(str, f.text))))
            if apply:
                del tags[f.HashKey]
    return found


def process_id3(path, cls, opts):
    # Read with the year frames as plain text and no version translation. The
    # same objects are edited and saved, so frames that are not changed keep
    # their exact text and the tag keeps its own ID3v2 version.
    if cls is None:   # MP3: a bare ID3 tag, so the audio stream is never parsed
        try:
            tags = ID3(path, known_frames=RAW_FRAMES, translate=False)
        except ID3NoHeaderError:
            return []
        save = lambda v: tags.save(path, v2_version=v, v23_sep=None)
    else:             # WAV/AIFF keep ID3 inside a chunk
        f = cls(path, known_frames=RAW_FRAMES, translate=False)
        tags = f.tags
        if tags is None:
            return []
        save = lambda v: f.save(v2_version=v, v23_sep=None)
    if tags.version[1] < 3:
        return None   # ID3v2.2: mutagen cannot write it back

    changes, edits = [], []
    if opts.fix_years or opts.strip_dates:
        for fid in ID3_YEAR_IDS:
            for fr in tags.getall(fid):
                changed, new = clean_year(fr.text, opts.fix_years, opts.strip_dates)
                if changed:
                    changes.append(describe('ID3v2 ' + fid, fr.text, new))
                    edits.append((fr, new))
    if opts.remove_rating:
        changes += id3_ratings(tags, apply=False)
    if not changes or not opts.apply:
        return changes

    for fr, new in edits:
        if new is None:
            del tags[fr.HashKey]
        else:
            fr.text = new
    if opts.remove_rating:
        id3_ratings(tags, apply=True)
    save(tags.version[1])
    return changes


# ------------------------------------------------- other tag formats --------

def process_other(path, opts):
    f = mutagen.File(path)
    if f is None or f.tags is None:
        return None  # not a supported/tagged file
    tags = f.tags
    changes = []
    edits = []  # (key, new values or None to delete)
    years = opts.fix_years or opts.strip_dates

    def check_year(label, key, values):
        changed, new = clean_year(values, opts.fix_years, opts.strip_dates)
        if changed:
            changes.append(describe(label, values, new))
            edits.append((key, new))

    if isinstance(f, MP4):
        if years and MP4_DAY in tags:
            check_year('MP4 (c)day', MP4_DAY, list(tags[MP4_DAY]))
        if opts.remove_rating:
            for k in list(tags.keys()):
                name = k[len(MP4_ITUNES):] if k.startswith(MP4_ITUNES) else None
                if k == 'rate' or (name is not None and RATING.match(name)):
                    changes.append('Rating removed: MP4 %s' % k)
                    edits.append((k, None))
    elif isinstance(f, ASF):
        if years:
            for k in ASF_YEAR_KEYS:
                if k in tags:
                    check_year('ASF ' + k, k, [str(v) for v in tags[k]])
        if opts.remove_rating:
            for k in list(tags.keys()):
                if RATING.match(k):
                    changes.append('Rating removed: ASF %s' % k)
                    edits.append((k, None))
    elif isinstance(f, APEv2File):
        for k in list(tags.keys()):
            if years and k.lower() in APE_YEAR_KEYS:
                check_year('APE ' + k, k, list(tags[k]))
            elif opts.remove_rating and RATING.match(k):
                changes.append('Rating removed: APE %s = %s' % (k, tags[k]))
                edits.append((k, None))
    elif hasattr(tags, 'vendor'):  # Xiph comment (FLAC, Ogg Vorbis/Opus/FLAC/Speex)
        for k in sorted(set(k.lower() for k in tags.keys())):
            if years and k in XIPH_YEAR_KEYS:
                # Upper-case key so a rewritten field keeps the usual DATE/YEAR form.
                check_year('Xiph ' + k.upper(), k.upper(), list(tags[k]))
            elif opts.remove_rating and RATING.match(k):
                changes.append('Rating removed: Xiph %s = %s' % (k.upper(), '; '.join(tags[k])))
                edits.append((k, None))
    else:
        return None  # e.g. raw AAC: no tag format handled here

    if changes and opts.apply:
        for k, new in edits:
            if new is None:
                if k in tags:
                    del tags[k]
            else:
                tags[k] = new
        f.save()
    return changes


# ------------------------------------------------- Ogg page repair ----------
#
# TagLib# (used by the PowerShell module) has a bug: when the last packet on an
# Ogg page is an exact multiple of 255 bytes it leaves out the closing
# zero-length segment, so the page claims the packet continues when it does
# not. TagLib# then cannot read the file again ("Value cannot be null.
# (Parameter 'data')"). An Opus tag packet sits alone on its page, so about one
# TagLib# save in 255 breaks an Opus file. --fix-ogg finds and repairs these.

def find_broken_ogg_pages(path):
    """Offsets of header pages whose last segment is 255 while that stream's
    next page is not marked as continuing a packet. [] for non-Ogg files.
    Stops at the first audio page (granule position other than 0 or -1)."""
    broken, last = [], {}
    with open(path, 'rb') as fh:
        pos = 0
        while True:
            fh.seek(pos)
            hdr = fh.read(27)
            if len(hdr) < 27 or hdr[:4] != b'OggS':
                break
            flags = hdr[5]
            granule = int.from_bytes(hdr[6:14], 'little', signed=True)
            serial = int.from_bytes(hdr[14:18], 'little')
            nseg = hdr[26]
            lacing = fh.read(nseg)
            if len(lacing) < nseg:
                break
            prev = last.get(serial)
            if prev and prev[1] == 255 and not (flags & 0x01):
                broken.append(prev[0])
            last[serial] = (pos, lacing[-1] if nseg else -1)
            pos += 27 + nseg + sum(lacing)
            if granule not in (0, -1):
                break
    return broken


def repair_ogg_pages(path, offsets):
    """Rewrite each page at the given offsets with its closing segment added
    (mutagen recomputes the CRC). Returns the number of pages fixed."""
    from mutagen.ogg import OggPage
    with open(path, 'rb') as fh:
        data = fh.read()
    parts, copied, fixed = [], 0, 0
    for off in sorted(offsets):
        if data[off + 26] >= 255:
            print('WARNING %s: page at byte %d has 255 segments and cannot be repaired in place'
                  % (path, off), file=sys.stderr)
            continue
        page = OggPage(io.BytesIO(data[off:off + 27 + 255 + 255 * 255]))   # max page size
        old_size = page.size
        page.complete = True
        parts += [data[copied:off], page.write()]
        copied = off + old_size
        fixed += 1
    if not fixed:
        return 0
    parts.append(data[copied:])
    tmp = path + '.oggfix.tmp'
    try:
        with open(tmp, 'wb') as fh:
            fh.write(b''.join(parts))
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)
    return fixed


# ------------------------------------------------------------ driver --------

def process_file(path, opts):
    """(path, changes or None if unsupported, error text or None)."""
    try:
        ogg_changes = []
        if opts.fix_ogg:
            broken = find_broken_ogg_pages(path)
            if broken:
                ogg_changes = ['Ogg: header page at byte %d is missing its end-of-packet segment '
                               '(TagLib# cannot read this file) -> add it' % off for off in broken]
                if opts.apply:
                    repair_ogg_pages(path, broken)   # before the tags are written
        changes = None
        if opts.fix_years or opts.strip_dates or opts.remove_rating:
            ext = os.path.splitext(path)[1].lower()
            if ext in ID3_TYPES:
                changes = process_id3(path, ID3_TYPES[ext], opts)
            else:
                changes = process_other(path, opts)
        elif opts.fix_ogg:
            changes = []
        if ogg_changes:
            changes = ogg_changes + (changes or [])
        return path, changes, None
    except Exception as e:  # report and carry on
        return path, None, '%s: %s' % (type(e).__name__, e)


def find_files(paths, recurse):
    seen, out = set(), []
    for p in paths:
        if os.path.isfile(p):
            candidates = [p]
        elif os.path.isdir(p):
            if recurse:
                candidates = [os.path.join(d, n) for d, _, names in os.walk(p) for n in names]
            else:
                candidates = [os.path.join(p, n) for n in os.listdir(p)]
            candidates = [c for c in candidates
                          if os.path.isfile(c) and os.path.splitext(c)[1].lower() in AUDIO_EXT]
        else:
            print('Path not found: %s' % p, file=sys.stderr)
            continue
        for c in candidates:
            full = os.path.abspath(c)
            if full.lower() not in seen:
                seen.add(full.lower())
                out.append(full)
    return sorted(out, key=str.lower)


def main(argv=None):
    ap = argparse.ArgumentParser(description='Clean up audio tags: years, dates, ratings, broken Ogg pages.')
    ap.add_argument('paths', nargs='+', help='audio files and/or folders')
    ap.add_argument('-r', '--recurse', action='store_true', help='also search sub-folders')
    ap.add_argument('--fix-years', action='store_true',
                    help='fix year tags with several years, extra spaces or no valid year (dates are left alone)')
    ap.add_argument('--strip-dates', action='store_true',
                    help="replace dates in year tags with their year ('1991-05-12' -> '1991')")
    ap.add_argument('--remove-rating', action='store_true', help='strip song ratings')
    ap.add_argument('--fix-ogg', action='store_true',
                    help='repair Ogg/Opus files broken by TagLib# (missing end-of-packet segment)')
    ap.add_argument('--apply', action='store_true', help='change the files (default: preview only)')
    # One process by default: on Windows each worker must start Python and
    # import mutagen, which cost more than it saved in testing.
    ap.add_argument('-j', '--jobs', type=int, default=1,
                    help='worker processes (default 1; 0 = one per CPU). May help on slow or network drives.')
    args = ap.parse_args(argv)
    if not (args.fix_years or args.strip_dates or args.remove_rating or args.fix_ogg):
        ap.error('nothing to do: give --fix-years, --strip-dates, --remove-rating and/or --fix-ogg')

    start = time.perf_counter()
    files = find_files(args.paths, args.recurse)
    jobs = args.jobs if args.jobs > 0 else (os.cpu_count() or 1)
    jobs = max(1, min(jobs, len(files)))

    if jobs == 1:
        results = [process_file(f, args) for f in files]
    else:
        with ProcessPoolExecutor(max_workers=jobs) as pool:
            results = list(pool.map(process_file, files, [args] * len(files), chunksize=16))

    needing = errors = unsupported = 0
    for path, changes, error in results:
        if error:
            errors += 1
            print('ERROR %s\n    %s' % (path, error), file=sys.stderr)
        elif changes is None:
            unsupported += 1
        elif changes:
            needing += 1
            print(path)
            for c in changes:
                print('    ' + c)

    mode = 'Updated' if args.apply else 'Would update'
    print('\nChecked %d file(s) in %.1fs. %s: %d. Unsupported/untagged: %d. Errors: %d.'
          % (len(files), time.perf_counter() - start, mode, needing, unsupported, errors), file=sys.stderr)
    if needing and not args.apply:
        print('Nothing was written. Run again with --apply to make these changes.', file=sys.stderr)
    return 1 if errors else 0


if __name__ == '__main__':
    sys.exit(main())
