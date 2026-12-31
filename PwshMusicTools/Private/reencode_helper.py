"""Tag work for Invoke-TrackReencode (PowerShell), done with mutagen.

usage: reencode_helper.py read|write JOB.json RESULT.json [CHECK_OGG.py]

read:  for each {damaged, source}: validate the damaged Opus file's tags, list
       how they differ from the source FLAC's, and estimate its bitrate.
write: for each {output, origin, damaged, source}: write the tags from the
       damaged file (origin 'damaged') or the source (origin 'source') onto
       the freshly encoded Opus file `output`, keeping only the encoder's own
       ENCODER / ENCODER_OPTIONS, then check the result: Ogg structure (with
       check_ogg.py when given), and duration against the source.

Results are JSON lists in job order: { ok, error, ... } per item. The helper
never touches any file other than `output` in write mode.
"""
import base64
import importlib.util
import json
import os
import sys

import mutagen
from mutagen.flac import FLAC, Picture
from mutagen.oggopus import OggOpus

SKIP_KEYS = {'ENCODER', 'ENCODER_OPTIONS'}
PICTURE_KEY = 'METADATA_BLOCK_PICTURE'
STANDARD_KBPS = [48, 64, 80, 96, 112, 128, 144, 160, 192, 224, 256, 320]
IMAGE_MAGIC = (b'\xff\xd8\xff', b'\x89PNG\r\n\x1a\n', b'GIF87a', b'GIF89a', b'BM', b'RIFF')


def image_ok(data):
    if data[:4] == b'RIFF':
        return data[8:12] == b'WEBP'
    return any(data.startswith(m) for m in IMAGE_MAGIC)


def fields_of(tags):
    """{UPPER KEY: [values]} in first-seen key order."""
    out = {}
    for k, v in tags:
        out.setdefault(k.upper(), []).append(v)
    return out


def validate(fields):
    """Problems with a tag set (empty list = valid)."""
    problems = []
    for k, vals in fields.items():
        if not k or any(ord(c) < 0x20 or ord(c) > 0x7D or c == '=' for c in k):
            problems.append('invalid field name %r' % k)
        for v in vals:
            if '\ufffd' in v:
                problems.append('%s is not valid UTF-8 text' % k)
                break
    for i, b64 in enumerate(fields.get(PICTURE_KEY, [])):
        try:
            pic = Picture(base64.b64decode(b64, validate=True))
        except Exception as e:  # noqa: BLE001 - any decode failure means a broken picture
            problems.append('picture %d cannot be read (%s)' % (i + 1, e))
            continue
        if not image_ok(pic.data):
            problems.append('picture %d is not a JPEG, PNG, GIF, BMP or WebP image' % (i + 1))
    return problems


def source_fields(path):
    """Fields of the source (FLAC, or anything mutagen reads), pictures as METADATA_BLOCK_PICTURE."""
    f = mutagen.File(path)
    if f is None:
        raise ValueError('mutagen cannot read %s' % path)
    fields = {}
    if f.tags is not None and hasattr(f.tags, 'vendor'):   # Vorbis comments (FLAC, Ogg)
        fields = fields_of(f.tags)
    if isinstance(f, FLAC):
        pics = [base64.b64encode(p.write()).decode('ascii') for p in f.pictures]
        if pics:
            fields[PICTURE_KEY] = pics
    return fields, f.info.length


def differences(damaged, source):
    """Short description of how the damaged file's tags differ from the source's."""
    out = []
    keys = [k for k in damaged if k not in SKIP_KEYS] + [k for k in source if k not in damaged and k not in SKIP_KEYS]
    for k in keys:
        a, b = damaged.get(k), source.get(k)
        if a == b:
            continue
        if k == PICTURE_KEY:
            out.append('pictures differ (%d vs %d on source)' % (len(a or []), len(b or [])))
        elif b is None:
            out.append('%s added (%s)' % (k, '; '.join(a)[:60]))
        elif a is None:
            out.append('%s not on damaged file (source: %s)' % (k, '; '.join(b)[:60]))
        else:
            out.append('%s: %s -> %s' % (k, '; '.join(b)[:40], '; '.join(a)[:40]))
    return out


def audio_bytes(path):
    """File size minus the Opus header pages (OpusHead, OpusTags), via raw page headers."""
    size = os.path.getsize(path)
    with open(path, 'rb') as fh:
        pos, packets = 0, 0
        while packets < 2:
            fh.seek(pos)
            hdr = fh.read(27)
            if len(hdr) < 27 or hdr[:4] != b'OggS':
                return size
            lacing = fh.read(hdr[26])
            packets += sum(1 for L in lacing if L < 255)
            pos += 27 + len(lacing) + sum(lacing)
    return size - pos


def estimate_kbps(path, length):
    if not length or length <= 0:
        return None
    raw = audio_bytes(path) * 8 / length / 1000.0
    return min(STANDARD_KBPS, key=lambda s: abs(s - raw))


def read_item(item):
    res = {'ok': True, 'error': None, 'tagsValid': False, 'tagProblems': [], 'differences': [],
           'bitrate': None, 'fieldCount': 0}
    try:
        _, src_len = source_fields(item['source'])
    except Exception as e:  # noqa: BLE001
        return dict(res, ok=False, error='source: %s: %s' % (type(e).__name__, e))
    if not os.path.isfile(item['damaged']):
        res['tagProblems'] = ['damaged file not found']
        return res
    try:
        d = OggOpus(item['damaged'])
    except Exception as e:  # noqa: BLE001
        res['tagProblems'] = ['tags cannot be read (%s: %s)' % (type(e).__name__, e)]
        return res
    fields = fields_of(d.tags)
    res['fieldCount'] = len(fields)
    res['tagProblems'] = validate(fields)
    res['tagsValid'] = not res['tagProblems']
    try:
        src, _ = source_fields(item['source'])
        res['differences'] = differences(fields, src)
    except Exception as e:  # noqa: BLE001
        res['differences'] = ['source tags cannot be read (%s)' % e]
    try:
        res['bitrate'] = estimate_kbps(item['damaged'], d.info.length)
    except Exception:  # noqa: BLE001
        res['bitrate'] = None
    return res


def load_checker(path):
    if not path or not os.path.isfile(path):
        return None
    spec = importlib.util.spec_from_file_location('check_ogg', path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def write_item(item, checker):
    res = {'ok': False, 'error': None, 'problems': [], 'duration': None, 'sourceDuration': None, 'fieldCount': 0}
    try:
        if item['origin'] == 'damaged':
            fields = fields_of(OggOpus(item['damaged']).tags)
        else:
            fields, _ = source_fields(item['source'])
        _, src_len = source_fields(item['source'])
        out = OggOpus(item['output'])
        keep = {k: v for k, v in fields_of(out.tags).items() if k in SKIP_KEYS}
        out.tags.clear()
        for k, vals in keep.items():
            out.tags[k] = vals
        for k, vals in fields.items():
            if k not in SKIP_KEYS:
                out.tags[k] = vals
        out.save()
        res['fieldCount'] = len([k for k in fields if k not in SKIP_KEYS])

        check = OggOpus(item['output'])
        res['duration'] = round(check.info.length, 3)
        res['sourceDuration'] = round(src_len, 3)
        if abs(check.info.length - src_len) > 0.25:
            res['problems'].append('duration %.2f s differs from the source (%.2f s)' % (check.info.length, src_len))
        if checker is not None:
            _, _, problems, error = checker.check_file(item['output'])
            if error:
                res['problems'].append('structure check failed: %s' % error)
            res['problems'] += ['%s: %s' % (k, d) for k, d in problems]
        res['ok'] = not res['problems']
    except Exception as e:  # noqa: BLE001
        res['error'] = '%s: %s' % (type(e).__name__, e)
    return res


def main():
    mode, job, result = sys.argv[1], sys.argv[2], sys.argv[3]
    checker = load_checker(sys.argv[4] if len(sys.argv) > 4 else None)
    with open(job, encoding='utf-8') as fh:
        items = json.load(fh)
    if mode == 'read':
        out = [read_item(i) for i in items]
    elif mode == 'write':
        out = [write_item(i, checker) for i in items]
    else:
        raise SystemExit('unknown mode %s' % mode)
    with open(result, 'w', encoding='utf-8') as fh:
        json.dump(out, fh)


if __name__ == '__main__':
    main()
