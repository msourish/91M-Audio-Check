"""End-to-end checks of the local worker. Only temporary synthetic audio."""
import json
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_prepare import makewave
from watch import Monitor, Watch, OUTBOX, run_scan

WORKER = Path(__file__).resolve().parents[1] / 'watch.py'


class Workflow(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve() / 'Session'
        self.root.mkdir()
        self.events = []

    def log(self, kind, **event):
        self.events.append(dict(event=kind, **event))

    def watch(self, **kw):
        return Watch(self.root, quiet=2, report=self.log, **kw)

    def batch(self, title='Fresh', zipped=False, offset=0):
        data = {f'{i} Title.wav': makewave(i + offset) for i in range(3)}
        path = self.root / title
        if zipped:
            path = path.with_suffix('.zip')
            with zipfile.ZipFile(path, 'w', zipfile.ZIP_DEFLATED) as f:
                for name, body in data.items():
                    f.writestr(name, body)
        else:
            path.mkdir()
            for name, body in data.items():
                (path / name).write_bytes(body)
        return path

    def check(self, path):
        data = subprocess.check_output(
            [sys.executable, '-IBu', str(WORKER), str(self.root), '--check', str(path)],
            timeout=10)
        events = [json.loads(line) for line in data.splitlines()]
        self.assertEqual(sum(e['event'] == 'report' for e in events), 1)
        self.assertEqual(events[-1]['event'], 'report')
        result = events[-1]['result']
        self.assertEqual(result['source'], str(path))
        return result

    def test_read_only_wav(self):
        path = self.root / 'Single.wav'
        src = makewave()
        path.write_bytes(src)
        result = self.check(path)
        self.assertEqual(result['count'], 1)
        self.assertFalse(result['output'])
        self.assertEqual(path.read_bytes(), src)
        self.assertEqual(list(self.root.iterdir()), [path])

    def test_manual_invalid(self):
        part = self.root / 'Untitled.zip.download'
        part.mkdir()
        broken = self.root / 'Truncated.zip'
        broken.write_bytes(b'bad')
        pointer = self.root / 'Link.zip'
        pointer.symlink_to(self.batch(zipped=True))
        partial = self.batch('Partial')
        (partial / '4 Bass.wav.part').write_bytes(b'x')
        for path in (self.root / 'Missing', broken, pointer, part, partial):
            self.assertEqual(self.check(path)['status'], 'review')
        self.assertFalse((self.root / OUTBOX).exists())

    def test_old_rename_and_new_replacement(self):
        old = self.batch('Earlier')
        old_archive = self.batch('Initial', zipped=True)
        w = self.watch()
        old.rename(self.root / 'Renamed existing')
        self.batch('Replacement', zipped=True).replace(old_archive)
        w.tick(1)
        w.tick(4)
        w.tick(8)
        reports = [e['result']['title'] for e in self.events if e['event'] == 'report']
        self.assertEqual(reports, ['Initial.zip'])

    def test_failed_download_recovers(self):
        w = self.watch()
        archive = self.root / 'Unfinished.zip'
        archive.write_bytes(b'partial')
        for n in range(30):
            w.tick(n)
        self.assertEqual([e['event'] for e in self.events], ['notice'])
        self.batch('Finished', zipped=True).replace(archive)
        w.tick(32)
        w.tick(36)
        self.assertEqual(self.events[-1]['result']['prepared'], 3)

    def test_start_offline_disconnect_and_return(self):
        other = self.root.with_name('Ejected')
        self.batch('Preexisting')
        self.root.rename(other)
        m = Monitor(self.root, report=self.log)
        m.tick(0)
        m.tick(3)
        other.rename(self.root)
        m.tick(4)
        m.tick(20)
        self.root.rename(other)
        m.tick(22)
        other.rename(self.root)
        m.tick(66)
        self.assertEqual(['offline', 'ready', 'offline', 'ready'], [e['event'] for e in self.events])
        self.assertFalse((self.root / OUTBOX).exists())
        self.batch()
        m.tick(67)
        m.tick(80)
        self.assertEqual(self.events[-1]['result']['prepared'], 3)

    def test_changed_during_scan(self):
        def changed(path):
            data = run_scan(path)
            (path / '4 Later.wav').write_bytes(makewave())
            return data
        w = self.watch(scan=changed)
        self.batch()
        w.tick(1)
        w.tick(5)
        self.assertEqual(self.events, [])
        w.scan = run_scan
        w.tick(8)
        w.tick(13)
        self.assertEqual(self.events[-1]['result']['prepared'], 4)

    def test_hidden_partial_blocks_folder(self):
        w = self.watch()
        p = self.batch()
        partial = p / '.3 Vocals.wav.tmp'
        partial.write_bytes(makewave())
        w.tick(1)
        w.tick(5)
        self.assertEqual(self.events, [])
        partial.rename(p / '3 Vocals.wav')
        w.tick(10)
        w.tick(14)
        self.assertEqual(self.events[-1]['result']['prepared'], 4)

    def test_workers_racing_same_export(self):
        path = self.batch('One project', zipped=True)
        cmd = [sys.executable, '-IBu', str(WORKER), str(self.root), '--check', str(path)]
        workers = [subprocess.Popen(cmd, stdout=subprocess.PIPE) for _ in range(2)]
        results = []
        try:
            for proc in workers:
                lines, _ = proc.communicate(timeout=10)
                self.assertEqual(proc.returncode, 0)
                results.append(json.loads(lines.splitlines()[-1])['result'])
        finally:
            for proc in workers:
                if proc.poll() is None:
                    proc.terminate()
                    proc.wait(timeout=4)
        self.assertTrue(all(r['status'] == 'ok' for r in results))
        self.assertEqual(sum(r['reused'] for r in results), 1)
        self.assertEqual(results[0]['output'], results[1]['output'])
        self.assertEqual(len(list((self.root / OUTBOX).iterdir())), 1)

    def test_repeat_folder_archive_and_manual(self):
        w = self.watch()
        p = self.batch('Song')
        z = self.batch('Song', zipped=True)
        w.tick(1)
        w.tick(5)
        w.tick(7)
        reports = [e['result'] for e in self.events if e['event'] == 'report']
        self.assertEqual(len(reports), 2)
        self.assertEqual(reports[0]['output'], reports[1]['output'])
        self.assertTrue(reports[1]['reused'])
        for batch in (p, z):
            result = self.check(batch)
            self.assertTrue(result['reused'])
            self.assertEqual(result['output'], reports[0]['output'])
        (p / '2 Title.wav').write_bytes(makewave(7))
        self.assertNotEqual(self.check(p)['output'], reports[0]['output'])

    def test_control_preserves_pause_queue_and_exits_on_eof(self):
        self.batch('Preexisting')
        cmd = [sys.executable, '-IBu', str(WORKER), str(self.root), '--control']
        with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0) as p:
            def next_event():
                self.assertTrue(select.select([p.stdout], [], [], 12)[0], 'No worker event')
                return json.loads(p.stdout.readline())
            try:
                self.assertEqual(next_event()['event'], 'ready')
                p.stdin.write(b'pau')
                p.stdin.write(b'se\n')
                self.assertEqual(next_event()['event'], 'paused')
                self.batch('While paused')
                p.stdin.write(b'resume\n')
                self.assertEqual(next_event()['event'], 'ready')
                events = []
                while not events or events[-1]['event'] != 'report':
                    events.append(next_event())
                self.assertEqual(events[-1]['result']['title'], 'While paused')
                self.assertEqual(events[-1]['result']['prepared'], 3)
                self.assertTrue(any(e['event']=='processing' and e['total']==3 for e in events))
                p.stdin.close()
                self.assertEqual(p.wait(timeout=4), 0)
            finally:
                if p.poll() is None:
                    p.terminate()


if __name__ == '__main__':
    unittest.main(verbosity=2)
