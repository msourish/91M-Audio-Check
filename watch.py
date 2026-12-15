"""Receive new Studio exports or run one explicit, local audio check."""
import argparse
import json
import os
from pathlib import Path
import select
import signal
import stat
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import prepare
from prepare import OUTBOX
from scan import AUDIO, MAX_MEMBERS, NUMBERED, identity, report as make_report, safe_name
from scan import scan as inspect_export

TEMP_ENDINGS = ('.download', '.part', '.crdownload', '.filepart', '.tmp', '.partial')
BUNDLES = ('.app', '.bundle', '.photoslibrary', '.pkg', '.framework', '.library')
POLL = 1.6
RETRIES = 4


def emit(kind, **values):
    print(json.dumps(dict(event=kind, **values), ensure_ascii=True, allow_nan=False), flush=True)


def local_path(path):
    """Handle the macOS temporary directory aliases without resolving user links."""
    path = Path(path).absolute()
    if sys.platform == 'darwin' and str(path).startswith(('/tmp/', '/var/')):
        path = Path('/private') / str(path).lstrip('/')
    return path


def root_id(root):
    info = root.lstat()
    if not stat.S_ISDIR(info.st_mode) or root.resolve(strict=True) != root:
        raise NotADirectoryError('Choose a local folder.')
    return info.st_dev, info.st_ino


def incomplete(name):
    return name.lower().endswith(TEMP_ENDINGS)


def folder_state(folder):
    """A set is eligible only once each visible stem stops changing."""
    children = []
    with os.scandir(folder) as it:
        for n, sub in enumerate(it):
            if n >= MAX_MEMBERS:
                return None
            if incomplete(sub.name):
                return None
            if sub.name.startswith('.') or sub.is_symlink():
                continue
            if AUDIO.search(sub.name) and sub.is_file(follow_symlinks=False):
                children.append((sub.name, identity(sub.stat(follow_symlinks=False))))
    if any(NUMBERED.fullmatch(name) for name, _ in children):
        return tuple(sorted(children))
    return None


def candidate_token(path):
    try:
        info = path.lstat()
        if stat.S_ISREG(info.st_mode) and path.suffix.lower() == '.zip':
            return identity(info)
        if stat.S_ISDIR(info.st_mode):
            contents = folder_state(path)
            if contents:
                return (info.st_dev, info.st_ino, contents)
    except (OSError, ValueError):
        pass
    return None


def eligible(name):
    return not (name.startswith('.') or name.casefold() == OUTBOX.casefold() or
                name.lower().endswith(BUNDLES) or incomplete(name))


def candidates(root, old):
    # Keep the launch snapshot by file identity. Renaming an old mix must not
    # queue it, but replacing an old ZIP with a new download must be visible.
    found = {}
    present = set()
    with os.scandir(root) as names:
        for ent in names:
            try:
                if not eligible(ent.name) or ent.is_symlink():
                    continue
                inode = ent.inode()
                if inode in old:
                    present.add(inode)
                    continue
                if not ent.name.lower().endswith('.zip') and not ent.is_dir(follow_symlinks=False):
                    continue
                token = candidate_token(root / ent.name)
                if token is not None:
                    found[ent.name] = token
            except (OSError, ValueError):
                continue
    old.intersection_update(present)
    return found


def run_scan(path):
    try:
        if not path.is_symlink():
            return inspect_export(str(path))
    except Exception:
        # Bad metadata in one download must not crash the watcher.
        return {'status': 'retry'}
    return {'status': 'ignore'}


def review(path, message):
    return prepare.initialize(make_report('review', path.name, message=message))


def progress_for(report):
    def progress(done, total, name):
        report('processing', done=int(done), total=int(total), message=safe_name(str(name)))
    return progress


def finish(path, outcome, report):
    outcome.setdefault('prepared', 0)
    outcome.setdefault('output', '')
    outcome.setdefault('reused', False)
    outcome['source'] = str(path)
    report('report', result=outcome)


def check_set(path, root, outcome, report):
    progress = progress_for(report)
    try:
        return prepare.prepare(path, root, outcome, progress=progress)
    except Exception:
        return review(path, 'Could not verify this set. Check the export and available disk space.')


def check_once(root, path, report=emit):
    """Manual checks can include existing sets and read-only, standalone WAVs."""
    root, path = local_path(root), local_path(path)

    def evaluate():
        if path.is_symlink() or path.resolve(strict=True) != path:
            return review(path, 'Select the original file or folder directly.')
        if incomplete(path.name):
            return review(path, 'Wait for the download to finish, then choose the completed export.')
        if path.is_file() and AUDIO.search(path.name):
            progress_for(report)(0, 1, path.name)
            return prepare.audit_wav(path)
        if not (path.is_dir() or (path.is_file() and path.suffix.lower() == '.zip')):
            return review(path, 'Choose a WAV, Studio ZIP or folder of numbered WAVs.')
        try:
            destination = root_id(root)
        except OSError:
            return review(path, 'The working folder is unavailable. Connect the drive or choose another folder.')
        token = candidate_token(path)
        if token is None:
            return review(path, 'Choose a finished Studio export with numbered WAVs in one folder.')
        progress_for(report)(0, 0, path.name)
        outcome = run_scan(path)
        if candidate_token(path) != token or outcome['status'] == 'retry':
            return review(path, 'The export changed or could not be read. Check the completed download again.')
        if outcome['status'] == 'ignore':
            return review(path, 'No supported Studio multitrack found. Choose a numbered stem set or inspect one WAV.')
        if root_id(root) != destination:
            return review(path, 'The working folder changed. Check the drive and try again.')
        return check_set(path, root, outcome, report)

    try:
        outcome = evaluate()
    except FileNotFoundError:
        outcome = review(path, 'The selected export is no longer available. Locate it and try again.')
    except PermissionError:
        outcome = review(path, 'Access was denied. Choose the original file or folder again.')
    except Exception:
        outcome = review(path, 'Could not read this export. Check the source and try again.')
    finish(path, outcome, report)


class Watch:
    def __init__(self, root, quiet=5, scan=run_scan, report=emit):
        self.root = local_path(root)
        self.folder_id = root_id(self.root)
        self.quiet = quiet
        self.scan = scan
        self.report = report
        # The launch snapshot never reads old WAV or project contents.
        with os.scandir(self.root) as files:
            self.retired = {e.inode() for e in files if eligible(e.name)}
        self.states = {}

    def tick(self, now):
        if root_id(self.root) != self.folder_id:
            raise OSError('Working folder changed')
        snapshot = candidates(self.root, self.retired)
        for name in self.states.keys() - snapshot.keys():
            del self.states[name]
        next_item = None
        for name, token in snapshot.items():
            rec = self.states.get(name)
            if rec is None or rec['token'] != token:
                self.states[name] = dict(token=token, due=now + self.quiet, done=False, retries=0)
            elif not rec['done'] and now >= rec['due']:
                # Debounce all transfers concurrently while handling one at a time.
                if next_item is None or rec['due'] < next_item[1]['due']:
                    next_item = name, rec
        if next_item is None:
            return

        name, rec = next_item
        path = self.root / name
        outcome = self.scan(path)
        if root_id(self.root) != self.folder_id:
            raise OSError('Working folder changed')
        if candidate_token(path) != rec['token']:
            self.states.pop(name, None)
            return
        if outcome['status'] == 'retry':
            rec['retries'] += 1
            if rec['retries'] < RETRIES:
                rec['due'] = now + self.quiet * rec['retries']
                return
            self.report('notice', message=f'Could not read {safe_name(name)}. Check it again after the download finishes.')
        elif outcome['status'] in ('ok', 'review'):
            result = check_set(path, self.root, outcome, self.report)
            finish(path, result, self.report)
        rec['done'] = True


class Monitor:
    """Keep the menu app usable if a removable drive disappears."""
    def __init__(self, root, report=emit):
        self.root = root
        self.report = report
        self.watcher = None
        self.offline = False

    def tick(self, now):
        try:
            if self.watcher is None:
                self.watcher = Watch(self.root, report=self.report)
                self.offline = False
                self.report('ready')
            else:
                self.watcher.tick(now)
        except BrokenPipeError:
            raise
        except (OSError, RuntimeError) as error:
            self.watcher = None
            if not self.offline:
                self.offline = True
                if isinstance(error, PermissionError):
                    message = 'Folder access denied. Choose the working folder again.'
                else:
                    message = 'Waiting for the working folder. Reconnect the drive or choose another folder.'
                self.report('offline', message=message)


def controlled_loop(monitor, parent):
    """Read pause/resume only between sets. The original watch baseline survives."""
    paused = False
    buffer = b''
    fd = sys.stdin.fileno()
    poll_at = 0.0
    while os.getppid() == parent:
        now = time.monotonic()
        if not paused and now >= poll_at:
            monitor.tick(now)
            poll_at = time.monotonic() + (3.0 if monitor.offline else POLL)
        timeout = 5.0 if paused else max(0.0, poll_at - time.monotonic())
        if not select.select([fd], [], [], timeout)[0]:
            continue
        received = os.read(fd, 4096)
        if not received:
            return
        commands = (buffer + received).split(b'\n')
        buffer = commands.pop()[:64]
        for line in commands:
            command = line.strip()
            if command == b'pause':
                paused = True
                monitor.report('paused')
            elif command == b'resume':
                paused = False
                poll_at = 0.0
                if monitor.watcher:
                    monitor.report('ready')
                else:
                    # Promptly repeat offline status if still waiting for a drive.
                    monitor.offline = False


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('folder')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--check', metavar='EXPORT')
    mode.add_argument('--control', action='store_true')
    args = parser.parse_args()

    def stop(*_):
        raise SystemExit(0)
    signal.signal(signal.SIGTERM, stop)
    parent = os.getppid()
    try:
        if args.check:
            check_once(args.folder, args.check)
            return
        monitor = Monitor(args.folder)
        if args.control:
            controlled_loop(monitor, parent)
            return
        while os.getppid() == parent:
            monitor.tick(time.monotonic())
            time.sleep(3.0 if monitor.offline else POLL)
    except BrokenPipeError:
        return


if __name__ == '__main__':
    main()
