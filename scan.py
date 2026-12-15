#!/usr/bin/python3
"""Read-only inspection of incoming WAV, WAV folder and multitrack ZIP metadata."""
import json
import os
import re
import stat
import struct
import sys
import unicodedata
import zipfile
import zlib

MIB = 1024 * 1024
MAX_MEMBERS = 2048
MAX_TRACKS = 128
MAX_SCAN = 16 * MIB
MAX_EXPANDED = 2048 * MIB
NUMBERED = re.compile(r"^\d{1,4}[ ._\-]+.+\.(?:wav|wave|bwf|rf64|bw64)$", re.I)
AUDIO = re.compile(r"\.(?:wav|wave|bwf|rf64|bw64)$", re.I)
TECHNICAL = {b'fact', b'cue ', b'smpl', b'peak', b'inst', b'chna', b'dbmd',
             b'levl', b'acid', b'plst', b'pad ', b'junk'}
METADATA = {b'list', b'info', b'ixml', b'bext', b'_pmx', b'id3 ', b'xmp ', b'cart',
            b'axml', b'icmt', b'isft', b'xml ', b'disp', b'jumb', b'uuid', b'c2pa'}
READ_ONLY = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK


class Retry(Exception):
    pass


class Partial(Exception):
    pass


def safe_name(s):
    # Display basenames only. Do not carry through any file metadata or paths.
    return ''.join(c if not unicodedata.category(c).startswith('C') else '_' for c in s)[:240]


def report(status='ignore', title='', entries=None, message=''):
    entries = entries or []
    return dict(status=status, title=safe_name(title), count=len(entries),
                studioCount=sum(e['studio'] for e in entries),
                credentialCount=sum(e['credential'] for e in entries),
                markerCount=sum(e['marker'] for e in entries),
                entries=entries, message=message)


def identity(st):
    return st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns


def open_path(path):
    # Reject symlink components, except the standard macOS root aliases.
    if '\0' in path or '..' in path.split('/'):
        return None
    path = os.path.abspath(path)
    if sys.platform == 'darwin' and path.startswith(('/tmp/', '/var/')):
        path = '/private' + path
    parts = [p for p in path.split('/') if p]
    if not parts:
        return None
    fd = os.open('/', READ_ONLY | os.O_DIRECTORY)
    try:
        for p in parts[:-1]:
            child = os.open(p, READ_ONLY | os.O_DIRECTORY, dir_fd=fd)
            os.close(fd)
            fd = child
        leaf = parts[-1]
        st = os.stat(leaf, dir_fd=fd, follow_symlinks=False)
        if stat.S_ISDIR(st.st_mode):
            return os.open(leaf, READ_ONLY | os.O_DIRECTORY, dir_fd=fd)
        if stat.S_ISREG(st.st_mode) and (AUDIO.search(leaf) or leaf.lower().endswith('.zip')):
            return os.open(leaf, READ_ONLY, dir_fd=fd)
        return None
    finally:
        os.close(fd)


class Scan:
    def __init__(self):
        self.tracks = []
        self.extra_credentials = []
        self.expanded = 0
        self.budget = 64 * MIB
        self.partial = False

    def inspect(self, fp, name, size, archive=False, include_all=False):
        row = dict(name=safe_name(name), studio=False, credential=False, marker=False, notes=[])
        notes = row['notes']
        recognized = include_all
        pos = 0
        meta_left = MAX_SCAN

        def read(n):
            nonlocal pos
            if n < 0 or n > MAX_SCAN or pos + n > size:
                raise Retry()
            if archive:
                self.expanded += n
                if self.expanded > MAX_EXPANDED:
                    raise Partial()
            chunk = fp.read(n)
            if len(chunk) != n:
                raise Retry()
            pos += n
            return chunk

        def skip(n):
            nonlocal pos
            if n < 0 or pos + n > size:
                raise Retry()
            if not archive:
                fp.seek(n, 1)
                pos += n
            else:
                while n:
                    n -= len(read(min(n, 256 * 1024)))

        def metadata(code, length):
            nonlocal recognized, meta_left
            if code == b'c2pa':
                row['credential'] = True
                notes.append('Embedded C2PA credentials. Signature unverified.')
            n = min(length, meta_left, self.budget)
            v = read(n).lower().replace(b'\x00', b'')
            self.budget -= n
            meta_left -= n
            if b'made with suno studio' in v:
                recognized = row['studio'] = True
                notes.append('Suno Studio export comment.')
            elif b'made with suno' in v:
                recognized = True
                notes.append('Suno export comment.')
            elif (b'com.suno.provenance' in v or b'suno c2pa' in v
                  or b'suno, inc.' in v or b'suno content credentials' in v):
                recognized = True
                notes.append('Suno reference in credentials.')
            if b'compositewithtrainedalgorithmicmedia' in v:
                recognized = row['marker'] = True
                notes.append('AI editing source marker.')
            if b'trainedalgorithmicmedia' in v.replace(b'compositewithtrainedalgorithmicmedia', b''):
                recognized = row['marker'] = True
                notes.append('Generative AI source marker.')
            if re.search(rb'\b(?:ai[-_ ]generated|generated (?:with|by) ai|created using generative ai)\b', v):
                recognized = row['marker'] = True
                notes.append('Possible AI generation label. Check context.')
            if n < length:
                raise Partial()

        try:
            kind, length, magic = struct.unpack('<4sI4s', read(12))
            if kind not in (b'RIFF', b'BW64', b'RF64') or magic != b'WAVE':
                return
            data_size = None
            seen_data = seen_fmt = False
            end = length + 8 if kind == b'RIFF' else size
            if end > size:
                raise Retry()
            if end != size:
                self.partial = True
            for _ in range(2048):
                if pos == end:
                    break
                if pos + 8 > end:
                    raise Partial()
                code, n = struct.unpack('<4sI', read(8))
                code = code.lower()
                if n == 0xffffffff:
                    if code != b'data' or data_size is None:
                        raise Partial()
                    n = data_size
                if pos + n > end:
                    raise Retry()
                if code == b'ds64' and kind != b'RIFF':
                    if n < 28:
                        raise Partial()
                    riff_size, data_size = struct.unpack('<QQ', read(16))
                    if riff_size + 8 > size:
                        raise Retry()
                    if riff_size + 8 != size:
                        self.partial = True
                    skip(n - 16)
                elif code == b'data':
                    if seen_data:
                        raise Partial()
                    seen_data = n > 0
                    if 'sampleRate' in row and n % align == 0:
                        row['frames'] = n // align
                    # Do not inflate audio merely to skip a final data chunk.
                    # This is a metadata check, not an archive integrity test.
                    if archive and n > MIB and pos + n + (n & 1) == end:
                        pos = end
                        break
                    skip(n)
                elif code == b'fmt ':
                    if n < 16 or seen_fmt:
                        raise Partial()
                    seen_fmt = True
                    fmt = read(min(n, 40))
                    codec, channels, hz, _, align, bits = struct.unpack_from('<HHIIHH', fmt)
                    if codec == 65534 and len(fmt) == 40:
                        codec = struct.unpack_from('<I',fmt,24)[0]
                    if codec in (1, 3) and hz > 0 and align and channels > 0:
                        row.update(channels=channels, sampleRate=hz, bits=bits,
                                   encoding='Float' if codec == 3 else 'PCM')
                    skip(n-len(fmt))
                elif code in TECHNICAL:
                    skip(n)
                else:
                    if code not in METADATA:
                        self.partial = True
                    metadata(code, n)
                if n & 1:
                    if pos == end:
                        raise Partial()
                    skip(1)
            if pos != end or not seen_fmt or not seen_data or (kind != b'RIFF' and data_size is None):
                raise Partial()
        except Partial:
            self.partial = True
            notes.append('Metadata check incomplete.')
        if recognized:
            row['notes'] = list(dict.fromkeys(notes))
            self.tracks.append(row)
        elif row['credential']:
            # Surface unmarked credentials in mixed sets without enrolling
            # unrelated recordings as automatic Studio exports.
            self.extra_credentials.append(row)

    def folder(self, fd):
        names = []
        with os.scandir(fd) as it:
            for i, entry in enumerate(it):
                if i >= MAX_MEMBERS:
                    self.partial = True
                    break
                if NUMBERED.fullmatch(entry.name) and entry.is_file(follow_symlinks=False):
                    names.append(entry.name)
        if len(names) > MAX_TRACKS:
            self.partial = True
        for name in sorted(names)[:MAX_TRACKS]:
            with os.fdopen(os.open(name, READ_ONLY, dir_fd=fd), 'rb') as fp:
                st = os.fstat(fp.fileno())
                if stat.S_ISREG(st.st_mode):
                    self.inspect(fp, name, st.st_size)
                    if identity(st) != identity(os.fstat(fp.fileno())):
                        raise Retry()

    def archive(self, fp):
        # Bound central directory allocation before Python's ZipFile loads it.
        eocd = zipfile._EndRecData(fp)
        if not eocd:
            raise Retry()
        if eocd[4] > MAX_MEMBERS or eocd[5] > 2 * MIB:
            return
        with zipfile.ZipFile(fp, 'r') as z:
            seen = set()
            for zi in z.infolist():
                parts = zi.orig_filename.replace('\\', '/').split('/')
                name = parts[-1]
                if (not NUMBERED.fullmatch(name) or len(parts) > 4 or
                        any(not item or item.startswith('.') or item=='__MACOSX'
                            or ':' in item or '\0' in item for item in parts)):
                    continue
                mode = zi.external_attr >> 16
                if stat.S_IFMT(mode) not in (0, stat.S_IFREG) or zi.is_dir():
                    continue
                if len(seen) >= MAX_TRACKS:
                    self.partial = True
                    break
                if (name in seen or zi.flag_bits & 1 or zi.file_size > 4096*MIB or
                        zi.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED)):
                    self.partial = True
                    continue
                seen.add(name)
                with z.open(zi, 'r') as member:
                    self.inspect(member, name, zi.file_size, archive=True)

    def finish(self, title):
        if not self.tracks:
            return report()
        self.tracks.extend(self.extra_credentials)
        self.extra_credentials.clear()
        self.tracks.sort(key=lambda t: int(re.match(r'^\d+',t['name'])[0])
                         if re.match(r'^\d{1,4}\D',t['name']) else 0)
        flagged = any(t['credential'] or t['marker'] for t in self.tracks)
        if self.partial:
            return report('review', title, self.tracks, 'Partial scan. Review the source files before import.')
        if flagged:
            return report('review', title, self.tracks, 'Review the detected credentials or source markers.')
        return report('ok', title, self.tracks, 'Export notes only. No matching AI source markers found.')


def scan(path):
    title = os.path.basename(path.rstrip('/'))
    try:
        fd = open_path(path)
        if fd is None:
            return report()
        try:
            state = os.fstat(fd)
            s = Scan()
            if stat.S_ISDIR(state.st_mode):
                s.folder(fd)
            elif stat.S_ISREG(state.st_mode):
                with os.fdopen(fd, 'rb', closefd=False) as fp:
                    if title.lower().endswith('.zip'):
                        s.archive(fp)
                    else:
                        s.inspect(fp, title, state.st_size)
            if identity(state) != identity(os.fstat(fd)):
                raise Retry()
            return s.finish(title)
        finally:
            os.close(fd)
    except (NotADirectoryError, IsADirectoryError):
        return report()
    except (Retry, OSError, ValueError, EOFError, RuntimeError, struct.error, zlib.error,
            zipfile.BadZipFile, zipfile.LargeZipFile):
        return report('retry', title, message='File unreadable or still downloading. Try again shortly.')


if __name__ == '__main__':
    try:
        result = scan(sys.argv[1]) if len(sys.argv) == 2 else report()
    except Exception:
        # Avoid leaking filesystem details to logs on unexpected parsing errors.
        result = report('retry', message='Could not complete this check.')
    print(json.dumps(result, ensure_ascii=True, separators=(',', ':')))
