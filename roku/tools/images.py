"""The Roku channel's images, drawn in the Late Show palette from the app icon and the bundled fonts:
the channel poster (540x405 FHD, 290x218 HD), the splash screens (1920x1080, 1280x720) and the white 9-patch rounded
rectangles the app tints with a Poster's blendColor (SceneGraph rectangles have no corner radius).
usage: python3 roku/tools/images.py   (writes roku/images/; needs Pillow)"""
import math, os
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

ROKU = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPO = os.path.dirname(ROKU)
OUT = os.path.join(ROKU, 'images')
ICON = os.path.join(REPO, 'App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png')
BRICOLAGE = os.path.join(REPO, 'App/Fonts/BricolageGrotesque-Bold.ttf')
HANKEN = os.path.join(REPO, 'App/Fonts/HankenGrotesk-SemiBold.ttf')
BG, INK, ACCENT = (0x14, 0x11, 0x0f), (0xf3, 0xeb, 0xe0), (0xf0, 0xa3, 0x3a)


def backdrop(w, h):
    """The Late Show background with the accent glow from the top left (the store art's radial gradient)."""
    img = Image.new('RGB', (w, h), BG)
    glow = Image.new('L', (w, h), 0)
    d = ImageDraw.Draw(glow)
    rx, ry, cx = w * 0.9, h * 1.1, w * 0.22
    for i in range(60, 0, -1):   # concentric ellipses fading out to 70% of the radii
        f = i / 60
        a = int(0.22 * 255 * max(0, 1 - f / 0.7) if f <= 0.7 else 0)
        d.ellipse([cx - rx * f, -ry * f, cx + rx * f, ry * f], fill=a)
    glow = glow.filter(ImageFilter.GaussianBlur(w / 40))
    return Image.composite(Image.new('RGB', (w, h), ACCENT), img, glow)


def rounded_icon(size):
    icon = Image.open(ICON).convert('RGBA').resize((size, size), Image.LANCZOS)
    mask = Image.new('L', (size * 4, size * 4), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, size * 4 - 1, size * 4 - 1], radius=int(size * 4 * 0.22), fill=255)
    icon.putalpha(mask.resize((size, size), Image.LANCZOS))
    return icon


def lockup(w, h, icon_size, title_size, tag_size, gap):
    """Icon left, "Rerun / Guide" and "TONIGHT'S LINEUP" right, centered (the TV banner's layout)."""
    img = backdrop(w, h).convert('RGBA')
    d = ImageDraw.Draw(img)
    title = ImageFont.truetype(BRICOLAGE, title_size)
    tag = ImageFont.truetype(HANKEN, tag_size)
    lines = ['Rerun', 'Guide']
    tw = max(d.textlength(s, font=title) for s in lines)
    tracking = tag_size * 0.14
    tag_text = 'TONIGHT’S LINEUP'
    tagw = sum(d.textlength(c, font=tag) for c in tag_text) + tracking * (len(tag_text) - 1)
    block_w = icon_size + gap + max(tw, tagw)
    x0 = (w - block_w) / 2
    shadow = Image.new('RGBA', img.size, (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle([x0, (h - icon_size) / 2 + icon_size * 0.06, x0 + icon_size, (h + icon_size) / 2 + icon_size * 0.06],
                                             radius=icon_size * 0.22, fill=(0, 0, 0, 140))
    img = Image.alpha_composite(img, shadow.filter(ImageFilter.GaussianBlur(icon_size * 0.08)))
    img.alpha_composite(rounded_icon(icon_size), (int(x0), int((h - icon_size) / 2)))
    d = ImageDraw.Draw(img)
    tx = x0 + icon_size + gap
    line_h = title_size * 0.98
    text_h = line_h * 2 + tag_size * 1.6
    ty = (h - text_h) / 2 - title_size * 0.12
    for i, s in enumerate(lines):
        d.text((tx, ty + i * line_h), s, font=title, fill=INK)
    cx, cy = tx, ty + line_h * 2 + tag_size * 0.55
    for c in tag_text:
        d.text((cx, cy), c, font=tag, fill=ACCENT)
        cx += d.textlength(c, font=tag) + tracking
    return img.convert('RGB')


def nine_patch(radius, name):
    """A white rounded rectangle as a Roku 9-patch: a 1 px border whose black pixels mark the stretchable middle."""
    inner = radius * 2 + 2
    scale = 4
    big = Image.new('L', (inner * scale, inner * scale), 0)
    ImageDraw.Draw(big).rounded_rectangle([0, 0, inner * scale - 1, inner * scale - 1], radius=radius * scale, fill=255)
    alpha = big.resize((inner, inner), Image.LANCZOS)
    img = Image.new('RGBA', (inner + 2, inner + 2), (0, 0, 0, 0))
    body = Image.new('RGBA', (inner, inner), (255, 255, 255, 255))
    body.putalpha(alpha)
    img.paste(body, (1, 1))
    px = img.load()
    for i in range(1 + radius, 1 + radius + 2):
        px[i, 0] = (0, 0, 0, 255)   # top: stretchable columns
        px[0, i] = (0, 0, 0, 255)   # left: stretchable rows
    img.save(os.path.join(OUT, name), optimize=True)


def save(img, name):
    img.save(os.path.join(OUT, name), optimize=True)


def rounded_mask(w, h, r, scale=4):
    m = Image.new('L', (w * scale, h * scale), 0)
    ImageDraw.Draw(m).rounded_rectangle([0, 0, w * scale - 1, h * scale - 1], radius=r * scale, fill=255)
    return m.resize((w, h), Image.LANCZOS)


def paint(color, alpha):
    img = Image.new('RGBA', alpha.size, color + (0,))
    img.putalpha(alpha)
    return img


def white(alpha):
    return paint((255, 255, 255), alpha)


def stage_images():
    """The guide's and the player's drawn parts that SceneGraph can't do: gradients, scanlines, glyphs."""
    # The Late Show glow behind the guide: radial-gradient(1000px 640px at 380px 300px, rgba(240,163,58,.10), transparent 70%).
    w, h = 1080, 748
    a = Image.new('L', (w, h))
    px = a.load()
    for y in range(h):
        for x in range(w):
            d = math.hypot((x - 380) / 1000, (y - 300) / 640) / 0.7
            px[x, y] = int(255 * 0.10 * max(0.0, 1 - d))
    glow = Image.new('RGBA', (w, h), ACCENT + (0,))
    glow.putalpha(a)
    save(glow, 'glow.png')
    # The tube's picture before art or video: radial-gradient(at 25% 15%) as luminance, tinted with the channel's hue.
    for (w, h, r, name) in ((600, 450, 44, 'tube.png'), (520, 390, 24, 'sheet-art.png'), (640, 360, 0, 'picture.png')):
        lum = Image.new('L', (w, h))
        px = lum.load()
        for y in range(h):
            for x in range(w):
                d = min(1.0, math.hypot((x - 0.25 * w) / w, (y - 0.15 * h) / h) / 1.0)
                v = 1.0 - (1 - 0.48) * (d / 0.55) if d < 0.55 else 0.48 - (0.48 - 0.26) * ((d - 0.55) / 0.45)
                px[x, y] = int(255 * max(0.0, v))
        mask = rounded_mask(w, h, r) if r > 0 else Image.new('L', (w, h), 255)
        img = Image.merge('RGBA', (lum, lum, lum, mask))
        save(img, name)
    # Over real art and video: transparent to 60% black at the bottom, rounded.
    w, h = 600, 450
    scrim = Image.new('RGBA', (w, h), (0, 0, 0, 0))
    am = Image.new('L', (w, h))
    d = ImageDraw.Draw(am)
    for y in range(h):
        f = max(0.0, (y / h - 0.45) / 0.55)
        d.line([(0, y), (w, y)], fill=int(255 * 0.6 * f))
    am = Image.composite(am, Image.new('L', (w, h), 0), rounded_mask(w, h, 44))
    scrim.putalpha(am)
    save(scrim, 'scrim.png')
    # CRT lines over the tube: 2 px on (16% black), 2 px off, under a vignette (55% to 50% black at the edge).
    crt = Image.new('RGBA', (w, h), (0, 0, 0, 0))
    am = Image.new('L', (w, h))
    px = am.load()
    for y in range(h):
        line = 0.16 if y % 4 < 2 else 0.0
        for x in range(w):
            d = math.hypot((x - w / 2) / (w * 0.71), (y - h / 2) / (h * 0.71))
            v = 0.5 * max(0.0, min(1.0, (d - 0.55) / 0.45)) if d > 0.55 else 0.0
            px[x, y] = int(255 * (1 - (1 - line) * (1 - v)))
    am = Image.composite(am, Image.new('L', (w, h), 0), rounded_mask(w, h, 44))
    crt.putalpha(am)
    save(crt, 'crt.png')
    # The tube's corners outside its 44 radius in the background's color: video ignores clips, so they're painted over it.
    corners = Image.new('RGBA', (w, h), BG + (255,))
    inside = rounded_mask(w, h, 44)
    corners.putalpha(Image.eval(inside, lambda v: 255 - v))
    save(corners, 'corners.png')
    # Fades: the grid's bottom fifth into the background (a column stretched to the grid's width), the now line.
    fade = Image.new('RGBA', (4, 424), BG + (0,))
    am = Image.new('L', (4, 424))
    for y in range(424):
        f = max(0.0, (y / 424 - 0.78) / 0.22)
        ImageDraw.Draw(am).line([(0, y), (3, y)], fill=int(255 * f))
    fade.putalpha(am)
    save(fade, 'fade.png')
    now = Image.new('L', (2, 428))
    for y in range(428):
        ImageDraw.Draw(now).line([(0, y), (1, y)], fill=int(255 * (1 - y / 428)))
    save(white(now), 'nowline.png')
    # Remote-key glyphs (white, tinted): OK (ring and its button), Play/Pause, Back, the D-pad's left. 1.5:1, as the web's.
    S = 4
    for name, draw in (('glyph-ok.png', 'ok'), ('glyph-play.png', 'play'), ('glyph-back.png', 'back'), ('glyph-left.png', 'left')):
        gw, gh = 36, 24
        g = Image.new('L', (gw * S, gh * S), 0)
        d = ImageDraw.Draw(g)
        u = gh * S   # the unit square, centered horizontally
        ox = (gw * S - u) / 2
        P = lambda x, y: (ox + x * u, y * u)
        if draw == 'ok':
            d.ellipse([P(0.05, 0.05), P(0.95, 0.95)], outline=255, width=int(0.12 * u))
            d.ellipse([P(0.19, 0.19), P(0.81, 0.81)], fill=255)
        elif draw == 'play':
            d.polygon([P(-0.24, 0.12), P(-0.24, 0.88), P(0.43, 0.5)], fill=255)
            d.rounded_rectangle([P(0.58, 0.09), P(0.87, 0.91)], radius=int(0.05 * u), fill=255)
            d.rounded_rectangle([P(1.0, 0.09), P(1.29, 0.91)], radius=int(0.05 * u), fill=255)
        elif draw == 'back':
            d.line([P(0.61, 0.16), P(0.25, 0.51), P(0.61, 0.86)], fill=255, width=int(0.16 * u), joint='curve')
        else:
            for cx, cy, rr in ((0.55, 0.1, 0.175), (0.9, 0.48, 0.175), (0.55, 0.875, 0.175)):
                d.ellipse([P(cx - rr, cy - rr), P(cx + rr, cy + rr)], outline=255, width=int(0.1 * u))
            d.ellipse([P(0.2 - 0.225, 0.5 - 0.225), P(0.2 + 0.225, 0.5 + 0.225)], fill=255)
        save(white(g.resize((gw, gh), Image.LANCZOS)), name)
    # A circle for round things bigger than the 9-patches' 44 radius (the Profiles avatars).
    c = Image.new('L', (256 * S, 256 * S), 0)
    ImageDraw.Draw(c).ellipse([0, 0, 256 * S - 1, 256 * S - 1], fill=255)
    save(white(c.resize((256, 256), Image.LANCZOS)), 'circle.png')
    # The favorite star and the cells' clipped-edge triangles.
    st = Image.new('L', (22 * S, 22 * S), 0)
    pts = [(.5, 0), (.618, .338), (.976, .345), (.69, .562), (.794, .905), (.5, .7), (.206, .905), (.31, .562), (.024, .345), (.382, .338)]
    ImageDraw.Draw(st).polygon([(x * 22 * S, y * 22 * S) for x, y in pts], fill=255)
    save(white(st.resize((22, 22), Image.LANCZOS)), 'star.png')
    for name, pts in (('tri-left.png', [(12, 0), (0, 9), (12, 18)]), ('tri-right.png', [(0, 0), (12, 9), (0, 18)])):
        t = Image.new('L', (12 * S, 18 * S), 0)
        ImageDraw.Draw(t).polygon([(x * S, y * S) for x, y in pts], fill=255)
        save(white(t.resize((12, 18), Image.LANCZOS)), name)
    # The check mark (SF Symbol "checkmark", 28 pt bold), from the web's Checkmark path: the fonts have no ✓.
    ck = Image.new('L', (29 * S, 27 * S), 0)
    d = ImageDraw.Draw(ck)
    pts = [(29 * .1 * S, 27 * .56 * S), (29 * .37 * S, 27 * .88 * S), (29 * .9 * S, 27 * .1 * S)]
    sw = 3.6 * S
    d.line(pts, fill=255, width=round(sw), joint='curve')
    for x, y in (pts[0], pts[-1]):   # round caps
        d.ellipse([x - sw / 2, y - sw / 2, x + sw / 2, y + sw / 2], fill=255)
    save(white(ck.resize((29, 27), Image.LANCZOS)), 'check.png')


# ---- The loading animation (App/RerunLoader.swift), drawn for components/app/Loader.brs at its 384 size ----
# The art is the icon's 640x480 box on a canvas from y -100 (the ring rises above the TV). At 384 wide k = 0.6, so the
# canvas's pixel (x, y) is art (x / k, y / k - 100). Fixed brand colors: this is the app icon, not themed UI.
STEM = (0xc9, 0xbd, 0xae)
LK, LS = 0.6, 5   # pixels per art unit; supersampling (the stems' width 8 and the knobs' radius 10 come out whole)
EAR_LEN, RING_R = 120.0, 120 / math.pi
# The ears' frames, in 151x120 cells whose top left is the canvas's (121, -4): rest (0), the pop (1 to 31, from .08)
# and the straighten (32 to 54, from .72), one per 1/144 of the loop (60 fps). Loader.brs keys the same times. Cell 55
# is the rest frame with what the TV's nub covers cut away, shown only while the loader fades in.
EAR_TIMES = [0.0] + [0.08 + n / 144 for n in range(1, 32)] + [0.72 + n / 144 for n in range(1, 24)]


def ease_out(x):
    return 1 - (1 - x) ** 3


def ease_in_out(x):
    return 4 * x ** 3 if x < 0.5 else 1 - (-2 * x + 2) ** 3 / 2


def loader_pose(t, crouch=True):
    """RerunLoaderArt.ring(t), t in 0..1 of the 2.4 s loop: the TV's squash sy (about its bottom center) and the two
    ears, each (base x, base y, heading in radians, curvature). crouch=False keeps the ear bases up: Loader.brs drops
    the ears' group with the squash instead (at most 0.37 px off while the ears pop)."""
    seg = lambda a, b: min(1.0, max(0.0, (t - a) / (b - a)))
    sy = 1.0
    if t < 0.06:
        sy = 1 - 0.03 * ease_out(seg(0, 0.06))
    elif t < 0.14:
        sy = 0.97 + 0.03 * ease_out(seg(0.06, 0.14))
    elif 0.88 <= t < 0.92:
        sy = 1 - 0.025 * ease_out(seg(0.88, 0.92))
    elif 0.92 <= t < 0.98:
        sy = 0.975 + 0.025 * ease_out(seg(0.92, 0.98))
    f = kf = phi = 0.0
    if 0.08 <= t < 0.30:
        s = seg(0.08, 0.30)
        f, kf = 1 + 2.70158 * (s - 1) ** 3 + 1.70158 * (s - 1) ** 2, ease_out(s)
    elif 0.30 <= t < 0.72:
        f, kf, phi = 1.0, 1.0, -720 * ease_in_out(seg(0.30, 0.72))
    elif 0.72 <= t < 0.88:
        q = seg(0.72, 0.88)
        f, kf = 1 - q ** 3, 1 - ease_in_out(q)
    lerp = lambda a, b: a + (b - a) * f
    drop = (476 - 84) * (1 - sy) if crouch else 0.0
    k, r = math.pi / EAR_LEN * kf, math.pi / 180
    a = (lerp(320, 320 + RING_R * math.cos((90 + phi) * r)), lerp(84 + drop, -40 + RING_R * math.sin((90 + phi) * r)), lerp(-122, -180 + phi) * r, k)
    b = (lerp(320, 320 + RING_R * math.cos((-90 + phi) * r)), lerp(84 + drop, -40 + RING_R * math.sin((-90 + phi) * r)), lerp(-58, phi) * r, k)
    return sy, a, b


def ear_points(e, n=48):
    """An ear's stem, base to tip: 120 long, straight, or bending on an arc of curvature k (RerunLoaderArt.ear)."""
    bx, by, th, k = e
    s = [EAR_LEN * i / n for i in range(n + 1)]
    if abs(k) < 1e-4:
        return [(bx + d * math.cos(th), by + d * math.sin(th)) for d in s]
    return [(bx + (math.sin(th + k * d) - math.sin(th)) / k, by - (math.cos(th + k * d) - math.cos(th)) / k) for d in s]


def loader_ears(t, ox, oy, w, h):
    """The ears at t (bases up), w x h px with its top left at art (ox, oy), in RerunLoaderArt's order: each ear's stem
    (8 wide, round caps), then its knob (radius 10)."""
    out = Image.new('RGBA', (w, h), (0, 0, 0, 0))
    u = LK * LS
    for e in loader_pose(t, crouch=False)[1:]:
        pts = [((x - ox) * u, (y - oy) * u) for x, y in ear_points(e)]
        stem = Image.new('L', (w * LS, h * LS), 0)
        d = ImageDraw.Draw(stem)
        d.line(pts, fill=255, width=round(8 * u), joint='curve')
        for x, y in (pts[0], pts[-1]):
            d.ellipse([x - 4 * u, y - 4 * u, x + 4 * u, y + 4 * u], fill=255)
        knob = Image.new('L', (w * LS, h * LS), 0)
        x, y = pts[-1]
        ImageDraw.Draw(knob).ellipse([x - 10 * u, y - 10 * u, x + 10 * u, y + 10 * u], fill=255)
        out.alpha_composite(paint(STEM, stem.resize((w, h), Image.LANCZOS)))
        out.alpha_composite(paint(INK, knob.resize((w, h), Image.LANCZOS)))
    return out


def loader_tv():
    """The TV, still (the loop squashes it whole): the nub, the body over its shadow, the screen (gradient, amber glow,
    scan lines), the replay arrow over its glow, the play triangle. Art (-10, 50) to (650, 600), so 396x330."""
    ox, oy, w, h = -10, 50, 396, 330
    u = LK * LS
    P = lambda x, y: ((x - ox) * u, (y - oy) * u)

    def mask(draw):
        m = Image.new('L', (w * LS, h * LS), 0)
        draw(ImageDraw.Draw(m))
        return m.resize((w, h), Image.LANCZOS)

    def rrect(d, x0, y0, x1, y1, rx, ry):   # elliptical corners, rx by ry (the art's 58x62 and 34x38)
        (a, b), (c, e) = P(x0, y0), P(x1, y1)
        rx, ry = rx * u, ry * u
        d.rectangle([a + rx, b, c - rx, e], fill=255)
        d.rectangle([a, b + ry, c, e - ry], fill=255)
        for x, y in ((a, b), (c - 2 * rx, b), (a, e - 2 * ry), (c - 2 * rx, e - 2 * ry)):
            d.ellipse([x, y, x + 2 * rx, y + 2 * ry], fill=255)

    def nub(d):   # the top half of a 68x60 stadium: the body covers its foot
        d.rounded_rectangle([P(286, 72), P(354, 132)], radius=30 * u, fill=255)
        d.rectangle([P(286, 102), P(354, 132)], fill=0)

    def lines(d):   # 3 tall every 7, up from 447 (Swift's and Android's; the web's sit 2 lower)
        for n in range(47):
            d.rectangle([P(100, 447 - 7 * n), P(540, 450 - 7 * n)], fill=255)

    def arrow(d):   # a 270 degree ring (r 87.5, 37 wide, butt ends) from the top clockwise to the left, and its head
        d.pieslice([P(320 - 106, 285 - 106), P(320 + 106, 285 + 106)], -90, 180, fill=255)
        d.ellipse([P(320 - 69, 285 - 69), P(320 + 69, 285 + 69)], fill=0)
        d.polygon([P(256, 198), P(324, 154), P(324, 242)], fill=255)

    out = paint(INK, mask(nub))
    body = mask(lambda d: rrect(d, 74, 94, 566, 476, 58, 62))
    shadow = Image.new('L', (w, h), 0)   # black .55, 30 down, blurred by 30 (the web's standard deviation)
    shadow.paste(body, (0, round(30 * LK)))
    out.alpha_composite(paint((0, 0, 0), shadow.filter(ImageFilter.GaussianBlur(30 * LK)).point(lambda v: round(v * 0.55))))
    out.alpha_composite(paint(INK, body))
    screen = mask(lambda d: rrect(d, 100, 120, 540, 450, 34, 38))
    stops = [(0, (0x3d, 0x30, 0x27)), (0.58, (0x1d, 0x17, 0x13)), (1, (0x11, 0x0d, 0x0b))]
    g = Image.new('RGB', (w, h))
    px = g.load()
    for y in range(h):
        for x in range(w):
            X, Y = ox + (x + 0.5) / LK, oy + (y + 0.5) / LK
            r = min(1.0, math.hypot(X - 240.8, Y - 192.6) / 520)
            (a, ca), (b, cb) = stops[0:2] if r < 0.58 else stops[1:3]
            c = [ca[i] + (cb[i] - ca[i]) * (r - a) / (b - a) for i in range(3)]
            glow = 0.18 * max(0.0, 1 - math.hypot(X - 320, Y - 285) / 240)   # amber .18 to 0 over r 240
            px[x, y] = tuple(round(c[i] * (1 - glow) + ACCENT[i] * glow) for i in range(3))
    g.putalpha(screen)
    out.alpha_composite(g)
    out.alpha_composite(paint((0, 0, 0), ImageChops.multiply(mask(lines), screen).point(lambda v: round(v * 0.22))))
    a = mask(arrow)
    out.alpha_composite(paint(ACCENT, a.filter(ImageFilter.GaussianBlur(8 * LK)).point(lambda v: round(v * 0.75))))
    out.alpha_composite(paint(ACCENT, a))
    out.alpha_composite(paint(INK, mask(lambda d: d.polygon([P(294, 248), P(358, 285), P(294, 322)], fill=255))))
    return out


def loader_images():
    """loader-tv.png, loader-ears.png (the ears' frames, 12 to a row) and loader-ring.png (the ring the spin turns)."""
    pts = lambda t: [p for e in loader_pose(t)[1:] for p in ear_points(e)]
    near = lambda p, q: max(abs(c - d) for v, w in zip(p, q) for c, d in zip(v, w)) < 1e-3

    def turned(t):   # the .30 ring turned about its center by the spin's angle at t
        phi = math.radians(-720 * ease_in_out((t - 0.30) / 0.42))
        return [(320 + (x - 320) * math.cos(phi) - (y + 40) * math.sin(phi), -40 + (x - 320) * math.sin(phi) + (y + 40) * math.cos(phi))
                for x, y in pts(0.30)]

    def framed(t, x, y, w, h, m=3):   # the ears in the w x h box at the canvas's (x, y), with a margin that must stay empty
        f = loader_ears(t, (x - m) / LK, (y - m) / LK - 100, w + 2 * m, h + 2 * m)
        bb = f.getbbox()
        assert m <= bb[0] and m <= bb[1] and bb[2] <= w + m and bb[3] <= h + m, f'the ears at {t} leave their box: {bb}'
        return f.crop((m, m, w + m, h + m))

    # The seams Loader.brs's switches between the frames and the ring rely on: the pop ends on the ring, the spin ends as
    # it began, the loop wraps, and every spin pose is the ring turned about its center.
    assert near(pts(0.2999999), pts(0.30)) and near(pts(0.72), pts(0.30)) and near(pts(0.9999999), pts(0)), 'loader seams'
    assert all(near(pts(t), turned(t)) for t in (0.33, 0.45, 0.51, 0.69)), 'the spin is not a turn of the ring'
    tv = loader_tv()
    save(tv, 'loader-tv.png')
    sheet = Image.new('RGBA', (12 * 151, 5 * 120), (0, 0, 0, 0))
    for n, t in enumerate(EAR_TIMES):
        sheet.paste(framed(t, 121, -4, 151, 120), (n % 12 * 151, n // 12 * 120))
    # Cell 55: the rest frame without what the TV hides, for the fade-in only. SceneGraph fades each poster on its own,
    # so frame 0's stems would show through the nub. The cell's (0, 0) is the TV's (127, -94).
    rest = framed(0.0, 121, -4, 151, 120)
    hid = Image.new('L', rest.size, 0)
    hid.paste(tv.getchannel('A').crop((127, 0, 278, 26)), (0, 94))
    rest.putalpha(ImageChops.multiply(rest.getchannel('A'), ImageChops.invert(hid)))
    sheet.paste(rest, (7 * 151, 4 * 120))
    save(sheet, 'loader-ears.png')
    save(framed(0.30, 160, 4, 64, 64), 'loader-ring.png')   # centered on the ring's center, art (320, -40)


if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    stage_images()
    loader_images()
    # Channel poster: the home screen tile (FHD 540x405, HD 290x218).
    lockup(540, 405, 150, 66, 16, 26).save(os.path.join(OUT, 'icon-fhd.png'), optimize=True)
    lockup(290, 218, 80, 36, 9, 14).save(os.path.join(OUT, 'icon-hd.png'), optimize=True)
    # Splash screens, shown while the channel loads.
    lockup(1920, 1080, 300, 120, 30, 56).save(os.path.join(OUT, 'splash-fhd.png'), optimize=True)
    lockup(1280, 720, 200, 80, 20, 38).save(os.path.join(OUT, 'splash-hd.png'), optimize=True)
    lockup(720, 480, 140, 56, 14, 26).save(os.path.join(OUT, 'splash-sd.png'), optimize=True)
    # Rounded corners for the stage: cells 16, panels 24, the preview tube 44, pills and chips by height.
    for r in (4, 8, 12, 16, 20, 24, 30, 44):
        nine_patch(r, f'r{r}.9.png')
    print('wrote', sorted(os.listdir(OUT)))
