"""Use the shipped resources and simulated downloads. No real material is opened."""
import hashlib, json, os, select, struct, subprocess, sys, tempfile, time, zipfile
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_prepare import chunk, makewave
from prepare import OUTBOX

def actualformat(n):
    # Suno Studio's observed 201-byte ICMT length with anonymous test data.
    note=b'made with suno studio; created=2026-12-16T15:01:04Z; project='+b'7'*139+b'\0'
    assert len(note)==201
    meta=chunk(b'LIST',b'INFO'+chunk(b'ICMT',note))
    body=chunk(b'fmt ',struct.pack('<HHIIHHH',3,2,48000,384000,8,32,0))+meta
    body+=chunk(b'data',struct.pack('<ff',n/32,0.125)*140000)
    return b'RIFF'+struct.pack('<I',len(body)+4)+b'WAVE'+body

def archive(path,credential=False):
    with zipfile.ZipFile(path,'w',zipfile.ZIP_DEFLATED) as z:
        for i in range(14):
            extra=chunk(b'C2PA',b'test credential') if i==11 and credential else b''
            z.writestr(f'Demo/{i} Voice.wav',makewave(i,extra,label=i==9) if i in (9,11) else actualformat(i))
    return hashlib.sha256(path.read_bytes()).digest()

def next_event(proc, timeout=20):
    if not select.select([proc.stdout],[],[],timeout)[0]:
        raise TimeoutError("The helper did not report in time")
    return json.loads(proc.stdout.readline())

def check():
    with tempfile.TemporaryDirectory() as work:
        work=Path(work).resolve()
        bundle=Path(__file__).resolve().parents[1]/'build'/'91M-Audio-Check.zip'
        subprocess.run(['/usr/bin/ditto','-x','-k',str(bundle),str(work)],check=True)
        app=work/'91M Audio Check.app'
        subprocess.run(['/usr/bin/codesign','--verify','--deep','--strict',str(app)],check=True)
        root=work/'Simulated downloads'
        root.mkdir()
        old=root/'Earlier.zip'
        prior=archive(old)
        proc=subprocess.Popen(['/usr/bin/python3','-I','-B','-u',str(app/'Contents'/'Resources'/'watch.py'),str(root)],stdout=subprocess.PIPE,bufsize=0)
        try:
            assert next_event(proc)['event']=='ready'
            print('Ready before simulated downloads')
            part=root/'Future.zip.download'
            original=archive(part)
            new=root/'Future.zip'
            part.rename(new)
            flagged=root/'Review.zip'
            keep=archive(flagged,True)
            (root/'Loose.wav').write_bytes(makewave(1,label=True))
            (root/'Incomplete.zip.download').write_bytes(b'unfinished')
            seen={}
            while len(seen)<2:
                event=next_event(proc)
                if event['event']=='report':
                    result=event['result']
                    print(result['title'],result['message'])
                    seen[result['title']]=result
            assert seen['Future.zip']['prepared']==14
            assert seen['Review.zip']['status']=='review' and not seen['Review.zip']['output']
            assert len(list((root/OUTBOX).iterdir()))==1
            with zipfile.ZipFile(new) as z:
                for i in range(14):
                    name=f'{i} Voice.wav'
                    stem=(Path(seen['Future.zip']['output'])/name).read_bytes()
                    assert b'suno' not in stem.lower() and b'AI-generated' not in stem
                    assert stem.split(b'data',1)[1]==z.read('Demo/'+name).split(b'data',1)[1]
                    assert struct.unpack_from('<I',stem,4)[0]+8==len(stem)
            for p,h in ((old,prior),(flagged,keep),(new,original)):
                assert h==hashlib.sha256(p.read_bytes()).digest()
            assert not select.select([proc.stdout],[],[],2.2)[0]
        finally:
            proc.terminate()
            proc.wait(timeout=5)
        assert proc.returncode==0
        print('Verified packaged app resources, sample identity, source preservation, review and shutdown.')
if __name__=='__main__':check()
