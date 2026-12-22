"""LoopBridge remote helper. Read from SSH stdin; no installation required."""
import fcntl
import http.client
import os
import re
import shutil
import signal
import stat
import sys
import tempfile
from pathlib import Path

BEGIN = b'# >>> LoopBridge managed proxy >>>\n'
END = b'# <<< LoopBridge managed proxy <<<\n'


def emit(message):
    print('LB1 ' + message, flush=True)


def check_listener(port):
    addresses = []
    for table in ('/proc/net/tcp', '/proc/net/tcp6'):
        if not os.path.exists(table):
            continue
        with open(table) as entries:
            for line in list(entries)[1:]:
                fields = line.split()
                address, number = fields[1].split(':')
                if fields[3] == '0A' and int(number, 16) == port:
                    addresses.append(address)
    if addresses != ['0100007F']:
        raise ValueError('LISTENER')


def verify(port):
    # Require a valid certificate from the destination, not just a CONNECT reply.
    connection = http.client.HTTPSConnection('127.0.0.1', port, timeout=7)
    try:
        connection.set_tunnel('www.google.com', 443)
        connection.request('GET', '/generate_204', headers={'Host': 'www.google.com'})
        response = connection.getresponse()
        if response.status != 204:
            raise OSError('HTTP ' + str(response.status))
        emit('CHECK 204')
    except (OSError, http.client.HTTPException) as exc:
        emit('WARN ' + str(exc).replace('\n', ' ')[:180])
    finally:
        connection.close()


def read_rc(path):
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
            or info.st_nlink != 1 or info.st_size > 2000000):
        raise ValueError('UNSAFE_RC')
    return path.read_bytes()


def replace_rc(path, before, after):
    if after is None:
        if read_rc(path) == before:
            path.unlink()
            return
        raise ValueError('CHANGED')
    fd, temp = tempfile.mkstemp(dir=str(path.parent), prefix='.loopbridge-')
    try:
        with os.fdopen(fd, 'wb') as out:
            out.write(after)
            out.flush()
            os.fsync(out.fileno())
        if before is not None:
            info = path.stat()
            os.chown(temp, info.st_uid, info.st_gid)
            shutil.copystat(str(path), temp)
        if read_rc(path) != before:
            raise ValueError('CHANGED')
        os.replace(temp, str(path))
    finally:
        if os.path.exists(temp):
            os.unlink(temp)


def strip_previous(data):
    if BEGIN not in data and END not in data:
        return data
    if not data.startswith(BEGIN) or data.count(BEGIN) != 1 or data.count(END) != 1:
        raise ValueError('CHANGED')
    block, rest = data.split(END, 1)
    match = re.search(rb'/proc/([0-9]+)/fd/([0-9]+)', block)
    port = re.search(rb'127\.0\.0\.1:([0-9]+)', block)
    if not match or not port or block + END != make_block(
            int(port[1]), int(match[1]), int(match[2])):
        raise ValueError('CHANGED')
    return rest


def make_block(port, pid, fd):
    # The fd identity check makes a leftover block inert after a crash.
    snippet = """if [ -n "${SSH_CONNECTION:-}" ] && [ /proc/%d/fd/%d -ef "$HOME/.config/loopbridge/session.lock" ]; then
    export http_proxy="http://127.0.0.1:%d"
    export https_proxy="$http_proxy" HTTP_PROXY="$http_proxy" HTTPS_PROXY="$http_proxy"
    export no_proxy="localhost,127.0.0.1,::1,169.254.169.254,100.100.100.200,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16${NO_PROXY:+,$NO_PROXY}${no_proxy:+,$no_proxy}"
    export NO_PROXY="$no_proxy"
fi
""" % (pid, fd, port)
    return BEGIN + snippet.encode('ascii') + END


class ShellHook:
    def __init__(self, home, port):
        self.rc = home / '.bashrc'
        folder = home / '.config' / 'loopbridge'
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        info = folder.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o022:
            raise ValueError('UNSAFE_RC')
        self.lock = os.open(str(folder / 'session.lock'), os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        try:
            fcntl.flock(self.lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            os.close(self.lock)
            raise ValueError('BUSY')
        try:
            self.block = make_block(port, os.getpid(), self.lock)
            original = read_rc(self.rc)
            self.created = original is None
            base = strip_previous(original or b'')
            if original is not None:
                backup = folder / 'bashrc.before'
                if not backup.exists():
                    with backup.open('xb') as out:
                        out.write(base)
            replace_rc(self.rc, original, self.block + base)
        except BaseException:
            os.close(self.lock)
            raise

    def close(self):
        try:
            data = read_rc(self.rc)
            if data is None or self.block not in data:
                raise ValueError('CHANGED')
            rest = data.replace(self.block, b'', 1)
            replace_rc(self.rc, data, None if self.created and not rest else rest)
        finally:
            os.close(self.lock)


def main(port, auto):
    os.umask(0o077)
    check_listener(port)
    hook = None

    def stop(*args):
        raise SystemExit(0)

    for sig in (signal.SIGHUP, signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, stop)
    try:
        if auto:
            hook = ShellHook(Path.home(), port)
        emit('READY')
        for command in sys.stdin:
            if command.strip() == 'QUIT':
                break
            if command.strip() == 'CHECK':
                verify(port)
    finally:
        for sig in (signal.SIGHUP, signal.SIGTERM, signal.SIGINT):
            signal.signal(sig, signal.SIG_IGN)
        if hook:
            hook.close()
    emit('BYE')


if __name__ == '__main__':
    try:
        main(int(sys.argv[1]), sys.argv[2] == '1')
    except (ValueError, OSError) as error:
        emit('ERROR ' + str(error).replace('\n', ' ')[:180])
        sys.exit(1)
