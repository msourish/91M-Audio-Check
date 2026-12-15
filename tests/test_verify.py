"""Synthetic PCM, archive and publication tests. No user files are touched."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import struct
import sys
import tempfile
import threading
import unittest
import zipfile

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from prepare import OUTBOX, audit_wav, prepare
from scan import scan


def chunk(id,b):
    return id + struct.pack('<I',len(b)) + b + b'\0'*(len(b)&1)


def fixture(rate=48000, samples=3, studio=True, extra=b'', artist=b'Artist', codec=1, extension=False):
    bps = 4 if codec == 3 else 3
    wav = struct.pack('<HHIIHH',65534 if extension else codec,1,rate,bps*rate,bps,8*bps)
    if extension:
        wav += struct.pack('<HHII',22,bps*8,4,codec)+bytes.fromhex('00001000800000aa00389b71')
    detail = chunk(b'IART',artist+b'\0')
    if studio:
        detail += chunk(b'ICMT',b'made with suno studio; id=mock\0')
    body = b'WAVE'+chunk(b'fmt ',wav)+chunk(b'LIST',b'INFO'+detail)+chunk(b'data',b'\x0e'*samples*bps)+extra
    return b'RIFF'+struct.pack('<I',len(body))+body


class Verification(unittest.TestCase):
    def setUp(self):
        temp=tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root=Path(temp.name).resolve()
        self.batch=self.root/'Batch'
        self.batch.mkdir()
        self.one=self.batch/'1 Vocal.WAVE'
        self.two=self.batch/'2 Keys.wav'
        self.one.write_bytes(fixture())
        self.two.write_bytes(fixture(extension=True))
        self.events=[]

    def check(self,path=None,progress=None):
        path=path or self.batch
        return prepare(path,self.root,scan(str(path)),progress=progress or (lambda *args:self.events.append(args)))

    def test_unmarked_wav_and_odd_padding(self):
        self.one.write_bytes(fixture(studio=False))
        st=self.one.stat()
        r=audit_wav(self.one)
        self.assertEqual(r['status'],'checked',r)
        e,=r['entries']
        self.assertEqual((e['channels'],e['sampleRate'],e['encoding'],e['bits'],e['frames']),(1,48000,'PCM',24,3))
        self.assertEqual(e['sha256'],hashlib.sha256(b'\x0e'*9).hexdigest())
        self.assertEqual(st.st_mtime_ns,self.one.stat().st_mtime_ns)
        self.assertFalse((self.root/OUTBOX).exists())

    def test_checked_flags(self):
        for info in [chunk(b'C2PA',b'credential'),chunk(b'dbmd',b'ADM'),chunk(b'axml',b'xml'),chunk(b'junk',b'unknown')]:
            source=fixture(studio=False,extra=info)
            self.one.write_bytes(source)
            result=audit_wav(self.one)
            self.assertEqual(result['status'],'review',result)
            self.assertEqual(result['credentialCount'],int(info.startswith(b'C2PA')))
            self.assertEqual(result['entries'][0]['frames'],3)
            self.assertEqual(source,self.one.read_bytes())
            self.assertFalse((self.root/OUTBOX).exists())
        self.one.write_bytes(source[:-1])
        self.assertEqual(audit_wav(self.one)['status'],'review')

    def test_unmarked_credentials_halt_the_whole_set(self):
        self.one.write_bytes(fixture(studio=False,extra=chunk(b'C2PA',b'mock')))
        result=self.check()
        self.assertEqual(result['status'],'review')
        self.assertEqual(result['credentialCount'],1)
        self.assertEqual(result['count'],2)
        self.assertFalse((self.root/OUTBOX).exists())

    def test_batch_mixed_format_and_progress(self):
        self.two.write_bytes(fixture(rate=44100,codec=3,extension=True,samples=23))
        result=self.check()
        self.assertEqual(result['status'],'ok',result)
        self.assertEqual(len(result['warnings']),3)
        self.assertEqual(result['editorRemoved'],2)
        self.assertEqual(result['labelsRemoved'],0)
        self.assertEqual([n[0] for n in self.events],[0,1,2])
        self.assertEqual(result['entries'][1]['encoding'],'Float')
        self.assertEqual(result['entries'][1]['sha256'],hashlib.sha256(b'\x0e'*23*4).hexdigest())
        for src in (self.one,self.two):
            body=(Path(result['output'])/src.name).read_bytes()
            self.assertIn(b'Artist',body)
            self.assertNotIn(b'suno',body)
            self.assertIn(b'suno',src.read_bytes())

    def test_tampered_copy_and_changed_credits_preserved(self):
        first=self.check()
        same=self.check()
        self.assertTrue(same['reused'])
        self.assertEqual(same['output'],first['output'])
        altered=Path(first['output'])/self.one.name
        altered.write_bytes(b'user changes')
        second=self.check()
        self.assertFalse(second['reused'])
        self.assertEqual(altered.read_bytes(),b'user changes')
        self.one.write_bytes(fixture(artist=b'Other!'))
        third=self.check()
        self.assertFalse(third['reused'])
        self.assertIn(b'Other!',(Path(third['output'])/self.one.name).read_bytes())
        self.assertIn(b'Artist',(Path(second['output'])/self.one.name).read_bytes())

    def test_simultaneous_checks(self):
        sync=threading.Barrier(2)
        def progress(done,total,_):
            if done==total:
                sync.wait(timeout=5)
        with ThreadPoolExecutor(max_workers=2) as pool:
            results=list(pool.map(lambda _:self.check(progress=progress),range(2)))
        self.assertEqual(sorted(r['reused'] for r in results),[False,True],results)
        self.assertEqual(results[0]['output'],results[1]['output'])
        self.assertEqual(len(list((self.root/OUTBOX).iterdir())),1)

    def test_source_rewritten_after_first_file_read(self):
        def change(done,total,_):
            if done==total:
                self.one.write_bytes(fixture(samples=1))
        result=self.check(progress=change)
        self.assertEqual(result['status'],'review')
        self.assertFalse(list((self.root/OUTBOX).iterdir()))

    def test_directory_replaced(self):
        box=self.root/OUTBOX
        other=self.root/'Elsewhere'
        other.mkdir()
        original=self.root/'Original'
        def move(done,total,_):
            if done==total:
                box.rename(original)
                box.symlink_to(other)
        self.assertEqual(self.check(progress=move)['status'],'review')
        self.assertFalse(list(other.iterdir()))
        self.assertFalse(list(original.iterdir()))
        self.assertEqual(self.check()['status'],'review')

    def test_zip_crc_and_traversal(self):
        path=self.root/'Damaged.zip'
        with zipfile.ZipFile(path,'w') as z:
            z.writestr('0 Piano.wav',fixture(samples=400000))
            z.writestr('1 Bass.wav',fixture(samples=400000))
        with path.open('r+b') as f:
            f.seek(1048576)
            f.write(b'bad audio')
        self.assertEqual(self.check(path)['status'],'review')
        self.assertFalse(list((self.root/OUTBOX).glob('*')))
        with zipfile.ZipFile(path,'w') as z:
            z.writestr('0 Piano.wav',fixture())
            z.writestr('1 Bass.wav',fixture())
            z.writestr('../2 Hidden.wav',fixture())
        self.assertEqual(self.check(path)['status'],'review')
        self.assertFalse(list((self.root/OUTBOX).glob('*')))

    def test_cancel_discards_partial_output(self):
        def cancel(i,n,_):
            if i==1:
                raise SystemExit(0)
        with self.assertRaises(SystemExit):
            self.check(progress=cancel)
        self.assertFalse(list((self.root/OUTBOX).iterdir()))

    def test_invalid_channel_mask(self):
        malformed=bytearray(fixture(extension=True))
        struct.pack_into('<I',malformed,40,3)
        self.two.write_bytes(malformed)
        self.assertEqual(self.check()['status'],'review')
        self.assertEqual(audit_wav(self.two)['status'],'review')


if __name__=='__main__':
    unittest.main(verbosity=2)
