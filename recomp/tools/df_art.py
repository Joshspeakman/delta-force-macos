#!/usr/bin/env python3
"""df_art.py <game folder> <art folder> [--no-downloads]

The launch window's and the icon's art (install.sh), written to the data folder's art/ (never to this project):
  logo.png      the game's logo with transparency: from Steam's store page for the game (app 32620 / 32630; logo_2x.png when
                Steam has one, else logo.png); without a download, Delta Force's dagger cut from its own splash screen
                (Dfbase.pff DFSPLASH.PCX); Delta Force 2 then has none (the window writes the title)
  backdrop.jpg  Steam's library background (a red texture for Delta Force, a gold one for Delta Force 2)
  shot.jpg      one of the screenshots on the store page (400x300), for the launch window's banner (a soldier firing at sunset in
                Delta Force, the train firefight in Delta Force 2); without it the banner is the logo on the background
  menu.png/jpg  without that download, the game's own main-menu screen (DF_MAIN.PCX / DF2_MAIN.JPG): the launch
                window's backdrop then (the icon keeps a plain tile; the screen is too busy behind the logo)
  scene-<n>.png/jpg  the backdrop's slides, from the game itself: Delta Force's own menu, loading and campaign screens
                (Dfbase.pff), Delta Force 2's intro (DF2INTRO.BIK, with ffmpeg when it is installed) and its own screens
  portrait.png/jpg  the framed portrait without a download (Delta Force's sniper screen; a frame of Delta Force 2's intro)
  store-portrait.jpg, store-shot-<n>.jpg  Steam's library capsule and the store page's screenshots
Only the standard library: NovaLogic's PFF3 archives and 8-bit PCX images are read here, PNG is written here.
"""
import json, os, shutil, struct, subprocess, sys, tempfile, urllib.request, zlib

def pff_read(path, name):
    """a file from a PFF3 archive: 20-byte header (size, 'PFF3', count, record size, records' offset), then records of
    (deleted, offset, size, time, name[16])"""
    with open(path, 'rb') as f:
        hs, magic, n, rs, ro = struct.unpack('<I4sIII', f.read(20))
        if magic != b'PFF3': return None
        f.seek(ro); recs = f.read(n * rs)
        for k in range(n):
            r = recs[k * rs:(k + 1) * rs]
            dead, off, size, _ = struct.unpack_from('<IIII', r, 0)
            if not dead and r[16:32].split(b'\0')[0].decode('latin1').upper() == name.upper():
                f.seek(off); return f.read(size)
    return None

def pcx_rgb(d):
    """8-bit run-length PCX with its palette at the end (or 24-bit, three planes): width, height, RGB rows"""
    xmin, ymin, xmax, ymax = struct.unpack_from('<HHHH', d, 4); bpp, planes = d[3], d[65]; bpl = struct.unpack_from('<H', d, 66)[0]
    w, h = xmax - xmin + 1, ymax - ymin + 1; i = 128; raw = bytearray(); need = bpl * planes * h
    while len(raw) < need and i < len(d):
        b = d[i]; i += 1
        if b >= 0xc0: raw += bytes([d[i]]) * (b & 0x3f); i += 1
        else: raw.append(b)
    rows = []
    for y in range(h):
        if planes == 1 and bpp == 8:
            pal = d[-768:]; rows.append(b''.join(pal[3 * c:3 * c + 3] for c in raw[y * bpl:y * bpl + w]))
        else:
            base = y * bpl * planes; R, G, B = raw[base:base + w], raw[base + bpl:base + bpl + w], raw[base + 2 * bpl:base + 2 * bpl + w]
            rows.append(bytes(v for t in zip(R, G, B) for v in t))
    return w, h, rows

def png_write(path, w, h, rows, alpha=False):
    def chunk(t, dat): return struct.pack('>I', len(dat)) + t + dat + struct.pack('>I', zlib.crc32(t + dat) & 0xffffffff)
    raw = b''.join(b'\0' + r for r in rows)
    with open(path, 'wb') as f:
        f.write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6 if alpha else 2, 0, 0, 0))
                + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b''))

def download(url, path, magic, least=20000):
    try:
        with urllib.request.urlopen(url, timeout=20) as r: data = r.read()
    except Exception:
        return False
    if not data.startswith(magic) or len(data) < least: return False
    with open(path + '.part', 'wb') as f: f.write(data)
    os.replace(path + '.part', path); return True

SHOTS = {32620: ('0000008793.1920x1080.jpg', 1), 32630: ('0000008812.1920x1080.jpg', 2)}   # (file, index on the store page)

def screenshot(app, out):
    """the banner's screenshot: the one chosen above, or (if Steam renamed it) the same place in the store page's list"""
    name, idx = SHOTS[app]
    if download('https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/%d/%s' % (app, name), out, b'\xff\xd8\xff', 8000): return True
    try:
        with urllib.request.urlopen('https://store.steampowered.com/api/appdetails?appids=%d&filters=screenshots' % app, timeout=20) as r:
            shots = json.load(r)[str(app)]['data']['screenshots']
        return download(shots[min(idx, len(shots) - 1)]['path_full'].split('?')[0], out, b'\xff\xd8\xff', 8000)
    except Exception:
        return False

def dagger(game, out):
    """Delta Force's logo from its splash screen (the dagger and the name on the left; the right half is text): the
    dark red background made transparent around it"""
    d = pff_read(os.path.join(game, 'Dfbase.pff'), 'DFSPLASH.PCX')
    if not d: return False
    w, h, rows = pcx_rgb(d); x0, x1, y0, y1 = 30, 350, 20, 420
    out_rows = []
    for y in range(y0, y1):
        r = rows[y]; line = bytearray()
        for x in range(x0, x1):
            R, G, B = r[3 * x], r[3 * x + 1], r[3 * x + 2]
            reddish = R > G + 25 and R > B + 25 and max(G, B) < 90          # the backdrop's dark red
            a = 0 if reddish or (R + G + B) < 60 else 255
            line += bytes((R, G, B, a))
        out_rows.append(bytes(line))
    png_write(out, x1 - x0, y1 - y0, out_rows, alpha=True); return True

DF1_SCENES = ['SNIPER.PCX', 'MENU.PCX']           # (the other screens are mostly the menus' empty panels)
DF2_SCENES = ['DF2_MAIN.JPG']
DF2_INTRO = [12, 22, 30, 40, 66]          # seconds into DF2INTRO.BIK
def scenes(game, art, df2):
    """the slides from the game's own files: menu and loading screens; Delta Force 2's intro"""
    n = 0
    if df2:
        ffmpeg = shutil.which('ffmpeg') or next((p for p in ('/opt/homebrew/bin/ffmpeg', '/usr/local/bin/ffmpeg') if os.path.exists(p)), None)
        intro = next((os.path.join(game, f) for f in os.listdir(game) if f.lower() == 'df2intro.bik'), None)
        for t in DF2_INTRO if ffmpeg and intro else []:
            out = os.path.join(art, 'scene-%d.jpg' % (n + 1))
            if not os.path.exists(out):
                subprocess.run([ffmpeg, '-v', 'error', '-y', '-ss', str(t), '-i', intro, '-frames:v', '1', '-vf', 'scale=1280:-2:flags=lanczos,unsharp=5:5:0.6', '-q:v', '2', out + '.part.jpg'], capture_output=True)
                if os.path.exists(out + '.part.jpg') and os.path.getsize(out + '.part.jpg') > 15000: os.replace(out + '.part.jpg', out)
                elif os.path.exists(out + '.part.jpg'): os.remove(out + '.part.jpg')
            if os.path.exists(out): n += 1
        if ffmpeg and intro and not os.path.exists(os.path.join(art, 'portrait.jpg')):
            subprocess.run([ffmpeg, '-v', 'error', '-y', '-ss', '30', '-i', intro, '-frames:v', '1', '-q:v', '2', os.path.join(art, 'portrait.jpg')], capture_output=True)
        for name in DF2_SCENES:
            d = pff_read(os.path.join(game, 'Df2.pff'), name)
            if d and len(d) > 20000: n += 1; open(os.path.join(art, 'scene-%d.jpg' % n), 'wb').write(d)
    else:
        for name in DF1_SCENES:
            d = pff_read(os.path.join(game, 'Dfbase.pff'), name)
            if not d: continue
            n += 1; out = os.path.join(art, 'scene-%d.png' % n)
            if not os.path.exists(out): png_write(out, *pcx_rgb(d))
            if name == 'SNIPER.PCX' and not os.path.exists(os.path.join(art, 'portrait.png')): png_write(os.path.join(art, 'portrait.png'), *pcx_rgb(d))
    return n

def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]; nodl = '--no-downloads' in sys.argv
    game, art = args[0], args[1]; os.makedirs(art, exist_ok=True)
    df2 = os.path.exists(os.path.join(game, 'Df2.exe')); app = 32630 if df2 else 32620
    cdn = 'https://cdn.cloudflare.steamstatic.com/steam/apps/%d/' % app
    got = []
    # the logo: Steam's double-size one first (Delta Force 2's: 1280x720, sharp in the launch window's title on a Retina
    # display; Delta Force has none, 404), else the 1x one
    if not nodl and any(download(cdn + n, os.path.join(art, 'logo.png'), b'\x89PNG') for n in ('logo_2x.png', 'logo.png')): got.append('logo (Steam)')
    if not nodl and download(cdn + 'library_hero.jpg', os.path.join(art, 'backdrop.jpg'), b'\xff\xd8\xff'): got.append('backdrop (Steam)')
    if not nodl and screenshot(app, os.path.join(art, 'shot.jpg')): got.append('screenshot (Steam)')
    if not os.path.exists(os.path.join(art, 'logo.png')) and not df2 and dagger(game, os.path.join(art, 'logo.png')): got.append('logo (splash screen)')
    if not os.path.exists(os.path.join(art, 'backdrop.jpg')):
        if df2:
            d = pff_read(os.path.join(game, 'Df2.pff'), 'DF2_MAIN.JPG')
            if d: open(os.path.join(art, 'menu.jpg'), 'wb').write(d); got.append('backdrop (main menu)')
        else:
            d = pff_read(os.path.join(game, 'Dfbase.pff'), 'DF_MAIN.PCX')
            if d: png_write(os.path.join(art, 'menu.png'), *pcx_rgb(d)); got.append('backdrop (main menu)')
    if not nodl and download(cdn.replace('cdn.cloudflare.steamstatic.com/steam', 'shared.akamai.steamstatic.com/store_item_assets/steam') + 'library_600x900_2x.jpg',
                             os.path.join(art, 'store-portrait.jpg'), b'\xff\xd8\xff'): got.append('capsule (Steam)')
    if not nodl:
        try:
            with urllib.request.urlopen('https://store.steampowered.com/api/appdetails?appids=%d&filters=screenshots' % app, timeout=20) as r:
                shots = [x['path_full'].split('?')[0] for x in json.load(r)[str(app)]['data']['screenshots']]
        except Exception:
            shots = []
        for k, u in enumerate(shots[:6]):
            if download(u, os.path.join(art, 'store-shot-%d.jpg' % (k + 1)), b'\xff\xd8\xff', 8000): got.append('screenshot %d (Steam)' % (k + 1))
    k = scenes(game, art, df2)
    if k: got.append('%d slides (the game)' % k)
    print(', '.join(got) or 'none')
    return 0 if got else 1

if __name__ == '__main__':
    sys.exit(main())
