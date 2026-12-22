from pathlib import Path
import socket
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'src'))
import remote


class RemoteTests(unittest.TestCase):
    def setUp(self):
        sandbox = tempfile.TemporaryDirectory()
        self.addCleanup(sandbox.cleanup)
        self.home = Path(sandbox.name)
        with socket.socket() as probe:
            probe.bind(('127.0.0.1', 0))
            self.port = probe.getsockname()[1]
        self.rc = self.home / '.bashrc'

    def test_preserves_changes_and_backup(self):
        self.rc.write_bytes(b'# Personal config\n')
        self.rc.chmod(0o640)
        hook = remote.ShellHook(self.home, self.port)
        with self.rc.open('ab') as rc:
            rc.write(b'export TEST=1\n')
        hook.close()
        self.assertEqual(self.rc.read_bytes(), b'# Personal config\nexport TEST=1\n')
        self.assertEqual(self.rc.stat().st_mode & 0o777, 0o640)
        self.assertEqual((self.home / '.config/loopbridge/bashrc.before').read_bytes(),
                         b'# Personal config\n')

    def test_lock(self):
        hook = remote.ShellHook(self.home, self.port)
        with self.assertRaisesRegex(ValueError, 'BUSY'):
            remote.ShellHook(self.home, self.port + 1)
        hook.close()
        self.assertFalse(self.rc.exists())

    def test_stale(self):
        self.rc.write_bytes(remote.make_block(self.port, 1234, 8) + b'# config')
        hook = remote.ShellHook(self.home, self.port + 1)
        self.assertEqual(self.rc.read_bytes().count(remote.BEGIN), 1)
        hook.close()
        self.assertEqual(self.rc.read_bytes(), b'# config')

    def test_refuse_modified_block(self):
        self.rc.write_bytes(remote.BEGIN + b'# user edits\n' + remote.END)
        with self.assertRaisesRegex(ValueError, 'CHANGED'):
            remote.ShellHook(self.home, self.port)

    def test_refuse_symlink(self):
        self.rc.symlink_to(self.home / 'other')
        with self.assertRaisesRegex(ValueError, 'UNSAFE_RC'):
            remote.ShellHook(self.home, self.port)

    def test_listener(self):
        with socket.socket() as server:
            server.bind(('127.0.0.1', 0))
            number = server.getsockname()[1]
            with self.assertRaisesRegex(ValueError, 'LISTENER'):
                remote.check_listener(number)
            server.listen(1)
            remote.check_listener(number)


if __name__ == '__main__':
    unittest.main(verbosity=2)
