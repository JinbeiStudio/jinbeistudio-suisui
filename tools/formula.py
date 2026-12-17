# SPDX-License-Identifier: GPL-2.0-or-later
"""Writes the Homebrew formula (Formula/mpv-suisui.rb) for a release: mpv with Suisui, built from source, every
source pinned (Suisui's tag, CB1 at CB1.pin, FFmpeg and libplacebo as CB1 pins them, mpv at mpv.pin, libplacebo's
jinja2/markupsafe). Downloads what it must hash. Run by the release workflow:

    python3 tools/formula.py <version> <Suisui source tarball URL>
"""
import hashlib
import json
import os
import sys
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PY = {'jinja2': '3.1.6', 'markupsafe': '3.0.3', 'glad2': '2.0.8'}


def sha256_of(url):
    h = hashlib.sha256()
    with urllib.request.urlopen(url) as r:
        for chunk in iter(lambda: r.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def sdist(name, version):
    info = json.load(urllib.request.urlopen(f'https://pypi.org/pypi/{name}/{version}/json'))
    s = next(u for u in info['urls'] if u['packagetype'] == 'sdist')
    return s['url'], s['digests']['sha256']


def read(*p):
    return open(os.path.join(ROOT, *p)).read()


def main(version, url):
    cb1 = read('engines/cb1/CB1.pin').strip()
    deps = json.loads(read('engines/cb1/CB1/config/dependencies.json'))
    mpv_repo, mpv_ref = read('players/mpv/mpv.pin').split()[:2]
    mpv_url = f'{mpv_repo.removesuffix(".git")}/archive/refs/tags/{mpv_ref}.tar.gz'
    cb1_url = f'https://github.com/CroqueMr/CB1/archive/{cb1}.tar.gz'
    resources = [
        ('cb1', cb1_url, sha256_of(cb1_url)),
        ('ffmpeg', deps['ffmpeg']['source_url'], deps['ffmpeg']['archive_sha256']),
        ('libplacebo', deps['libplacebo']['source_url'], deps['libplacebo']['archive_sha256']),
        ('mpv', mpv_url, sha256_of(mpv_url)),
    ] + [(n, *sdist(n, v)) for n, v in PY.items()]
    # CB1's integration overlays for libplacebo (LibreELEC × CB1 tree at its pinned revision), each pinned by SHA-256.
    ov = deps['libplacebo'].get('integration_overlays') or {}
    base = (ov.get('repository', '').replace('https://github.com/', 'https://raw.githubusercontent.com/') + '/' +
            ov.get('revision', '') + '/' + ov.get('directory', ''))
    overlays = [(f'overlay-{n}', f'{base}/{n}', h) for n, h in (ov.get('patches') or {}).items()]
    resources += overlays
    blocks = '\n'.join(f'''  resource "{n}" do
    url "{u}"
    sha256 "{s}"
  end
''' for n, u, s in resources)
    formula = read('tools/formula.rb.in').replace('@URL@', url).replace('@SHA256@', sha256_of(url)) \
        .replace('@VERSION@', version.removeprefix('v')).replace('@RESOURCES@\n', blocks) \
        .replace('@FFMPEG_ARCHIVE@', deps['ffmpeg']['archive']).replace('@LIBPLACEBO_ARCHIVE@', deps['libplacebo']['archive']) \
        .replace('@OVERLAYS@\n', ''.join(f'    cp resource("{n}").cached_download, cb1/"downloads/{n}"\n' for n, _, _ in overlays))
    os.makedirs(os.path.join(ROOT, 'Formula'), exist_ok=True)
    with open(os.path.join(ROOT, 'Formula', 'mpv-suisui.rb'), 'w') as f:
        f.write(formula)
    print('wrote Formula/mpv-suisui.rb')


if __name__ == '__main__':
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    main(*sys.argv[1:])
