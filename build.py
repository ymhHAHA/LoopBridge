"""Build the Windows x64 MSI and portable ZIP with CPython 3.12 on Windows."""
import hashlib
import os
from pathlib import Path
import zipfile
import msilib as msi
from msilib import schema, sequence, add_data

os.chdir(Path(__file__).resolve().parent)
VERSION = '1.0.0'
NAME = 'LoopBridge-' + VERSION + '-windows-x64'
OUT = Path('dist')
OUT.mkdir(exist_ok=True)
FILES = ['LoopBridge.ps1', 'Tunnel.ps1', 'Main.xaml', 'remote.py', 'LoopBridge.cmd', 'LoopBridge.ico']
PRODUCT = '{62E73A65-70FA-48CD-98A2-FEA9C59506A2}'
COMPONENT = '{F43B993C-B2D4-4BCD-9224-483191C995C2}'


def installer(path):
    db = msi.init_database(str(path), schema, 'LoopBridge', PRODUCT, VERSION, 'LoopBridge')
    summary = db.GetSummaryInformation(10)
    summary.SetProperty(msi.PID_WORDCOUNT, 10)  # Compressed, per-user, no elevated privileges
    summary.Persist()
    add_data(db, 'Property', [
        ('INSTALLLEVEL', '1'), ('ARPNOMODIFY', '1'), ('ARPPRODUCTICON', 'LoopBridge.ico'),
        ('UpgradeCode', '{E593F154-E2C4-460B-89F2-21CDFBECEC6A}')])
    add_data(db, 'Directory', [
        ('TARGETDIR', None, 'SourceDir'),
        ('LocalAppDataFolder', 'TARGETDIR', '.'),
        ('PROGRAMS', 'LocalAppDataFolder', 'Programs'),
        ('APPDIR', 'PROGRAMS', 'LOOPBR~1|LoopBridge'),
        ('ProgramMenuFolder', 'TARGETDIR', '.')])
    add_data(db, 'Feature', [('Main', None, 'LoopBridge', None, 1, 1, 'APPDIR', 0)])
    add_data(db, 'Component', [('Program', COMPONENT, 'APPDIR', 260, None, 'Installed')])
    add_data(db, 'FeatureComponents', [('Main', 'Program')])
    add_data(db, 'Registry', [('Installed', 1, r'Software\LoopBridge', 'Version', VERSION, 'Program')])
    add_data(db, 'RemoveFile', [('CleanDir', 'Program', None, 'APPDIR', 2)])
    cab = msi.CAB('LoopBridge.cab')
    paths = [Path('src', name) for name in FILES] + [Path('README.md')]
    for i, source in enumerate(paths):
        key = 'AppFile' + str(i)
        order, _ = cab.append(str(source.resolve()), source.name, key)
        short = 'LB' + str(i) + source.suffix[:4].upper()
        add_data(db, 'File', [(key, 'Program', short + '|' + source.name,
                              source.stat().st_size, None, None, 512, order)])
    add_data(db, 'Icon', [('LoopBridge.ico', msi.Binary(str(Path('src/LoopBridge.ico').resolve())))])
    add_data(db, 'Shortcut', [
        ('LoopBridge', 'ProgramMenuFolder', 'LOOPBR~1|LoopBridge', 'Program',
         r'[System64Folder]WindowsPowerShell\v1.0\powershell.exe',
         '-NoProfile -STA -File "[#AppFile0]"', 'LoopBridge SSH reverse proxy',
         None, 'LoopBridge.ico', 0, 7, 'APPDIR')])
    add_data(db, 'InstallExecuteSequence', sequence.InstallExecuteSequence)
    add_data(db, 'InstallUISequence', [item for item in sequence.InstallUISequence if item[2] > 0])
    add_data(db, 'AdminExecuteSequence', sequence.AdminExecuteSequence)
    add_data(db, 'AdminUISequence', [item for item in sequence.AdminUISequence if item[2] > 0])
    cab.commit(db)
    db.Commit()


if __name__ == '__main__':
    if not msi.AMD64:
        raise RuntimeError('Build with 64-bit CPython 3.12')
    package = OUT / (NAME + '.msi')
    archive = OUT / (NAME + '-portable.zip')
    installer(package)
    with zipfile.ZipFile(archive, 'w', zipfile.ZIP_DEFLATED) as z:
        for name in FILES:
            z.write(Path('src', name), 'LoopBridge/' + name)
        z.write('README.md', 'LoopBridge/README.md')
    with (OUT / 'SHA256SUMS.txt').open('w', encoding='ascii', newline='\n') as sums:
        for file in (package, archive):
            print(file, file.stat().st_size)
            print(hashlib.sha256(file.read_bytes()).hexdigest(), '  ', file.name, sep='', file=sums)
