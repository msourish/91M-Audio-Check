"""Synthetic read-only scanner tests. Run with /usr/bin/python3 -I -B tests/test_scan.py."""
import hashlib
import io
import json
from pathlib import Path
import stat
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile

APP = Path(__file__).resolve().parents[1] / 'scan.py'
NOTE = b'made with suno studio; created=secret-time; project=secret-id'
LABEL = b'c2pa.created digitalSourceType/trainedAlgorithmicMedia com.suno.provenance'


def chunk(label, data):
    return label + struct.pack('<I', len(data)) + data + b'\0' * (len(data) & 1)


def wav(comment=NOTE, cred=None, kind=b'RIFF', payload=b'\0'*80, other=b''):
    fmt = chunk(b'fmt ', struct.pack('<HHIIHH', 1, 1, 48000, 96000, 2, 16))
    note = chunk(b'LIST', b'INFO' + chunk(b'ICMT', comment)) if comment else b''
    meta = chunk(b'C2PA', cred) if cred else b''
    extra = b''
    main = b'data' + struct.pack('<I', len(payload) if kind==b'RIFF' else 0xffffffff) + payload
    length = 4 + len(fmt+note+main+meta+other)
    if kind != b'RIFF':
        extra = chunk(b'ds64', struct.pack('<QQQI',length+36,len(payload),len(payload)//2,0))
    return kind + struct.pack('<I', length if kind == b'RIFF' else 0xffffffff) + b'WAVE' + extra + fmt + note + main + meta + other


class WatchTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.base = Path(self.tmp.name).resolve()

    def tearDown(self):
        self.tmp.cleanup()

    def scan(self, file):
        stdout = subprocess.check_output([sys.executable,'-I','-B',str(APP),str(file)],timeout=10)
        self.assertNotIn(b'secret-', stdout)
        self.assertNotIn(str(self.base).encode(), stdout)
        out = json.loads(stdout)
        self.assertEqual(set(out),{'title','status','entries','count','studioCount','credentialCount','markerCount','message'})
        self.assertEqual(out['count'],len(out['entries']))
        return out

    def test_notes(self):
        f = self.base/'a.WAV'
        for form in (b'RIFF', b'RF64', b'BW64'):
            f.write_bytes(wav(kind=form))
            orig = f.read_bytes()
            result = self.scan(f)
            self.assertEqual((result['status'],result['studioCount'],result['credentialCount'],result['markerCount']),('ok',1,0,0))
            self.assertEqual(f.read_bytes(),orig)

    def test_independent_markers(self):
        f = self.base/'track.wav'
        for comment,creds,expected in [
                (None, LABEL, ('review',0,1,1)),
                (NOTE,b'plain',('review',1,1,0)),
                (None,b'plain',('ignore',0,0,0)),
                (b'compositeWithTrainedAlgorithmicMedia',None,('review',0,0,1)),
                (b'made with suno; project=secret-a',None,('ok',0,0,0)),
                (b'original track',None,('ignore',0,0,0))]:
            f.write_bytes(wav(comment,creds))
            out = self.scan(f)
            self.assertEqual((out['status'],out['studioCount'],out['credentialCount'],out['markerCount']),expected)
        f.write_bytes(wav(cred=LABEL,payload=b'\0'*1500000))
        self.assertEqual(self.scan(f)['markerCount'],1)

    def test_no_audio_scan_or_paths(self):
        f = self.base/'1 Lead.wav'
        f.write_bytes(wav(None,payload=LABEL+NOTE+b'\0'))
        self.assertEqual(self.scan(f)['status'],'ignore')
        (self.base/'2 Back.wav').write_bytes(wav())
        (self.base/'10 Drums.wav').write_bytes(wav(cred=LABEL))
        (self.base/'3 Link.wav').symlink_to('10 Drums.wav')
        (self.base/'unrelated.wav').write_bytes(wav(cred=LABEL))
        out = self.scan(self.base)
        self.assertEqual(out['status'],'review')
        self.assertEqual([item['name'] for item in out['entries']],['2 Back.wav','10 Drums.wav'])
        self.assertEqual(self.scan(self.base/'3 Link.wav')['status'],'ignore')

    def test_zip(self):
        f = self.base/'export.zip'
        for method in (zipfile.ZIP_DEFLATED,zipfile.ZIP_STORED):
            with zipfile.ZipFile(f,'w',method) as z:
                for path in ['../4 Hide.wav','A/../4 Hide.wav','/0 Original.wav','__MACOSX/0 Other.wav','C:/1 Lead.wav']:
                    z.writestr(path,wav())
                z.writestr('Folder/0 Existing.wav',wav(payload=b'\0'*1500000))
                z.writestr('Folder/1 Vocal.wav',wav(cred=LABEL,payload=b'\0'*1500000))
                z.writestr('Folder/4 Kick.wav',wav(kind=b'BW64'))
                link = zipfile.ZipInfo('Folder/3 False.wav')
                link.create_system = 3
                link.external_attr = (stat.S_IFLNK | 0o777) << 16
                z.writestr(link, wav(cred=LABEL))
            before = hashlib.sha256(f.read_bytes()).digest()
            result = self.scan(f)
            self.assertEqual((result['status'],result['studioCount'],result['credentialCount'],result['markerCount']),('review',3,1,1))
            self.assertEqual(hashlib.sha256(f.read_bytes()).digest(),before)
            self.assertEqual(list(self.base.iterdir()),[f])
            f.write_bytes(f.read_bytes()[:-20])
            self.assertEqual(self.scan(f)['status'],'retry')

    def test_bad_and_unknown(self):
        f = self.base/'raw.wav'
        f.write_bytes(wav()[:-3])
        self.assertEqual(self.scan(f)['status'],'retry')
        f.write_bytes(wav(other=chunk(b'new!',b'unknown')))
        self.assertEqual(self.scan(f)['status'],'review')
        f.write_bytes(wav(None))
        self.assertEqual(self.scan(f)['entries'],[])


if __name__=='__main__':
    unittest.main()
