"""Prepare non-destructive import copies of numbered Studio multitracks.
Never operate on releases, ADM, credentials or structured source declarations.
Only exact, known plain INFO fields in an ordinary Studio export can be changed.
"""
import contextlib
import ctypes
import hashlib
import os
import re
import stat
import struct
import secrets
import unicodedata
import zipfile
from pathlib import Path

import scan

OUTBOX = 'FOI Resolve'
MIB = 1 << 20
MAX_TOTAL = 12 * 1024 * MIB
MAX_ONE = 2 * 1024 * MIB
MAX_TEXT = 4 * MIB
STUDIO = re.compile(rb'made with suno studio(?:\s*;\s*(?:created|project|id|version)=[-A-Za-z0-9_.+:/=@%]+)*\s*;?', re.I)
LABEL = re.compile(rb'(?:ai[-_ ]generated|(?:generated (?:with|by) ai)|created using generative ai)(?:\s*[:=]\s*(?:true|yes|1))?', re.I)
SENSITIVE = re.compile(rb'suno|trainedalgorithmicmedia|digital[ _-]*source[ _-]*type|c2pa|jumbf|content credentials|ai[ _-]*(?:generated|assisted|generation)|generated (?:by|with) ai|generative ai', re.I)


class Review(Exception):
    """A nonstandard export is always retained for manual review."""


def must(ok, why='Unrecognized WAV structure. Review the original export.'):
    if not ok:
        raise Review(why)


def exact(src, n):
    b=src.read(n)
    must(len(b)==n,'Incomplete WAV data. Check the downloaded archive.')
    return b


def inspect_info(data):
    if data[:4]!=b'INFO':
        must(not SENSITIVE.search(data.replace(b'\0',b'')),'Unrecognized metadata. Review the export.')
        return data,0,0
    p=4
    keep=[data[:4]]
    comments=labels=0
    while p<len(data):
        must(p+8<=len(data))
        key,n=struct.unpack_from('<4sI',data,p)
        end=p+8+n+(n%2)
        must(end<=len(data))
        value=data[p+8:p+8+n].rstrip(b'\0').strip()
        if key==b'ICMT' and STUDIO.fullmatch(value):
            comments+=1
        elif key in (b'ICMT', b'ISFT') and value.lower()==b'suno studio':
            comments+=1
        elif key in (b'ICMT', b'IKEY') and LABEL.fullmatch(value):
            labels+=1
        else:
            must(not SENSITIVE.search(value.replace(b'\0',b'')), 'Nonstandard source or credit field. No fields were removed.')
            keep.append(data[p:end])
        p=end
    return (b''.join(keep) if len(keep)>1 else b''),comments,labels


def transfer_audio(src, out, n):
    h=hashlib.sha256()
    while n:
        piece=exact(src, min(n, 1024*1024))
        h.update(piece)
        if out is not None:out.write(piece)
        n-=len(piece)
    return h.digest()


def audio_format(fmt, allow_wide=False):
    must(len(fmt) >= 16, 'Incomplete WAV format header.')
    codec, channels, hz, bytes_per_sec, align, bits = struct.unpack_from('<HHIIHH', fmt)
    must(0 < channels <= (128 if allow_wide else 2),
         'Only mono or stereo stems can be prepared. Check multichannel masters separately.')
    must(hz > 0 and align > 0 and 8*align == channels*bits and bytes_per_sec == hz*align,
         'The sample rate, channel count and frame size disagree.')
    if len(fmt) != 16:
        must(len(fmt) >= 18 and 18 + struct.unpack_from('<H', fmt, 16)[0] <= len(fmt),
             'Invalid WAV extension size.')
    if codec == 65534:
        must(len(fmt) >= 40 and struct.unpack_from('<H',fmt,16)[0] >= 22
             and fmt[28:40] == bytes.fromhex('00001000800000aa00389b71'),
             'Invalid or unknown extensible WAV format.')
        valid, mask = struct.unpack_from('<HI',fmt,18)
        must(valid <= bits and (mask == 0 or bin(mask).count('1') == channels),
             'The WAV channel mask or sample width is inconsistent.')
        codec = struct.unpack_from('<I',fmt,24)[0]
    must((codec == 1 and bits in ((8,16,24,32) if allow_wide else (16,24,32)))
         or (codec == 3 and bits in ((32,64) if allow_wide else (32,))),
         'Unsupported encoding. Check a PCM or floating-point WAV.')
    return align, dict(sampleRate=hz,bits=bits,channels=channels,
                       encoding='Float' if codec == 3 else 'PCM')


def parse_stem(src, size, dest=None, details=None, audit=None):
    """Hash raw sample bytes. Audit mode never writes or alters metadata."""
    writing = dest is not None
    inspecting = audit is not None
    must(not (writing and inspecting))
    head = exact(src, 12)
    kind, length, magic = struct.unpack('<4sI4s', head)
    must(kind == b'RIFF' and magic == b'WAVE' and length + 8 == size,
         'Expected a complete RIFF WAV. Review RF64 or BW64 separately.')
    if writing:
        dest.write(head)
    fmt = audio = None
    comments = labels = 0
    budget = MAX_TEXT
    count = 0
    remaining = size - 12
    while remaining:
        must(remaining >= 8 and count < 1024)
        count += 1
        chunk = exact(src, 8)
        key, length = struct.unpack('<4sI', chunk)
        remaining -= 8 + length + (length % 2)
        must(remaining >= 0)
        if key == b'data':
            must(audio is None and fmt and length and length % align == 0,
                 'Missing, duplicate or incomplete sample frames.')
            if writing:
                dest.write(chunk)
            audio = transfer_audio(src, dest, length)
            info.update(frames=length//align, sha256=audio.hex())
            if length % 2:
                padding = exact(src, 1)
                if writing:
                    dest.write(padding)
            continue
        known = key in (b'fmt ', b'LIST', b'fact', b'cue ', b'PEAK', b'smpl', b'bext',
                        b'JUNK', b'PAD ', b'inst')
        if not known:
            if key.lower() in (b'dbmd',b'axml',b'chna'):
                reason = 'ADM or immersive audio metadata detected. Review this master separately.'
            elif key.lower() == b'c2pa':
                reason = 'Embedded content credentials remain intact. Signature unverified.'
            else:
                reason = 'Protected or unsupported metadata. Review this export separately.'
            must(inspecting,reason)
            if reason not in audit:
                audit.append(reason)
        budget -= length
        must(budget >= 0, 'Unexpectedly large metadata. Review the source set.')
        contents = exact(src, length)
        padding = exact(src, length % 2)
        if key == b'fmt ':
            must(fmt is None)
            fmt = contents
            align, info = audio_format(fmt, inspecting)
        elif key == b'LIST':
            try:
                rest,c,l = inspect_info(contents)
            except Review as error:
                if inspecting:
                    audit.append(str(error))
                    continue
                raise
            if c or l:
                must(writing or inspecting, 'Unexpected source fields in the prepared copy.')
                comments += c
                labels += l
                if writing and rest:
                    dest.write(struct.pack('<4sI', key, len(rest))+rest)
                    if len(rest)%2:
                        dest.write(b'\0')
                continue
        elif known and SENSITIVE.search(contents.replace(b'\0', b'')):
            reason='Additional source information needs manual review.'
            must(inspecting,reason)
            audit.append(reason)
        if writing:
            dest.write(chunk+contents+padding)
    must(fmt is not None and audio is not None and src.read(1) == b'')
    if writing:
        must(comments > 0, 'Incomplete set or unrecognized export note. No files prepared.')
        end = dest.tell()
        dest.seek(4)
        dest.write(struct.pack('<I',end-8))
        dest.seek(end)
    if details is not None:
        details.update(info)
    return (fmt,audio),comments,labels


def clean_name(name):
    must(0 < len(os.fsencode(name)) <= 250 and not name.startswith('.')
         and not any(c in name for c in '/\\:') and not name.endswith((' ', '.'))
         and not any(unicodedata.category(c).startswith('C') for c in name),
         'Unsafe or ambiguous file name. Check the export.')
    return name


def path_matches(path, expected):
    fd = scan.open_path(str(path))
    must(fd is not None, 'The source path is no longer available.')
    try:
        return scan.identity(os.fstat(fd)) == scan.identity(expected)
    finally:
        os.close(fd)


@contextlib.contextmanager
def source_files(path):
    fd=scan.open_path(str(path))
    must(fd is not None, 'Select a local WAV folder or ZIP without symbolic links.')
    reason='The source changed while processing. Check again after the download finishes.'
    try:
        st=os.fstat(fd)
        selected=[]
        if stat.S_ISDIR(st.st_mode):
            with os.scandir(fd) as entries:
                for i,entry in enumerate(entries):
                    must(i < scan.MAX_MEMBERS, 'Too many items in this folder.')
                    name = entry.name
                    if name.startswith('.'):
                        continue
                    must(not name.lower().endswith(('.download','.partial','.tmp','.filepart','.part','.crdownload')),
                         'The export is still downloading. Wait for it to finish.')
                    if scan.AUDIO.search(name):
                        a=entry.stat(follow_symlinks=False)
                        must(scan.NUMBERED.fullmatch(name) and stat.S_ISREG(a.st_mode),
                             'Mixed folder. Check that each WAV has a track number.')
                        selected.append((clean_name(name),a.st_size,scan.identity(a)))
            @contextlib.contextmanager
            def op(item):
                with os.fdopen(os.open(item[0],scan.READ_ONLY,dir_fd=fd),'rb') as audio:
                    must(scan.identity(os.fstat(audio.fileno()))==item[2], reason)
                    yield audio
                    must(scan.identity(os.fstat(audio.fileno()))==item[2], reason)

            def unchanged():
                must(path_matches(path,st),reason)
                for name,_,expected in selected:
                    must(scan.identity(os.stat(name,dir_fd=fd,follow_symlinks=False))==expected,reason)

            yield selected,op,unchanged
        elif path.suffix.lower()=='.zip':
            with os.fdopen(fd,'rb',closefd=False) as fp:
                ends=zipfile._EndRecData(fp)
                must(ends and ends[4]<=scan.MAX_MEMBERS and ends[5]<=2*MIB,
                     'Incomplete or oversized ZIP directory. Check the archive.')
                with zipfile.ZipFile(fp,'r') as z:
                    parents=set()
                    for item in z.infolist():
                        parts=item.orig_filename.split('/')
                        name=parts[-1]
                        if parts[0]=='__MACOSX' or name.startswith('._') or not scan.AUDIO.search(name):
                            continue
                        must(len(parts)<=4 and all(clean_name(part) for part in parts),
                             'Unsafe archive path. Check the original ZIP.')
                        must(scan.NUMBERED.fullmatch(name) and item.compress_type in (zipfile.ZIP_STORED,zipfile.ZIP_DEFLATED)
                             and stat.S_IFMT(item.external_attr>>16) in (0,stat.S_IFREG)
                             and not item.flag_bits&1,'Unsupported ZIP entry. Review the downloaded files.')
                        parents.add(tuple(parts[:-1]))
                        selected.append((name,item.file_size,item))
                    must(len(parents)==1,'Several projects in one archive. Review the folders separately.')

                    def unchanged():
                        must(path_matches(path,st),reason)

                    yield selected,lambda x:z.open(x[2]),unchanged
        else:
            raise Review('Choose a ZIP or folder of numbered WAV stems.')
    finally:
        os.close(fd)


def verify_copy(file):
    with file.open('rb') as reader:
        return parse_stem(reader,os.fstat(reader.fileno()).st_size)[0]


def target_name(path):
    name=path.name[:-4] if path.suffix.lower()=='.zip' else path.name
    name=''.join(c for c in name if not unicodedata.category(c).startswith('C') and c != ':').strip(' .')
    return (name[:45] or 'Session')+' - Resolve'


def inode(s):
    return s.st_dev,s.st_ino


DIRECTORY = scan.READ_ONLY | os.O_DIRECTORY


def directory_matches(parent,name,opened):
    entry=os.stat(name,dir_fd=parent,follow_symlinks=False)
    return stat.S_ISDIR(entry.st_mode) and inode(entry)==inode(os.fstat(opened))


def exclusive_move(parent,src,dst):
    """renameatx_np binds both sides to the same pinned output directory."""
    libc=ctypes.CDLL(None,use_errno=True)
    fn=libc.renameatx_np
    fn.argtypes=[ctypes.c_int,ctypes.c_char_p,ctypes.c_int,ctypes.c_char_p,ctypes.c_uint]
    fn.restype=ctypes.c_int
    if fn(parent,os.fsencode(src),parent,os.fsencode(dst),4)!=0:
        code=ctypes.get_errno()
        raise OSError(code,os.strerror(code))


@contextlib.contextmanager
def destination(root):
    rootfd=scan.open_path(str(root))
    must(rootfd is not None, 'Choose a writable folder without symbolic links.')
    try:
        try:
            os.mkdir(OUTBOX,mode=0o700,dir_fd=rootfd)
        except FileExistsError:
            pass
        out=os.open(OUTBOX,DIRECTORY,dir_fd=rootfd)
        try:
            must(os.fstat(out).st_uid==os.getuid(), 'Choose a private, local output folder.')
            def check():
                other=scan.open_path(str(root))
                must(other is not None,'The watched folder has moved.')
                try:
                    must(inode(os.fstat(other))==inode(os.fstat(rootfd)) and directory_matches(rootfd,OUTBOX,out),
                         'Output folder changed during verification. Try again.')
                finally:
                    os.close(other)
            check()
            yield out,check
        finally:
            os.close(out)
    finally:
        os.close(rootfd)


def same_output(out,directory,stage,files):
    """Verify every byte of each existing file, including credits, before reuse."""
    try:
        existing=os.open(directory,DIRECTORY,dir_fd=out)
        try:
            with os.scandir(existing) as it:
                names=set()
                for item in it:
                    if item.name in ('.DS_Store','.localized') or item.name.startswith('._'):
                        continue
                    if item.name not in files:
                        return False
                    names.add(item.name)
            if names != set(files):
                return False
            previous={}
            for name in names:
                with os.fdopen(os.open(name,scan.READ_ONLY,dir_fd=existing),'rb') as old, \
                     os.fdopen(os.open(name,scan.READ_ONLY,dir_fd=stage),'rb') as new:
                    st=os.fstat(old.fileno())
                    if not stat.S_ISREG(st.st_mode) or st.st_size!=os.fstat(new.fileno()).st_size:
                        return False
                    previous[name]=scan.identity(st)
                    while True:
                        piece=old.read(MIB)
                        if piece!=new.read(MIB):
                            return False
                        if not piece:
                            break
            return directory_matches(out,directory,existing) and all(
                scan.identity(os.stat(k,dir_fd=existing,follow_symlinks=False))==v for k,v in previous.items())
        finally:
            os.close(existing)
    except OSError:
        return False


def alert(result,message):
    if message not in result['warnings']:
        result['warnings'].append(message)


def format_alerts(result):
    entries=result['entries']
    if len({v['sampleRate'] for v in entries})>1:
        alert(result,'Mixed sample rates. Check the project rate before import.')
    if len({(v['encoding'],v['bits']) for v in entries})>1:
        alert(result,'The stems use different sample formats.')
    if len({v['frames']/v['sampleRate'] for v in entries})>1:
        alert(result,'Different stem lengths. Confirm the intended timing and tails in Resolve.')


def export_set(path,root,outcome,progress):
    must(not outcome['credentialCount'],'Content credentials detected. All source files left intact for review.')
    must(not outcome['message'].startswith('Partial'),'Incomplete scan. No import copies were made.')
    must(outcome['studioCount']>=2 and outcome['studioCount']==outcome['count'],
         'Only complete numbered Studio multitracks are eligible. Review the source files.')
    with source_files(path) as (items,op,unchanged):
        must(2<=len(items)<=scan.MAX_TRACKS and len(items)==outcome['count'],'Mixed or incomplete set. No copies made.')
        names={unicodedata.normalize('NFC',i[0]).casefold() for i in items}
        must(len(names)==len(items),'Duplicate track names in the set.')
        entries={e['name']:e for e in outcome['entries']}
        must(len(items)==len(entries) and all(i[0] in entries for i in items),'The track list changed. Check the export again.')
        must(all(0<i[1]<=MAX_ONE for i in items),'Each stem must be between 1 byte and 2 GB.')
        total=sum(i[1] for i in items)
        must(total<=MAX_TOTAL,'Export exceeds 12 GB. Check smaller groups separately.')
        unchanged()
        items.sort(key=lambda x:(int(re.match(r'^\d+',x[0])[0]),x[0].casefold()))
        with destination(root) as (out,check):
            capacity=os.fstatvfs(out)
            must(capacity.f_bavail*capacity.f_frsize>total+512*MIB,'Insufficient free space for verified copies.')
            staging='.building-'+secrets.token_hex(12)
            os.mkdir(staging,0o700,dir_fd=out)
            stage=os.open(staging,DIRECTORY,dir_fd=out)
            made=set()
            seen={}
            published=False
            try:
                for i,item in enumerate(items):
                    name,size,_=item
                    if progress:
                        progress(i,len(items),name)
                    with op(item) as src, os.fdopen(os.open(name,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600,dir_fd=stage),'wb') as dst:
                        made.add(name)
                        identity,comments,labels=parse_stem(src,size,dst,details=entries[name])
                    with os.fdopen(os.open(name,scan.READ_ONLY,dir_fd=stage),'rb') as readback:
                        stored=os.fstat(readback.fileno())
                        must(parse_stem(readback,stored.st_size)[0]==identity,'Audio verification failed. The source remains unchanged.')
                        seen[name]=(comments,labels,scan.identity(stored))
                if progress:
                    progress(len(items),len(items),items[-1][0])
                format_alerts(outcome)
                base=target_name(path)
                for serial in range(1,1001):
                    name=base if serial==1 else base+' '+str(serial)
                    candidate=root/OUTBOX/name
                    try:
                        os.stat(name,dir_fd=out,follow_symlinks=False)
                    except FileNotFoundError:
                        pass
                    else:
                        if progress is not None and same_output(out,name,stage,seen):
                            unchanged()
                            check()
                            outcome['reused']=True
                            break
                        continue
                    unchanged()
                    check()
                    must(directory_matches(out,staging,stage) and set(os.listdir(stage))==made and
                         all(scan.identity(os.stat(k,dir_fd=stage,follow_symlinks=False))==v[2] for k,v in seen.items()),
                         'Temporary copies changed during verification. Try again.')
                    try:
                        exclusive_move(out,staging,name)
                        published=True
                        break
                    except FileExistsError:
                        if progress is not None and same_output(out,name,stage,seen):
                            unchanged()
                            check()
                            outcome['reused']=True
                            break
                else:
                    raise Review('Output folder name conflict. No files replaced.')
            finally:
                if not published:
                    for name in made:
                        with contextlib.suppress(OSError):
                            os.unlink(name,dir_fd=stage)
                    with contextlib.suppress(OSError):
                        if directory_matches(out,staging,stage):
                            os.rmdir(staging,dir_fd=out)
                os.close(stage)
    outcome.update(status='ok',output=str(candidate),prepared=len(seen))
    ncomments=sum(v[0] for v in seen.values())
    nlabels=sum(v[1] for v in seen.values())
    if outcome['reused']:
        outcome['message']='Matched existing copies byte for byte. No duplicate files created.'
    else:
        outcome.update(editorRemoved=ncomments,labelsRemoved=nlabels)
        labels_text='1 plain AI label' if nlabels==1 else f'{nlabels} plain AI labels'
        outcome['message']=f'Removed {ncomments} editor notes and {labels_text} from the copies. All audio samples verified.'
    for e in outcome['entries']:
        e['notes'].append('Copy verified against the original audio with SHA-256.')


def initialize(outcome):
    outcome.update(output='',prepared=0,editorRemoved=0,labelsRemoved=0,reused=False,warnings=[])
    return outcome


def prepare(path,root,outcome,progress=None):
    initialize(outcome)
    try:
        export_set(Path(path),Path(root),outcome,progress)
    except Review as e:
        outcome.update(status='review',message=str(e))
    except PermissionError:
        outcome.update(status='review',message='Access denied. Check the source and output folder permissions.')
    except zipfile.BadZipFile:
        outcome.update(status='review',message='Incomplete or damaged ZIP. Download another copy and try again.')
    except OSError:
        outcome.update(status='review',message='No files published. Check disk space, access and the source folder.')
    except Exception:
        outcome.update(status='review',message='Could not verify the entire set. No import folder published. Check file integrity, access and space.')
    if outcome['warnings']:
        outcome['message']+=' '+' '.join(outcome['warnings'])
    return outcome


def audit_wav(path):
    """Inspect a single local WAV, including ordinary non-Studio masters. Never write."""
    path=Path(path)
    result=initialize(scan.report('review',path.name))
    try:
        must(scan.AUDIO.search(path.name),'Select a WAV file for inspection.')
        fd=scan.open_path(str(path))
        must(fd is not None,'Select a local WAV file without symbolic links.')
        with os.fdopen(fd,'rb') as f:
            st=os.fstat(fd)
            must(stat.S_ISREG(st.st_mode) and st.st_size>=12,'This WAV file is incomplete.')
            reader=scan.Scan()
            reader.inspect(f,path.name,st.st_size,include_all=True)
            must(len(reader.tracks)==1,'Unrecognized WAV header. Check the source file.')
            result=initialize(reader.finish(path.name))
            entry=result['entries'][0]
            f.seek(0)
            parse_stem(f,st.st_size,details=entry,audit=result['warnings'])
            must(path_matches(path,st),'The audio file changed during inspection. Check it again.')
            if reader.partial:
                alert(result,'Some metadata could not be read.')
            if result['markerCount']:
                alert(result,'Source labels detected. Check the original metadata.')
            if result['credentialCount'] and not result['warnings']:
                alert(result,'Content credentials detected. Signature unverified.')
            result['warnings']=list(dict.fromkeys(result['warnings']))
            if result['warnings']:
                result.update(status='review',message=' '.join(result['warnings'])+' File unchanged.')
            else:
                result.update(status='checked',message='WAV format and sample data checked. File unchanged.')
            entry['notes'].append('SHA-256 calculated for the audio samples. Source unchanged.')
    except Review as e:
        result.update(status='review',message=str(e))
    except Exception:
        result.update(status='review',message='Could not read this WAV. Check file access and verify that the download finished.')
    return result
