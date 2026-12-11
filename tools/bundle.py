# SPDX-License-Identifier: GPL-2.0-or-later
"""Gathers Mach-O files and every library they need into one folder that works anywhere: references become
@rpath/<name> with an @loader_path rpath, the Vulkan loader is replaced by MoltenVK itself (it implements the whole API,
so no loader configuration is needed), and each file is signed again (ad hoc).

    python3 tools/bundle.py [--keep <prefix>] <folder> <file>...

--keep <prefix>: libraries under that prefix (Homebrew's, when Homebrew installs Suisui) are left where they are, and
the Vulkan loader stays (Homebrew configures it). Fails if any other reference points outside the folder or macOS."""
import os
import re
import shutil
import subprocess
import sys

SYSTEM = ('/System/', '/usr/lib/')
# The Vulkan loader looks for drivers through configuration files a bare folder doesn't have: link MoltenVK directly.
REPLACE = {'libvulkan.1.dylib': 'libMoltenVK.dylib'}


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def deps(path):
    """The libraries a Mach-O file loads (its own id excluded)."""
    lines = run('otool', '-L', path).splitlines()[1:]
    names = [l.strip().split(' (')[0] for l in lines]
    own = run('otool', '-D', path).splitlines()[1:]
    return [n for n in names if n not in own]


def rpaths(path):
    out = run('otool', '-l', path)
    return re.findall(r'cmd LC_RPATH\n\s+cmdsize \d+\n\s+path (.+?) \(offset', out)


def resolve(ref, path):
    """An install name as a file on disk, following @rpath and @loader_path."""
    if ref.startswith('@rpath/'):
        for r in rpaths(path):
            r = r.replace('@loader_path', os.path.dirname(path)).replace('@executable_path', os.path.dirname(path))
            candidate = os.path.join(r, ref[len('@rpath/'):])
            if os.path.exists(candidate):
                return os.path.realpath(candidate)
        raise SystemExit(f'{path}: cannot find {ref}')
    if ref.startswith('@loader_path/'):
        return os.path.realpath(os.path.join(os.path.dirname(path), ref[len('@loader_path/'):]))
    return os.path.realpath(ref)


def moltenvk():
    prefix = run('brew', '--prefix', 'molten-vk').strip()
    return os.path.realpath(os.path.join(prefix, 'lib', 'libMoltenVK.dylib'))


KEEP = ()


def main(folder, files):
    os.makedirs(folder, exist_ok=True)
    # Each library is stored under the name others load it by (libavformat.63.dylib), not its file's own
    # (libavformat.63.1.100.dylib, which that name links to).
    todo = [(os.path.basename(f), os.path.realpath(f)) for f in files]
    placed = {}                         # name it is loaded by -> source file
    while todo:
        name, src = todo.pop()
        if name in placed:
            if placed[name] != src and not filecmp(placed[name], src):
                raise SystemExit(f'two different libraries named {name}: {placed[name]} and {src}')
            continue
        placed[name] = src
        for ref in deps(src):
            if ref.startswith(SYSTEM) or ref.startswith(KEEP):
                continue
            base = os.path.basename(ref)
            todo.append((REPLACE[base], moltenvk()) if base in REPLACE else (base, resolve(ref, src)))
    for name, src in placed.items():
        dst = os.path.join(folder, name)
        shutil.copy2(src, dst)
        os.chmod(dst, 0o755)
    for name in placed:
        dst = os.path.join(folder, name)
        args = ['install_name_tool']
        if run('otool', '-D', dst).splitlines()[1:]:
            args += ['-id', f'@rpath/{name}']
        for ref in deps(dst):
            if ref.startswith(SYSTEM) or ref.startswith(KEEP):
                continue
            base = REPLACE.get(os.path.basename(ref), os.path.basename(ref))
            args += ['-change', ref, f'@rpath/{base}']
        for r in rpaths(dst):
            args += ['-delete_rpath', r]
        args += ['-add_rpath', '@loader_path', dst]
        subprocess.run(args, check=True, capture_output=True)
        subprocess.run(['codesign', '-f', '-s', '-', dst], check=True, capture_output=True)
    # Nothing may point outside the folder or macOS itself.
    for name in placed:
        dst = os.path.join(folder, name)
        for ref in deps(dst):
            if not ref.startswith(SYSTEM + KEEP) and not ref.startswith('@rpath/'):
                raise SystemExit(f'{name} still loads {ref}')
            if ref.startswith('@rpath/') and not os.path.exists(os.path.join(folder, ref[len('@rpath/'):])):
                raise SystemExit(f'{name} loads {ref}, which is not in the folder')
    print(f'{len(placed)} files in {folder}')


def filecmp(a, b):
    return open(a, 'rb').read() == open(b, 'rb').read()


if __name__ == '__main__':
    args = sys.argv[1:]
    if args[:1] == ['--keep']:
        KEEP = (args[1].rstrip('/') + '/',)
        REPLACE.clear()
        args = args[2:]
    if len(args) < 2:
        raise SystemExit(__doc__)
    main(args[0], args[1:])
