# Use a disposable HOME on the SSH host in tests.
import os
import tempfile
import subprocess
temp_home = tempfile.TemporaryDirectory(prefix='loopbridge-test-')
sandbox = temp_home.name
os.environ['HOME'] = sandbox
with open(sandbox + '/.bashrc', 'wb') as fh:
    fh.write(b'# original\n[ -z "$PS1" ] && return\n')
