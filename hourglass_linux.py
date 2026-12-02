#!/usr/bin/env python3
"""Đồng hồ cát 08:30 -> 17:30 cho Ubuntu (GTK3 + cairo), bản tương đương hourglass.ps1.

Cần:  sudo apt install python3-gi python3-gi-cairo gir1.2-gtk-3.0   (thường có sẵn trên Ubuntu Desktop)
Chạy: python3 hourglass_linux.py [--url http://server/events --token abc] [--demo]
      Kéo thả để di chuyển, chuột phải: trạng thái server / Thoát. Rê chuột vào để xem phần trăm.
      --demo                chạy nhanh cả ngày trong ~1 phút
      --at 11:30[:SS]       giả lập giờ bắt đầu từ mốc này (để thử lời nhắn)
      --png out.png         chỉ vẽ ra 1 ảnh (kết hợp --at) rồi thoát
      --install-autostart   tạo ~/.config/autostart/hourglass.desktop để tự chạy khi đăng nhập
Ghi chú: cần chạy trên X11 (hoặc XWayland); bản này tự đặt GDK_BACKEND=x11 để luôn nằm trên cùng.
"""
import argparse, json, logging, logging.handlers, math, os, queue, random, sys, threading, time, urllib.error, urllib.request
from datetime import datetime

os.environ.setdefault('GDK_BACKEND', 'x11')
import gi
gi.require_version('Gtk', '3.0'); gi.require_version('Gdk', '3.0')
gi.require_version('Pango', '1.0'); gi.require_version('PangoCairo', '1.0')
import cairo
from gi.repository import Gtk, Gdk, GLib, Pango, PangoCairo

# ---------------- cấu hình ----------------
SSE_URL = os.environ.get('HOURGLASS_URL', 'http://16.178.57.233:8787/events')  # <-- ĐỔI thành địa chỉ server thật; '' = tắt push
SSE_TOKEN = os.environ.get('HOURGLASS_TOKEN', 'hungnv123')                  # <-- ĐỔI thành token thật
SCHED_FROM_SERVER = True   # server nối được -> server tự gửi lời nhắn theo giờ; mất kết nối -> dùng mặc định
SSE_RETRIES = 3            # mất kết nối: thử lại 3 lần
SSE_RETRY_GAP = 5          # cách nhau 5 giây
SSE_RETRY_MIN = 30         # vẫn lỗi -> nghỉ 30 phút rồi kiểm tra lại
DEFAULT_DISPLAY = 30       # server/push không gửi time_display thì hiện 30 giây

START_S = 8 * 3600 + 30 * 60
END_S = 17 * 3600 + 30 * 60

# Lời nhắn mặc định (dùng khi không nối được server; server cũng gửi đúng lịch này).
# giờ, phút, thời gian hiện (GIÂY), (chỗ trống), nội dung, biểu cảm
MSGS = [
    (8, 30, 600, 'sched',  'Chào buổi sáng, người đẹp ơi~', 'open'),
    (11, 25, 300, 'sched', 'Sắp nghỉ trưa rồi, ăn ngon nhé!', 'happy'),
    (13, 0, 600, 'sched',  'Chào buổi chiều! Nắng ghen với nụ cười em~', 'heart'),
    (15, 30, 120, 'sched', 'Nghỉ tí, uống gì ngọt ngọt nha!', 'relax'),
    (17, 0, 60, 'sched',   'Cố lên, sắp được về rồi!', 'star'),
    (17, 30, 1800, 'sched', 'Yê! Hết giờ rồi, về thôi nào!', 'cheer'),
]
FACES = ('happy', 'cheer', 'open', 'heart', 'relax', 'star', 'smile')
FONT = 'Nunito, Quicksand, Noto Sans, DejaVu Sans'
W, H = 160, 290

# ---------------- đồng hồ ----------------
class Clock:
    def __init__(self, demo=False, at=None):
        self.demo = demo
        self.t0 = time.monotonic()
        self.offset = 0.0
        if at:
            parts = [int(x) for x in at.split(':')] + [0, 0]
            target = parts[0] * 3600 + parts[1] * 60 + parts[2]
            self.offset = target - self._real()
        elif demo:
            self.offset = START_S - self._real()
    @staticmethod
    def _real():
        n = datetime.now()
        return n.hour * 3600 + n.minute * 60 + n.second + n.microsecond / 1e6
    def now(self):
        if self.demo:
            return START_S + (time.monotonic() - self.t0) * 540
        return (self._real() + self.offset) % 86400
    def anim(self):
        return time.monotonic() - self.t0

def progress(now):
    return max(0.0, min(1.0, (now - START_S) / (END_S - START_S)))

def scheduled_bubble(now, demo):
    for e in reversed(MSGS):
        el = now - (e[0] * 3600 + e[1] * 60)
        if el < 0:
            continue
        if demo:
            if el < 5400:      # demo: ~10 giây thật
                return e
            continue
        if el < e[2]:
            return e
    return None

# ---------------- vẽ (cairo) ----------------
def col(cr, a, r, g, b):
    cr.set_source_rgba(r / 255, g / 255, b / 255, a / 255)

def rrect(cr, x, y, w, h, r):
    cr.new_sub_path()
    cr.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    cr.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    cr.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    cr.arc(x + r, y + r, r, math.pi, 1.5 * math.pi)
    cr.close_path()

def ellipse(cr, x, y, w, h):
    cr.save(); cr.translate(x + w / 2, y + h / 2); cr.scale(w / 2, h / 2)
    cr.new_sub_path(); cr.arc(0, 0, 1, 0, 2 * math.pi); cr.restore()

def pie(cr, x, y, w, h, start, sweep):
    cr.save(); cr.translate(x + w / 2, y + h / 2); cr.scale(w / 2, h / 2)
    cr.move_to(0, 0); cr.arc(0, 0, 1, math.radians(start), math.radians(start + sweep)); cr.close_path(); cr.restore()

def arc_path(cr, x, y, w, h, start, sweep):
    cr.save(); cr.translate(x + w / 2, y + h / 2); cr.scale(w / 2, h / 2)
    cr.new_sub_path(); cr.arc(0, 0, 1, math.radians(start), math.radians(start + sweep)); cr.restore()

def fill_ellipse(cr, x, y, w, h):
    ellipse(cr, x, y, w, h); cr.fill()

def stroke_arc(cr, x, y, w, h, start, sweep, width=2):
    arc_path(cr, x, y, w, h, start, sweep)
    cr.set_line_width(width); cr.set_line_cap(cairo.LINE_CAP_ROUND); cr.stroke()

def get_w(t):
    return 3 + 35 * max(0.0, math.sin(math.pi * t)) ** 0.8

def bulb_pts(flip):
    pts = []
    for side in (-1, 1):
        idx = range(41) if side < 0 else range(40, -1, -1)
        for i in idx:
            t = i / 40; y = 90 - 76 * t
            if flip: y = 180 - y
            pts.append((60 + side * get_w(t), y))
    return pts

def poly_path(cr, pts):
    cr.move_to(*pts[0])
    for p in pts[1:]: cr.line_to(*p)
    cr.close_path()

def star(cr, cx, cy, r):
    for i in range(8):
        rad = r if i % 2 == 0 else r * 0.3
        a = math.pi / 4 * i - math.pi / 2
        (cr.move_to if i == 0 else cr.line_to)(cx + rad * math.cos(a), cy + rad * math.sin(a))
    cr.close_path(); cr.fill()

def heart(cr, cx, cy, s):
    fill_ellipse(cr, cx - s, cy - s, s, s); fill_ellipse(cr, cx, cy - s, s, s)
    cr.move_to(cx - s, cy - s * 0.35); cr.line_to(cx + s, cy - s * 0.35); cr.line_to(cx, cy + s * 0.95)
    cr.close_path(); cr.fill()

_PANGO_OK = True

def _text_fallback(cr, s, x, y, w, h, px, rgba):
    """Vẽ chữ bằng cairo thuần khi thiếu python3-gi-cairo (căn giữa, tự xuống dòng)."""
    cr.save(); cr.select_font_face('Noto Sans', cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
    cr.set_font_size(px * 0.95); cr.set_source_rgba(*rgba)
    lines, cur = [], ''
    for word in s.split():
        t = (cur + ' ' + word).strip()
        if cr.text_extents(t).x_advance <= w or not cur: cur = t
        else: lines.append(cur); cur = word
    lines.append(cur)
    lh = px * 1.25; y0 = y + (h - lh * len(lines)) / 2 + px * 0.95
    for i, ln in enumerate(lines):
        cr.move_to(x + (w - cr.text_extents(ln).x_advance) / 2, y0 + i * lh); cr.show_text(ln)
    cr.restore()

def text(cr, s, x, y, w, h, px, rgba, align=None):
    global _PANGO_OK
    if _PANGO_OK:
        try:
            lay = PangoCairo.create_layout(cr)
            fd = Pango.FontDescription(FONT + ' Bold'); fd.set_absolute_size(px * Pango.SCALE)
            lay.set_font_description(fd); lay.set_width(int(w * Pango.SCALE)); lay.set_alignment(Pango.Alignment.CENTER)
            lay.set_wrap(Pango.WrapMode.WORD_CHAR); lay.set_text(s, -1)
            tw, th = lay.get_pixel_size()
            cr.save(); cr.move_to(x, y + (h - th) / 2); cr.set_source_rgba(*rgba)
            PangoCairo.show_layout(cr, lay); cr.restore()
            return
        except KeyError:
            _PANGO_OK = False
    _text_fallback(cr, s, x, y, w, h, px, rgba)

def draw_bowl(cr, x, y):
    col(cr, 255, 255, 255, 255); pie(cr, x - 15, y - 19, 30, 30, 180, 180); cr.fill()
    col(cr, 255, 214, 150, 105); pie(cr, x - 17, y - 17, 34, 34, 0, 180); cr.fill()
    col(cr, 255, 150, 95, 65); stroke_arc(cr, x - 17, y - 17, 34, 34, 0, 180)
    cr.move_to(x - 2, y - 8); cr.line_to(x + 16, y - 24); cr.stroke()
    cr.move_to(x + 3, y - 8); cr.line_to(x + 21, y - 22); cr.stroke()

def draw_coffee(cr, x, y):
    rrect(cr, x - 13, y - 12, 24, 22, 5); col(cr, 255, 255, 255, 255); cr.fill_preserve()
    col(cr, 255, 150, 95, 65); cr.set_line_width(2); cr.stroke()
    rrect(cr, x - 13, y - 12, 24, 9, 4); col(cr, 255, 214, 150, 105); cr.fill()
    col(cr, 255, 150, 95, 65); stroke_arc(cr, x + 5, y - 7, 12, 12, -90, 180)
    col(cr, 200, 200, 180, 180); cr.set_line_width(1.6)
    for dx in (-8, -1, 6):
        cr.move_to(x + dx, y - 16)
        cr.curve_to(x + dx - 4, y - 22, x + dx + 4, y - 28, x + dx, y - 34); cr.stroke()

def draw_confetti(cr, sec):
    rnd = random.Random(4)
    cols = [(255, 255, 120, 140), (255, 120, 190, 255), (255, 190, 150, 240), (255, 150, 220, 150), (255, 255, 214, 90)]
    for _ in range(16):
        x = 4 + rnd.random() * 152; y0 = rnd.random() * 150; ang = rnd.random() * 180
        c = cols[rnd.randrange(5)]
        y = 50 + ((y0 + sec * 25) % 150)
        cr.save(); cr.translate(x, y); cr.rotate(math.radians(ang + sec * 60))
        col(cr, *c); cr.rectangle(-3, -2, 6, 4); cr.fill(); cr.restore()

def draw_decor(cr, face, sec):
    if face in ('open', 'heart'):
        pts = [(10, 110, 6), (152, 150, 5), (150, 225, 6)] if face == 'open' else \
              [(150, 110, 6), (12, 150, 6), (10, 222, 5), (148, 205, 6)]
        col(cr, 255, 250, 140, 175)
        for x, y, s in pts: heart(cr, x, y, s)
    elif face == 'happy':
        cr.save(); cr.translate(14, 205); cr.scale(.68, .68); draw_bowl(cr, 0, 0); cr.restore()
    elif face == 'relax':
        cr.save(); cr.translate(14, 225); cr.scale(.68, .68); draw_coffee(cr, 0, 0); cr.restore()
    elif face == 'star':
        col(cr, 255, 255, 214, 90)
        for x, y, r in ((16, 160, 6), (30, 140, 4), (146, 175, 5)): star(cr, x, y, r)
    elif face == 'cheer':
        draw_confetti(cr, sec)

def draw(cr, now, sec, bubble, hover, blink):
    """bubble = (text, face) hoặc None."""
    p = progress(now)
    done = now >= END_S
    cr.set_antialias(cairo.ANTIALIAS_BEST)
    bob = (3.0 if bubble else 1.5) * math.sin(sec * 2.4)
    tilt = 1.2 * math.sin(sec * 0.8)
    cr.save()
    cr.translate(20, 60 + bob)
    cr.translate(60, 110); cr.rotate(math.radians(tilt)); cr.translate(-60, -110)
    top, bot = bulb_pts(False), bulb_pts(True)

    # bóng + chân
    col(cr, 40, 120, 100, 150); fill_ellipse(cr, 18, 176, 84, 9)
    for fx in (24, 84):
        ellipse(cr, fx, 171, 12, 9); col(cr, 255, 214, 150, 105); cr.fill_preserve()
        col(cr, 255, 150, 95, 65); cr.set_line_width(2); cr.stroke()

    # kính
    col(cr, 235, 232, 245, 255)
    for q in (top, bot): poly_path(cr, q); cr.fill()

    # cát
    dots = [(46, 66), (76, 58), (58, 78), (72, 74), (40, 80), (84, 70)]
    sand_lo = (255 / 255, 214 / 255, 100 / 255); sand_hi = (247 / 255, 184 / 255, 52 / 255)
    h_top = (1 - p) * 76
    if h_top > 1:
        cr.save(); poly_path(cr, top); cr.clip(); cr.rectangle(0, 90 - h_top, 120, h_top + 1); cr.clip()
        g = cairo.LinearGradient(0, 90 - h_top, 0, 90); g.add_color_stop_rgb(0, *sand_lo); g.add_color_stop_rgb(1, *sand_hi)
        cr.set_source(g); cr.paint()
        col(cr, 150, 255, 255, 255)
        for dx, dy in dots: fill_ellipse(cr, dx, dy, 3, 3)
        cr.restore()
    h_bot = p * 76
    if h_bot > 1:
        cr.save(); poly_path(cr, bot); cr.clip(); cr.rectangle(0, 166 - h_bot, 120, h_bot + 1); cr.clip()
        g = cairo.LinearGradient(0, 166 - h_bot, 0, 166); g.add_color_stop_rgb(0, *sand_lo); g.add_color_stop_rgb(1, *sand_hi)
        cr.set_source(g); cr.paint()
        col(cr, 150, 255, 255, 255)
        for dx, dy in dots: fill_ellipse(cr, dx, 180 - dy - 3, 3, 3)
        col(cr, 255, 255, 222, 120); fill_ellipse(cr, 36, 166 - h_bot - 5, 48, 10)
        cr.restore()
    if 0 < p < 1:
        col(cr, 255, 250, 196, 70); cr.set_line_width(2); cr.move_to(60, 88); cr.line_to(60, 166 - h_bot); cr.stroke()
        L = 76 - h_bot
        if L > 6:
            col(cr, 255, 255, 222, 120)
            for k in range(4):
                gy = 90 + ((sec * 45 + k * L / 4) % L); fill_ellipse(cr, 58.5, gy - 1.5, 3, 3)

    # viền + điểm sáng
    col(cr, 255, 130, 150, 185); cr.set_line_width(2.5); cr.set_line_join(cairo.LINE_JOIN_ROUND)
    for q in (top, bot): poly_path(cr, q); cr.stroke()
    col(cr, 190, 255, 255, 255); cr.set_line_width(3); cr.set_line_cap(cairo.LINE_CAP_ROUND)
    for flip in (False, True):
        for n, i in enumerate(range(10, 33)):
            t = i / 40; y = 90 - 76 * t
            if flip: y = 180 - y
            (cr.move_to if n == 0 else cr.line_to)(60 - get_w(t) * .72, y)
        cr.stroke()

    # mặt
    face = 'cheer' if done else (bubble[1] if bubble else 'smile')
    col(cr, 170, 255, 150, 170); fill_ellipse(cr, 36, 57, 10, 6); fill_ellipse(cr, 74, 57, 10, 6)
    eyes, mouth = {'happy': ('arc', 'open'), 'cheer': ('arc', 'grin'), 'open': ('dot', 'open'),
                   'heart': ('heart', 'smile'), 'relax': ('dot', 'cat'), 'star': ('star', 'open')}.get(face, ('dot', 'smile'))
    if eyes == 'dot' and blink: eyes = 'line'
    ink = (255, 90, 60, 70)
    col(cr, *ink)
    if eyes == 'arc':
        stroke_arc(cr, 42, 49, 9, 8, 200, 140); stroke_arc(cr, 69, 49, 9, 8, 200, 140)
    elif eyes == 'line':
        cr.set_line_width(2); cr.set_line_cap(cairo.LINE_CAP_ROUND)
        cr.move_to(43, 53); cr.line_to(50, 53); cr.stroke(); cr.move_to(70, 53); cr.line_to(77, 53); cr.stroke()
    elif eyes == 'heart':
        col(cr, 255, 245, 90, 130); heart(cr, 47, 53, 4.5); heart(cr, 73, 53, 4.5)
    elif eyes == 'star':
        star(cr, 47, 52.5, 6); star(cr, 73, 52.5, 6)
    else:
        fill_ellipse(cr, 43, 48, 8, 9); fill_ellipse(cr, 69, 48, 8, 9)
        col(cr, 255, 255, 255, 255); fill_ellipse(cr, 45, 49.5, 3, 3); fill_ellipse(cr, 71, 49.5, 3, 3)
    col(cr, *ink)
    if mouth in ('grin', 'open'):
        x, y, w, h = (51, 54, 18, 14) if mouth == 'grin' else (53, 54, 14, 12)
        pie(cr, x, y, w, h, 0, 180); cr.fill()
        cr.save(); pie(cr, x, y, w, h, 0, 180); cr.clip(); col(cr, 255, 255, 130, 150)
        if mouth == 'grin': fill_ellipse(cr, 55, 63.5, 10, 5.5)
        else: fill_ellipse(cr, 56, 62, 8, 4.5)
        cr.restore()
    elif mouth == 'cat':
        stroke_arc(cr, 53, 54, 7, 6, 0, 180); stroke_arc(cr, 60, 54, 7, 6, 0, 180)
    else:
        stroke_arc(cr, 53, 54, 14, 9, 25, 130)

    # nắp gỗ
    for y in (3, 165):
        rrect(cr, 14, y, 92, 12, 5); col(cr, 255, 214, 150, 105); cr.fill_preserve()
        col(cr, 255, 150, 95, 65); cr.set_line_width(2); cr.stroke()
        col(cr, 110, 255, 255, 255); cr.rectangle(22, y + 2, 76, 2); cr.fill()

    # lấp lánh
    for k, (x, y, r) in enumerate(((6, 62, 5), (114, 38, 4), (114, 128, 5), (6, 142, 4))):
        al = int(150 + 105 * math.sin(sec * math.pi / 2 + k * 1.6))
        col(cr, al, 255, 214, 90); star(cr, x, y, r)
    cr.restore()

    # pill giờ còn lại
    cr.save(); cr.translate(20, 60)
    if now < START_S: txt = 'Chưa bắt đầu'
    elif done: txt = 'Hết giờ!'
    else:
        rem = int(END_S - now)
        txt = '%02d:%02d:%02d' % (rem // 3600, rem // 60 % 60, rem % 60)
    rrect(cr, 8, 186, 104, 34, 13); col(cr, 235, 255, 255, 255); cr.fill_preserve()
    col(cr, 255, 245, 165, 185); cr.set_line_width(1.5); cr.stroke()
    ink2 = (120 / 255, 70 / 255, 100 / 255, 1)
    text(cr, txt, 8, 188, 104, 18, 14.7, ink2)
    if hover:
        text(cr, '%d%%' % round(p * 100), 8, 204, 104, 12, 10.7, ink2)
    else:
        rrect(cr, 22, 207, 76, 6, 3); col(cr, 255, 252, 225, 232); cr.fill()
        bw = 76 * p
        col(cr, 255, 245, 150, 175)
        if bw >= 6: rrect(cr, 22, 207, bw, 6, 3); cr.fill()
        elif bw > .5: fill_ellipse(cr, 22, 207, 6, 6)
    cr.restore()

    # trang trí + bong bóng thoại (toạ độ cửa sổ)
    if bubble:
        draw_decor(cr, bubble[1], sec)
        rrect(cr, 4, 6, 152, 44, 14); col(cr, 60, 200, 120, 160); cr.fill()
        rrect(cr, 4, 4, 152, 44, 14); col(cr, 255, 255, 255, 255); cr.fill_preserve()
        col(cr, 255, 245, 150, 175); cr.set_line_width(2.5); cr.set_line_join(cairo.LINE_JOIN_ROUND); cr.stroke()
        col(cr, 255, 255, 255, 255); cr.move_to(70, 46); cr.line_to(90, 46); cr.line_to(80, 56); cr.close_path(); cr.fill()
        col(cr, 255, 245, 150, 175); cr.move_to(70, 46); cr.line_to(80, 56); cr.line_to(90, 46); cr.stroke()
        col(cr, 255, 255, 255, 255); cr.set_line_width(4); cr.move_to(72, 47); cr.line_to(88, 47); cr.stroke()
        col(cr, 255, 250, 140, 175); heart(cr, 14, 12, 4); heart(cr, 146, 40, 4)
        text(cr, bubble[0], 12, 8, 136, 38, 12, ink2)

# ---------------- log ----------------
log = logging.getLogger('hourglass')

def setup_logging():
    """Ghi log ra màn hình (stderr) và file ~/.local/state/hourglass/hourglass.log (xoay vòng 2 x 200KB)."""
    log.setLevel(logging.INFO)
    fmt = logging.Formatter('%(asctime)s %(levelname)s %(message)s', '%Y-%m-%d %H:%M:%S')
    sh = logging.StreamHandler(); sh.setFormatter(fmt); log.addHandler(sh)
    path = os.path.join(os.environ.get('XDG_STATE_HOME', os.path.expanduser('~/.local/state')), 'hourglass', 'hourglass.log')
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        fh = logging.handlers.RotatingFileHandler(path, maxBytes=200_000, backupCount=1, encoding='utf-8')
        fh.setFormatter(fmt); log.addHandler(fh)
    except OSError:
        path = '(không ghi được file log)'
    return path

def describe(e):
    """Giải thích lỗi nối bằng tiếng Việt dễ hiểu (không in token)."""
    if isinstance(e, urllib.error.HTTPError):
        hint = {401: ' -> sai TOKEN', 404: ' -> sai đường dẫn URL (phải kết thúc /events)'}.get(e.code, '')
        return 'server trả HTTP %d %s%s' % (e.code, e.reason, hint)
    if isinstance(e, urllib.error.URLError):
        return 'không nối được: %s' % e.reason
    if isinstance(e, TimeoutError) or 'timed out' in str(e):
        return 'quá thời gian chờ (server không gửi gì trong 60s?)'
    return '%s: %s' % (type(e).__name__, e)

# ---------------- SSE client (luồng nền) ----------------
class Sse(threading.Thread):
    def __init__(self, url, token):
        super().__init__(daemon=True)
        self.url, self.token = url, token
        self.inbox = queue.Queue()
        self.status = 'tắt' if not url else 'đang nối...'
        self.stop = False
    def set_status(self, s):
        if s != self.status:
            log.info('trạng thái: %s', s)
        self.status = s
    def run(self):
        fails = 0
        log.info('bắt đầu nối SSE tới %s', self.url)
        while not self.stop:
            connected = False
            try:
                req = urllib.request.Request(self.url, headers={'Accept': 'text/event-stream'})
                if self.token: req.add_header('Authorization', 'Bearer ' + self.token)
                resp = urllib.request.urlopen(req, timeout=15)
                try: resp.fp.raw._sock.settimeout(60)     # server nên gửi ': ping' mỗi ~15-25s
                except Exception: pass
                connected = True; self.set_status('đã kết nối')
                log.info('đã kết nối tới server (HTTP %s)', getattr(resp, 'status', '?'))
                buf = []
                for raw in resp:
                    if self.stop: break
                    line = raw.decode('utf-8').rstrip('\r\n')
                    if line == '':
                        if buf:
                            msg = '\n'.join(buf); buf = []
                            log.info('nhận tin: %s', msg[:200]); self.inbox.put(msg)
                    elif line.startswith('data:'):
                        buf.append(line[5:].lstrip())
                resp.close()
                if not self.stop: log.warning('server đóng kết nối')
            except Exception as e:
                log.warning('lỗi kết nối: %s', describe(e))
            if self.stop: break
            fails = 0 if connected else fails + 1
            if fails > SSE_RETRIES:
                fails = 0
                self.set_status('ngoại tuyến, thử lại lúc ' + datetime.fromtimestamp(time.time() + SSE_RETRY_MIN * 60).strftime('%H:%M'))
                wait = SSE_RETRY_MIN * 60
            else:
                self.set_status('mất kết nối, đang nối lại...' if fails == 0 else 'mất kết nối, thử lại (%d/%d)...' % (fails, SSE_RETRIES))
                wait = SSE_RETRY_GAP
            for _ in range(int(wait)):
                if self.stop: break
                time.sleep(1)

# ---------------- ứng dụng ----------------
class App(Gtk.Window):
    def __init__(self, clock, sse):
        super().__init__(type=Gtk.WindowType.TOPLEVEL)
        self.clock, self.sse = clock, sse
        self.hover = False; self.cur = None; self.n = 0
        self.set_title('hourglass'); self.set_decorated(False); self.set_resizable(False)
        self.set_default_size(W, H); self.set_size_request(W, H)
        self.set_skip_taskbar_hint(True); self.set_skip_pager_hint(True); self.set_keep_above(True)
        self.set_app_paintable(True)
        vis = self.get_screen().get_rgba_visual()
        if vis: self.set_visual(vis)
        self.add_events(Gdk.EventMask.BUTTON_PRESS_MASK | Gdk.EventMask.ENTER_NOTIFY_MASK | Gdk.EventMask.LEAVE_NOTIFY_MASK)
        self.connect('draw', self.on_draw)
        self.connect('button-press-event', self.on_press)
        self.connect('enter-notify-event', lambda *a: setattr(self, 'hover', True))
        self.connect('leave-notify-event', lambda *a: setattr(self, 'hover', False))
        self.connect('destroy', self.on_quit)
        self.menu = Gtk.Menu()
        self.mi = Gtk.MenuItem(label='Server: tắt'); self.mi.set_sensitive(False); self.menu.append(self.mi)
        quit_i = Gtk.MenuItem(label='Thoát'); quit_i.connect('activate', lambda *a: self.destroy()); self.menu.append(quit_i)
        self.menu.connect('show', lambda *a: self.mi.set_label('Server: ' + self.sse.status))
        self.menu.show_all()
        try:
            mon = Gdk.Display.get_default().get_primary_monitor() or Gdk.Display.get_default().get_monitor(0)
            wa = mon.get_workarea(); self.move(wa.x + wa.width - 180, wa.y + wa.height - 320)
        except Exception:
            pass
        GLib.timeout_add(100, self.tick)

    def on_quit(self, *a):
        self.sse.stop = True; Gtk.main_quit()

    def on_press(self, w, e):
        if e.button == 1: self.begin_move_drag(1, int(e.x_root), int(e.y_root), e.time)
        elif e.button == 3: self.menu.popup_at_pointer(e)
        return True

    def current_bubble(self):
        if self.cur: return (self.cur['text'], self.cur['face'])
        if SSE_URL and SCHED_FROM_SERVER and self.sse.status == 'đã kết nối': return None
        e = scheduled_bubble(self.clock.now(), self.clock.demo)
        return (e[4], e[5]) if e else None

    def tick(self):
        self.n += 1
        if self.n % 10 == 0: self.set_keep_above(True)
        while True:
            try: m = self.sse.inbox.get_nowait()
            except queue.Empty: break
            text, face, secs = m, 'open', DEFAULT_DISPLAY
            try:
                o = json.loads(m)
                if isinstance(o, dict) and o.get('text'):
                    text = str(o['text']); face = str(o.get('face') or face); secs = float(o.get('time_display') or secs)
            except Exception: pass
            if len(text) > 70: text = text[:69] + '…'
            if face not in FACES: face = 'open'
            # tin mới nhất hiện ngay, thay tin đang hiện
            self.cur = {'text': text, 'face': face, 'until': time.monotonic() + max(3, min(7200, secs))}
        if self.cur and time.monotonic() >= self.cur['until']: self.cur = None
        self.queue_draw()
        return True

    def on_draw(self, w, cr):
        cr.set_operator(cairo.OPERATOR_SOURCE); cr.set_source_rgba(0, 0, 0, 0); cr.paint()
        cr.set_operator(cairo.OPERATOR_OVER)
        draw(cr, self.clock.now(), self.clock.anim(), self.current_bubble(), self.hover, int(time.time()) % 10 == 0)
        return False

def install_autostart(args):
    d = os.path.expanduser('~/.config/autostart'); os.makedirs(d, exist_ok=True)
    cmd = 'python3 "%s"' % os.path.abspath(__file__)
    if args.url: cmd += ' --url "%s"' % args.url
    if args.token: cmd += ' --token "%s"' % args.token
    path = os.path.join(d, 'hourglass.desktop')
    with open(path, 'w') as f:
        f.write('[Desktop Entry]\nType=Application\nName=Hourglass\nExec=%s\nX-GNOME-Autostart-enabled=true\n' % cmd)
    print('Đã tạo', path, '(token nằm dạng chữ thường trong file này)')

def main():
    global SSE_URL, SSE_TOKEN
    ap = argparse.ArgumentParser(description='Đồng hồ cát 08:30-17:30')
    ap.add_argument('--url', default=''); ap.add_argument('--token', default='')
    ap.add_argument('--demo', action='store_true'); ap.add_argument('--at')
    ap.add_argument('--png'); ap.add_argument('--face'); ap.add_argument('--text')
    ap.add_argument('--install-autostart', action='store_true')
    a = ap.parse_args()
    if a.url: SSE_URL = a.url
    if a.token: SSE_TOKEN = a.token
    if a.install_autostart:
        install_autostart(argparse.Namespace(url=SSE_URL, token=SSE_TOKEN)); return
    clock = Clock(a.demo, a.at)
    if a.png:  # vẽ 1 ảnh để xem thử
        surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, W, H); cr = cairo.Context(surf)
        now = clock.now(); b = scheduled_bubble(now, False)
        bubble = (a.text, a.face) if a.text else ((b[4], b[5]) if b else None)
        draw(cr, now, 1.7, bubble, False, False); surf.write_to_png(a.png); return
    logfile = setup_logging()
    log.info('khởi động; log ghi tại %s; server=%s', logfile, SSE_URL or '(tắt)')
    sse = Sse(SSE_URL, SSE_TOKEN)
    if SSE_URL: sse.start()
    win = App(clock, sse); win.show_all()
    Gtk.main()

if __name__ == '__main__':
    main()
