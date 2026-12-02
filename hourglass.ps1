# Đồng hồ cát 08:30 -> 17:30, luôn nằm trên cùng các cửa sổ khác.
# Kéo thả để di chuyển, chuột phải để thoát. Rê chuột vào để xem phần trăm.
# Chạy thử nhanh cả ngày trong ~1 phút:  powershell -File hourglass.ps1 -Demo
# Lần đầu mở sẽ hỏi tài khoản + mật khẩu rồi GHI NHỚ (mã hoá DPAPI, %LOCALAPPDATA%\hourglass\credentials.json); các lần sau tự đăng nhập.
# Server xác nhận đúng -> nhận tin từ server; sai / bỏ qua / không nối được server -> chạy lời nhắn mặc định tại máy.
# Chuột phải: đăng nhập lại (đổi tài khoản) / đăng xuất (xoá tài khoản đã nhớ).
#   -Url http://server:8787/events   đổi địa chỉ server     -User TÊN   ép hỏi mật khẩu, điền sẵn tên     -NoLogin   bỏ qua đăng nhập
param([switch]$Demo, [string]$Url = '', [string]$User = '', [switch]$NoLogin)
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

# Đưa cửa sổ lên trên cùng MÀ KHÔNG kích hoạt nó (bật/tắt TopMost sẽ cướp focus mỗi lần -> hộp chat mất focus khi đang gõ)
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class HgWin {
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    public static void KeepTop(IntPtr h) { SetWindowPos(h, (IntPtr)(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010); }  // NOSIZE|NOMOVE|NOACTIVATE
}
'@

# Địa chỉ server (kết thúc bằng /events). Để trống '' = không dùng server, luôn chạy lời nhắn mặc định. Hoặc chạy với -Url
$SseUrl = 'http://16.178.57.233:8787/events'
$LoginTries = 3   # nhập sai mật khẩu tối đa 3 lần rồi chạy chế độ mặc định
# Server nối được -> server tự gửi lời nhắn theo giờ; không nối được -> máy dùng lời nhắn mặc định bên dưới.
# Đặt $false nếu muốn lời nhắn mặc định luôn chạy, kể cả khi server đang nối.
$SchedFromServer = $true
# Mất kết nối: thử lại $SseRetries lần (cách nhau $SseRetryGapSec giây); vẫn lỗi thì nghỉ $SseRetryMin phút rồi kiểm tra lại, lặp mãi.
$SseRetries = 3
$SseRetryGapSec = 5
$SseRetryMin = 30
if ($Url) { $SseUrl = $Url }

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$StartT = [TimeSpan]::new(8, 30, 0)
$EndT   = [TimeSpan]::new(17, 30, 0)

# Lời nhắn mặc định (dùng khi không nối được server; server cũng gửi đúng lịch này).
# Mỗi dòng: giờ, phút, thời gian hiện (GIÂY), (chỗ trống), nội dung, biểu cảm.
$DefaultDisplay = 30   # server/push không gửi time_display thì hiện 30 giây
$Msgs = @(
    @(8, 30, 600, 'sched',  'Chào buổi sáng, người đẹp ơi~', 'open'),
    @(11, 25, 300, 'sched', 'Sắp nghỉ trưa rồi, ăn ngon nhé!', 'happy'),
    @(13, 0, 600, 'sched',  'Chào buổi chiều! Nắng ghen với nụ cười em~', 'heart'),
    @(15, 30, 120, 'sched', 'Nghỉ tí, uống gì ngọt ngọt nha!', 'relax'),
    @(17, 0, 60, 'sched',   'Cố lên, sắp được về rồi!', 'star'),
    @(17, 30, 1800, 'sched', 'Yê! Hết giờ rồi, về thôi nào!', 'cheer')
)

$key = [System.Drawing.Color]::FromArgb(255, 1, 2, 3)
$form = New-Object System.Windows.Forms.Form
$form.FormBorderStyle = 'None'
$form.ShowInTaskbar = $false
$form.TopMost = $true
$form.StartPosition = 'Manual'
$form.Size = New-Object System.Drawing.Size(160, 290)
$form.BackColor = $key
$form.TransparencyKey = $key
$wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$form.Location = New-Object System.Drawing.Point(($wa.Right - 180), ($wa.Bottom - 320))
$form.GetType().GetProperty('DoubleBuffered', [Reflection.BindingFlags]'Instance,NonPublic').SetValue($form, $true, $null)

# font bo tròn nếu máy có Nunito/Quicksand, không thì Segoe UI
$installed = (New-Object System.Drawing.Text.InstalledFontCollection).Families | ForEach-Object { $_.Name }
$ff = 'Segoe UI'
foreach ($cand in 'Nunito', 'Quicksand') { if ($installed -contains $cand) { $ff = $cand; break } }
$fontTime = New-Object System.Drawing.Font($ff, 11, [System.Drawing.FontStyle]::Bold)
$fontSmall = New-Object System.Drawing.Font($ff, 8, [System.Drawing.FontStyle]::Bold)
$fontBub = New-Object System.Drawing.Font($ff, 9, [System.Drawing.FontStyle]::Bold)
$fontBubSm = New-Object System.Drawing.Font($ff, 7.5, [System.Drawing.FontStyle]::Bold)
$sfC = New-Object System.Drawing.StringFormat
$sfC.Alignment = 'Center'; $sfC.LineAlignment = 'Center'

function Get-Now {
    if ($Demo) { $StartT + [TimeSpan]::FromSeconds($sw.Elapsed.TotalSeconds * 540) }
    else { (Get-Date).TimeOfDay }
}

function Get-Progress {
    $t = Get-Now
    $p = ($t - $StartT).TotalSeconds / ($EndT - $StartT).TotalSeconds
    [Math]::Max(0.0, [Math]::Min(1.0, $p))
}

function Get-Bubble {
    if ($script:cur) { return @(0, 0, 0, 'push', $script:cur.Text, $script:cur.Face) }
    if ($SseUrl -and $SchedFromServer -and $sse.Status -eq 'đã kết nối') { return $null }
    $t = Get-Now
    foreach ($e in $Msgs[($Msgs.Count - 1)..0]) {
        $el = ($t - [TimeSpan]::new($e[0], $e[1], 0)).TotalSeconds
        if ($el -lt 0) { continue }
        if ($Demo) { if ($el -lt 5400) { return $e }; continue }   # demo: ~10 giây thật
        if ($el -lt $e[2]) { return $e }
    }
    return $null
}

# thân kính thon gọn
function Get-W($t) { 3 + 35 * [Math]::Pow([Math]::Max(0.0, [Math]::Sin([Math]::PI * $t)), 0.8) }

function New-Bulb($flip) {
    $pts = New-Object 'System.Collections.Generic.List[System.Drawing.PointF]'
    $n = 40
    foreach ($side in -1, 1) {
        $idx = if ($side -lt 0) { 0..$n } else { $n..0 }
        foreach ($i in $idx) {
            $t = $i / $n; $y = 90 - 76 * $t; $w = Get-W $t
            if ($flip) { $y = 180 - $y }
            $pts.Add([System.Drawing.PointF]::new(60 + $side * $w, $y))
        }
    }
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddPolygon($pts.ToArray())
    $path
}

function New-RoundRect($x, $y, $w, $h, $r) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $r * 2
    $p.AddArc($x, $y, $d, $d, 180, 90); $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90); $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure(); $p
}

function Fill-Star($g, $brush, $cx, $cy, $r) {
    $pts = New-Object 'System.Collections.Generic.List[System.Drawing.PointF]'
    for ($i = 0; $i -lt 8; $i++) {
        $rad = if ($i % 2 -eq 0) { $r } else { $r * 0.3 }
        $a = [Math]::PI / 4 * $i - [Math]::PI / 2
        $pts.Add([System.Drawing.PointF]::new($cx + $rad * [Math]::Cos($a), $cy + $rad * [Math]::Sin($a)))
    }
    $g.FillPolygon($brush, $pts.ToArray())
}

function Fill-Heart($g, $brush, $cx, $cy, $s) {
    $g.FillEllipse($brush, $cx - $s, $cy - $s, $s, $s)
    $g.FillEllipse($brush, $cx, $cy - $s, $s, $s)
    $tri = [System.Drawing.PointF[]]@(
        [System.Drawing.PointF]::new($cx - $s, $cy - $s * 0.35),
        [System.Drawing.PointF]::new($cx + $s, $cy - $s * 0.35),
        [System.Drawing.PointF]::new($cx, $cy + $s * 0.95))
    $g.FillPolygon($brush, $tri)
}

function Draw-Bowl($g, $x, $y) {
    $wood = New-Object System.Drawing.SolidBrush (Argb 255 214 150 105)
    $pen = New-Object System.Drawing.Pen (Argb 255 150 95 65), 2
    $pen.StartCap = 'Round'; $pen.EndCap = 'Round'
    $g.FillPie((New-Object System.Drawing.SolidBrush (Argb 255 255 255 255)), $x - 15, $y - 19, 30, 30, 180, 180)
    $g.FillPie($wood, $x - 17, $y - 17, 34, 34, 0, 180)
    $g.DrawArc($pen, $x - 17, $y - 17, 34, 34, 0, 180)
    $g.DrawLine($pen, $x - 2, $y - 8, $x + 16, $y - 24)
    $g.DrawLine($pen, $x + 3, $y - 8, $x + 21, $y - 22)
}

function Draw-Coffee($g, $x, $y) {
    $wood = New-Object System.Drawing.SolidBrush (Argb 255 214 150 105)
    $pen = New-Object System.Drawing.Pen (Argb 255 150 95 65), 2
    $cup = New-RoundRect ($x - 13) ($y - 12) 24 22 5
    $g.FillPath((New-Object System.Drawing.SolidBrush (Argb 255 255 255 255)), $cup)
    $g.DrawPath($pen, $cup)
    $g.FillPath($wood, (New-RoundRect ($x - 13) ($y - 12) 24 9 4))
    $g.DrawArc($pen, $x + 5, $y - 7, 12, 12, -90, 180)
    $steam = New-Object System.Drawing.Pen (Argb 200 200 180 180), 1.6
    foreach ($dx in -8, -1, 6) {
        $g.DrawBezier($steam, ($x + $dx), ($y - 16), ($x + $dx - 4), ($y - 22), ($x + $dx + 4), ($y - 28), ($x + $dx), ($y - 34))
    }
}

function Draw-Confetti($g, $sec) {
    $rnd = New-Object System.Random 4
    $cols = @((Argb 255 255 120 140), (Argb 255 120 190 255), (Argb 255 190 150 240), (Argb 255 150 220 150), (Argb 255 255 214 90))
    for ($i = 0; $i -lt 16; $i++) {
        $x = 4 + $rnd.NextDouble() * 152
        $y0 = $rnd.NextDouble() * 150
        $ang = $rnd.NextDouble() * 180
        $br = New-Object System.Drawing.SolidBrush ($cols[$rnd.Next(0, 5)])
        $y = 50 + (($y0 + $sec * 25) % 150)
        $g.TranslateTransform($x, $y); $g.RotateTransform($ang + $sec * 60)
        $g.FillRectangle($br, -3, -2, 6, 4)
        $g.ResetTransform()
    }
}

function Draw-Decor($g, $face, $sec) {
    $heart = New-Object System.Drawing.SolidBrush (Argb 255 250 140 175)
    switch ($face) {
        'open' { foreach ($h in @(@(10, 110, 6), @(152, 150, 5), @(150, 225, 6))) { Fill-Heart $g $heart $h[0] $h[1] $h[2] } }
        'heart' { foreach ($h in @(@(150, 110, 6), @(12, 150, 6), @(10, 222, 5), @(148, 205, 6))) { Fill-Heart $g $heart $h[0] $h[1] $h[2] } }
        'happy' { $g.TranslateTransform(14, 205); $g.ScaleTransform(0.68, 0.68); Draw-Bowl $g 0 0; $g.ResetTransform() }
        'relax' { $g.TranslateTransform(14, 225); $g.ScaleTransform(0.68, 0.68); Draw-Coffee $g 0 0; $g.ResetTransform() }
        'star' {
            $yel = New-Object System.Drawing.SolidBrush (Argb 255 255 214 90)
            foreach ($st in @(@(16, 160, 6), @(30, 140, 4), @(146, 175, 5))) { Fill-Star $g $yel $st[0] $st[1] $st[2] }
        }
        'cheer' { Draw-Confetti $g $sec }
    }
}

function Argb($a, $r, $g, $b) { [System.Drawing.Color]::FromArgb($a, $r, $g, $b) }

$script:hover = $false

$form.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = 'AntiAlias'
    $g.TextRenderingHint = 'AntiAliasGridFit'
    $p = Get-Progress
    $now = Get-Now
    $sec = $sw.Elapsed.TotalSeconds
    $bubble = Get-Bubble

    # nhún nhẹ + nghiêng nhẹ ~1 độ; có lời thoại thì nhún mạnh hơn
    $amp = if ($bubble) { 3.0 } else { 1.5 }
    $bob = $amp * [Math]::Sin($sec * 2.4)
    $tilt = 1.2 * [Math]::Sin($sec * 0.8)
    $g.TranslateTransform(20, 60 + $bob)
    $g.TranslateTransform(60, 110); $g.RotateTransform($tilt); $g.TranslateTransform(-60, -110)

    $top = New-Bulb $false
    $bot = New-Bulb $true

    # bóng + hai chân tròn nhỏ
    $g.FillEllipse((New-Object System.Drawing.SolidBrush (Argb 40 120 100 150)), 18, 176, 84, 9)
    $woodB = New-Object System.Drawing.SolidBrush (Argb 255 214 150 105)
    $woodP = New-Object System.Drawing.Pen (Argb 255 150 95 65), 2
    foreach ($fx in 24, 84) {
        $g.FillEllipse($woodB, $fx, 171, 12, 9); $g.DrawEllipse($woodP, $fx, 171, 12, 9)
    }

    # nền kính
    $glass = New-Object System.Drawing.SolidBrush (Argb 235 232 245 255)
    $g.FillPath($glass, $top); $g.FillPath($glass, $bot)

    # cát: gradient vàng nhạt -> vàng đậm + hạt lấp lánh
    $sandLo = Argb 255 255 214 100
    $sandHi2 = Argb 255 247 184 52
    $sand = New-Object System.Drawing.SolidBrush (Argb 255 250 196 70)
    $sandHi = New-Object System.Drawing.SolidBrush (Argb 255 255 222 120)
    $dot = New-Object System.Drawing.SolidBrush (Argb 150 255 255 255)
    $dots = @(@(46, 66), @(76, 58), @(58, 78), @(72, 74), @(40, 80), @(84, 70))
    $hTop = (1 - $p) * 76
    if ($hTop -gt 1) {
        $g.SetClip($top)
        $g.IntersectClip((New-Object System.Drawing.RectangleF(0, (90 - $hTop), 120, ($hTop + 1))))
        $gb = New-Object System.Drawing.Drawing2D.LinearGradientBrush ([System.Drawing.PointF]::new(0, (90 - $hTop)), [System.Drawing.PointF]::new(0, 90), $sandLo, $sandHi2)
        $g.FillRectangle($gb, 0, 90 - $hTop, 120, $hTop + 1)
        foreach ($d in $dots) { $g.FillEllipse($dot, $d[0], $d[1], 3, 3) }
        $g.ResetClip()
    }
    $hBot = $p * 76
    if ($hBot -gt 1) {
        $g.SetClip($bot)
        $g.IntersectClip((New-Object System.Drawing.RectangleF(0, (166 - $hBot), 120, ($hBot + 1))))
        $gb2 = New-Object System.Drawing.Drawing2D.LinearGradientBrush ([System.Drawing.PointF]::new(0, (166 - $hBot)), [System.Drawing.PointF]::new(0, 166), $sandLo, $sandHi2)
        $g.FillRectangle($gb2, 0, 166 - $hBot, 120, $hBot + 1)
        foreach ($d in $dots) { $g.FillEllipse($dot, $d[0], 180 - $d[1] - 3, 3, 3) }
        $g.FillEllipse($sandHi, 36, 166 - $hBot - 5, 48, 10)
        $g.ResetClip()
    }
    if ($p -gt 0 -and $p -lt 1) {
        $pen = New-Object System.Drawing.Pen (Argb 255 250 196 70), 2
        $g.DrawLine($pen, 60, 88, 60, 166 - $hBot)
        $L = 76 - $hBot
        if ($L -gt 6) {
            foreach ($k in 0..3) {
                $gy = 90 + (($sec * 45 + $k * $L / 4) % $L)
                $g.FillEllipse($sandHi, 58.5, $gy - 1.5, 3, 3)
            }
        }
    }

    # viền kính + điểm sáng
    $line = New-Object System.Drawing.Pen (Argb 255 130 150 185), 2.5
    $line.LineJoin = 'Round'
    $g.DrawPath($line, $top); $g.DrawPath($line, $bot)
    $hi = New-Object System.Drawing.Pen (Argb 190 255 255 255), 3
    $hi.StartCap = 'Round'; $hi.EndCap = 'Round'
    foreach ($flip in $false, $true) {
        $pts = New-Object 'System.Collections.Generic.List[System.Drawing.PointF]'
        foreach ($i in 10..32) {
            $t = $i / 40; $y = 90 - 76 * $t; if ($flip) { $y = 180 - $y }
            $pts.Add([System.Drawing.PointF]::new(60 - (Get-W $t) * 0.72, $y))
        }
        $g.DrawLines($hi, $pts.ToArray())
    }

    # mặt cuối (như bản v1: mắt nhỏ, miệng nhỏ)
    $ink = New-Object System.Drawing.Pen (Argb 255 90 60 70), 2
    $ink.StartCap = 'Round'; $ink.EndCap = 'Round'
    $inkB = New-Object System.Drawing.SolidBrush (Argb 255 90 60 70)
    $white = New-Object System.Drawing.SolidBrush (Argb 255 255 255 255)
    $blush = New-Object System.Drawing.SolidBrush (Argb 170 255 150 170)
    $g.FillEllipse($blush, 36, 57, 10, 6); $g.FillEllipse($blush, 74, 57, 10, 6)
    $done = ($now -ge $EndT)
    $blink = ((Get-Date).Second % 10 -eq 0)
    # biểu cảm: luôn vui, chỉ khác kiểu
    $face = if ($done) { 'cheer' } elseif ($bubble) { $bubble[5] } else { 'smile' }
    $pink = New-Object System.Drawing.SolidBrush (Argb 255 245 90 130)
    switch ($face) {
        'happy' { $eyes = 'arc';   $mouth = 'open' }
        'cheer' { $eyes = 'arc';   $mouth = 'grin' }
        'open'  { $eyes = 'dot';   $mouth = 'open' }
        'heart' { $eyes = 'heart'; $mouth = 'smile' }
        'relax' { $eyes = 'dot';   $mouth = 'cat' }
        'star'  { $eyes = 'star';  $mouth = 'open' }
        default { $eyes = 'dot';   $mouth = 'smile' }
    }
    if ($eyes -eq 'dot' -and $blink) { $eyes = 'line' }
    switch ($eyes) {
        'arc'   { $g.DrawArc($ink, 42, 49, 9, 8, 200, 140); $g.DrawArc($ink, 69, 49, 9, 8, 200, 140) }
        'line'  { $g.DrawLine($ink, 43, 53, 50, 53); $g.DrawLine($ink, 70, 53, 77, 53) }
        'heart' { Fill-Heart $g $pink 47 53 4.5; Fill-Heart $g $pink 73 53 4.5 }
        'star'  { Fill-Star $g $inkB 47 52.5 6; Fill-Star $g $inkB 73 52.5 6 }
        default {
            $g.FillEllipse($inkB, 43, 48, 8, 9); $g.FillEllipse($inkB, 69, 48, 8, 9)
            $g.FillEllipse($white, 45, 49.5, 3, 3); $g.FillEllipse($white, 71, 49.5, 3, 3)
        }
    }
    $tg = New-Object System.Drawing.SolidBrush (Argb 255 255 130 150)
    if ($mouth -eq 'grin') {
        # cười tươi: miệng chữ D, lưỡi hồng lộ rõ
        $g.FillPie($inkB, 51, 54, 18, 14, 0, 180)
        $mp = New-Object System.Drawing.Drawing2D.GraphicsPath
        $mp.AddPie(51, 54, 18, 14, 0, 180)
        $g.SetClip($mp); $g.FillEllipse($tg, 55, 63.5, 10, 5.5); $g.ResetClip()
    } elseif ($mouth -eq 'open') {
        $g.FillPie($inkB, 53, 54, 14, 12, 0, 180)
        $mp = New-Object System.Drawing.Drawing2D.GraphicsPath
        $mp.AddPie(53, 54, 14, 12, 0, 180)
        $g.SetClip($mp); $g.FillEllipse($tg, 56, 62, 8, 4.5); $g.ResetClip()
    } elseif ($mouth -eq 'cat') {
        # miệng mèo ω
        $g.DrawArc($ink, 53, 54, 7, 6, 0, 180); $g.DrawArc($ink, 60, 54, 7, 6, 0, 180)
    } else {
        $g.DrawArc($ink, 53, 54, 14, 9, 25, 130)
    }

    # nắp gỗ
    $woodHi = New-Object System.Drawing.SolidBrush (Argb 110 255 255 255)
    foreach ($y in 3, 165) {
        $rr = New-RoundRect 14 $y 92 12 5
        $g.FillPath($woodB, $rr); $g.DrawPath($woodP, $rr)
        $g.FillRectangle($woodHi, 22, $y + 2, 76, 2)
    }

    # lấp lánh
    $k = 0
    foreach ($sp in @(@(6, 62, 5), @(114, 38, 4), @(114, 128, 5), @(6, 142, 4))) {
        $al = [int](150 + 105 * [Math]::Sin($sec * [Math]::PI / 2 + $k * 1.6)); $k++
        Fill-Star $g (New-Object System.Drawing.SolidBrush (Argb $al 255 214 90)) $sp[0] $sp[1] $sp[2]
    }

    # --- pill: giờ còn lại là chính, thanh tiến độ bên dưới ---
    $g.ResetTransform()
    $g.TranslateTransform(20, 60)
    if ($now -lt $StartT) { $txt = 'Chưa bắt đầu' }
    elseif ($done) { $txt = 'Hết giờ!' }
    else {
        $rem = $EndT - $now
        $txt = '{0:00}:{1:00}:{2:00}' -f [int][Math]::Floor($rem.TotalHours), $rem.Minutes, $rem.Seconds
    }
    $pill = New-RoundRect 8 186 104 34 13
    $g.FillPath((New-Object System.Drawing.SolidBrush (Argb 235 255 255 255)), $pill)
    $g.DrawPath((New-Object System.Drawing.Pen (Argb 255 245 165 185), 1.5), $pill)
    $ink2 = New-Object System.Drawing.SolidBrush (Argb 255 120 70 100)
    $g.DrawString($txt, $fontTime, $ink2, (New-Object System.Drawing.RectangleF(8, 188, 104, 18)), $sfC)
    if ($script:hover) {
        $g.DrawString(('{0:P0}' -f $p), $fontSmall, $ink2, (New-Object System.Drawing.RectangleF(8, 204, 104, 12)), $sfC)
    } else {
        $barBg = New-RoundRect 22 207 76 6 3
        $g.FillPath((New-Object System.Drawing.SolidBrush (Argb 255 252 225 232)), $barBg)
        $bw = 76 * $p
        if ($bw -ge 6) {
            $g.FillPath((New-Object System.Drawing.SolidBrush (Argb 255 245 150 175)), (New-RoundRect 22 207 $bw 6 3))
        } elseif ($bw -gt 0.5) {
            $g.FillEllipse((New-Object System.Drawing.SolidBrush (Argb 255 245 150 175)), 22, 207, 6, 6)
        }
    }

    # --- hình trang trí theo khung giờ ---
    $g.ResetTransform()
    if ($bubble) { Draw-Decor $g $bubble[5] $sec }

    # --- bong bóng thoại ---
    $g.ResetTransform()
    if ($bubble) {
        $pinkP = New-Object System.Drawing.Pen (Argb 255 245 150 175), 2.5
        $pinkP.LineJoin = 'Round'
        $wb = New-Object System.Drawing.SolidBrush (Argb 255 255 255 255)
        $br = New-RoundRect 4 4 152 44 14
        $g.FillPath((New-Object System.Drawing.SolidBrush (Argb 60 200 120 160)), (New-RoundRect 4 6 152 44 14))
        $tail = [System.Drawing.PointF[]]@([System.Drawing.PointF]::new(70, 46), [System.Drawing.PointF]::new(90, 46), [System.Drawing.PointF]::new(80, 56))
        $g.FillPath($wb, $br); $g.DrawPath($pinkP, $br)
        $g.FillPolygon($wb, $tail)
        $g.DrawLine($pinkP, $tail[0], $tail[2]); $g.DrawLine($pinkP, $tail[1], $tail[2])
        $g.DrawLine((New-Object System.Drawing.Pen (Argb 255 255 255 255), 4), 72, 47, 88, 47)
        $heart = New-Object System.Drawing.SolidBrush (Argb 255 250 140 175)
        Fill-Heart $g $heart 14 12 4
        Fill-Heart $g $heart 146 40 4
        $g.DrawString($bubble[4], $(if ($bubble[4].Length -gt 44) { $fontBubSm } else { $fontBub }), $ink2, (New-Object System.Drawing.RectangleF(12, 8, 136, 38)), $sfC)
    }
})

# bấm nhả không di chuyển = mở/đóng hộp chat; bấm rồi kéo quá 4px = kéo cửa sổ
$script:drag = $null
$script:moved = $false
$form.Add_MouseDown({ param($s, $e) if ($e.Button -eq 'Left') { $script:drag = $e.Location; $script:moved = $false } })
$form.Add_MouseMove({ param($s, $e)
    if ($script:drag) {
        if (([Math]::Abs($e.X - $script:drag.X) + [Math]::Abs($e.Y - $script:drag.Y)) -gt 4) { $script:moved = $true }
        if ($script:moved) {
            $form.Location = New-Object System.Drawing.Point(($form.Left + $e.X - $script:drag.X), ($form.Top + $e.Y - $script:drag.Y))
        }
    } })
$form.Add_MouseUp({ param($s, $e)
    if ($e.Button -eq 'Left' -and $script:drag -and -not $script:moved) { Toggle-Chat }
    $script:drag = $null })
$form.Add_MouseEnter({ $script:hover = $true })
$form.Add_MouseLeave({ $script:hover = $false })

# ---- đăng nhập + SSE: luồng nền giữ kết nối, tin về xếp vào hàng đợi, timer lấy ra hiện bong bóng ----
$script:cur = $null
$inbox = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$loginUrl = ($SseUrl.TrimEnd('/') -replace '/events$', '') + '/login'
$credFile = Join-Path $env:LOCALAPPDATA 'hourglass\credentials.json'

function New-SseState($status) { [hashtable]::Synchronized(@{ Stop = $false; Status = $status; Token = $null; Bad = $false }) }
$sse = New-SseState 'tắt'

# Hàm đăng nhập dùng chung cho luồng chính và luồng nền (runspace riêng nên nạp từ chuỗi).
# Trả về @{ Result = 'ok' | 'bad' (sai tài khoản/mật khẩu) | 'locked' (bị khoá tạm) | 'net' (không nối được); Token }
$LoginCode = @'
function Try-Login($loginUrl, $user, $pass) {
    try {
        $req = [Net.HttpWebRequest]::Create($loginUrl)
        $req.Method = 'POST'; $req.ContentType = 'application/json; charset=utf-8'; $req.Timeout = 10000
        $json = (New-Object PSObject -Property @{ user = $user; password = $pass }) | ConvertTo-Json -Compress
        $body = [Text.Encoding]::UTF8.GetBytes($json)
        $req.ContentLength = $body.Length
        $rs = $req.GetRequestStream(); $rs.Write($body, 0, $body.Length); $rs.Close()
        $resp = $req.GetResponse()
        $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
        $o = $sr.ReadToEnd() | ConvertFrom-Json
        $sr.Close(); $resp.Close()
        if ($o.token) { return @{ Result = 'ok'; Token = [string]$o.token } }
        return @{ Result = 'net'; Token = $null }
    } catch {
        $ex = $_.Exception; if ($ex.InnerException) { $ex = $ex.InnerException }
        if ($ex.Response) {
            $code = [int]$ex.Response.StatusCode
            if ($code -eq 401) { return @{ Result = 'bad'; Token = $null } }
            if ($code -eq 429) { return @{ Result = 'locked'; Token = $null } }
        }
        return @{ Result = 'net'; Token = $null }
    }
}
'@
. ([scriptblock]::Create($LoginCode))

# Ghi nhớ đăng nhập: mật khẩu được mã hoá bằng DPAPI của Windows (chỉ đúng tài khoản Windows này, trên đúng máy này mới giải mã được)
function Get-SavedCred {
    try {
        $o = Get-Content -LiteralPath $credFile -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
        if ($o.url -ne $SseUrl) { return $null }   # chỉ tự đăng nhập đúng server đã lưu, không gửi mật khẩu sang server khác
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR((ConvertTo-SecureString $o.password))
        try { $plain = [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
        return ,@([string]$o.user, $plain)
    } catch { return $null }
}
function Save-Cred($user, $pass) {
    try {
        $null = New-Item -ItemType Directory -Force -Path (Split-Path $credFile)
        $enc = ConvertFrom-SecureString (ConvertTo-SecureString $pass -AsPlainText -Force)
        (New-Object PSObject -Property @{ url = $SseUrl; user = $user; password = $enc }) | ConvertTo-Json | Set-Content -LiteralPath $credFile -Encoding UTF8
    } catch { }
}
function Remove-Cred { try { Remove-Item -LiteralPath $credFile -Force -ErrorAction Stop } catch { } }

# Hộp thoại tài khoản + mật khẩu -> @(user, pass) hoặc $null nếu bấm Bỏ qua
function Show-Login($prefill, $err) {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = 'Đăng nhập đồng hồ cát'
    $dlg.FormBorderStyle = 'FixedDialog'; $dlg.StartPosition = 'CenterScreen'
    $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false; $dlg.TopMost = $true
    $dlg.ClientSize = New-Object System.Drawing.Size(330, 178)
    $dlg.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $l1 = New-Object System.Windows.Forms.Label; $l1.Text = 'Tài khoản'; $l1.AutoSize = $true; $l1.Location = New-Object System.Drawing.Point(16, 22)
    $l2 = New-Object System.Windows.Forms.Label; $l2.Text = 'Mật khẩu'; $l2.AutoSize = $true; $l2.Location = New-Object System.Drawing.Point(16, 58)
    $tbUser = New-Object System.Windows.Forms.TextBox; $tbUser.Location = New-Object System.Drawing.Point(100, 18); $tbUser.Width = 215; $tbUser.Text = $prefill
    $tbPass = New-Object System.Windows.Forms.TextBox; $tbPass.Location = New-Object System.Drawing.Point(100, 54); $tbPass.Width = 215; $tbPass.UseSystemPasswordChar = $true
    $lbErr = New-Object System.Windows.Forms.Label; $lbErr.Text = $err; $lbErr.ForeColor = [System.Drawing.Color]::Firebrick
    $lbErr.Location = New-Object System.Drawing.Point(16, 90); $lbErr.Size = New-Object System.Drawing.Size(300, 32)
    $ok = New-Object System.Windows.Forms.Button; $ok.Text = 'Đăng nhập'; $ok.Size = New-Object System.Drawing.Size(90, 30)
    $ok.Location = New-Object System.Drawing.Point(124, 132); $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $cancel = New-Object System.Windows.Forms.Button; $cancel.Text = 'Bỏ qua'; $cancel.Size = New-Object System.Drawing.Size(90, 30)
    $cancel.Location = New-Object System.Drawing.Point(224, 132); $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.Controls.AddRange(@($l1, $l2, $tbUser, $tbPass, $lbErr, $ok, $cancel))
    $dlg.AcceptButton = $ok; $dlg.CancelButton = $cancel
    $dlg.Add_Shown({ $dlg.Activate(); if ($tbUser.Text) { $tbPass.Focus() } else { $tbUser.Focus() } }.GetNewClosure())
    $r = $dlg.ShowDialog()
    $user = $tbUser.Text.Trim(); $pass = $tbPass.Text
    $dlg.Dispose()
    if ($r -eq [System.Windows.Forms.DialogResult]::OK) { return ,@($user, $pass) }
    return $null
}

# ---- chat với admin: hộp nhỏ phía trên đầu đồng hồ cát; gửi POST /chat bằng phiên đăng nhập ----
$chatUrl = ($SseUrl.TrimEnd('/') -replace '/events$', '') + '/chat'
$script:chat = $null
$script:chatJob = $null
$script:chatResetAt = 0

function Set-ChatStatus($text, $kind) {
    $c = $script:chat
    $c.Status.Text = $text
    $c.Status.ForeColor = switch ($kind) { 'err' { [System.Drawing.Color]::Firebrick } 'ok' { [System.Drawing.Color]::SeaGreen } default { [System.Drawing.Color]::FromArgb(160, 106, 130) } }
    $script:chatResetAt = if ($kind -eq 'err') { $sw.Elapsed.TotalSeconds + 4 } elseif ($kind -eq 'ok') { $sw.Elapsed.TotalSeconds + 2.5 } else { 0 }
}

function Update-ChatPos {
    $c = $script:chat
    $x = $form.Left + [int](($form.Width - 250) / 2)
    $off = if (Get-Bubble) { 4 } else { 56 }   # đang có bong bóng thì né lên trên
    $y = [Math]::Max($wa.Top, $form.Top + $off - 76)
    if ($c.Form.Left -ne $x -or $c.Form.Top -ne $y) { $c.Form.Location = New-Object System.Drawing.Point($x, $y) }
}

function New-ChatForm {
    $pink = [System.Drawing.Color]::FromArgb(245, 150, 175)
    $f = New-Object System.Windows.Forms.Form
    $f.FormBorderStyle = 'None'; $f.ShowInTaskbar = $false; $f.TopMost = $true; $f.StartPosition = 'Manual'
    $f.Size = New-Object System.Drawing.Size(250, 76); $f.BackColor = $pink; $f.KeyPreview = $true
    $f.Font = New-Object System.Drawing.Font($ff, 9)
    $f.Region = New-Object System.Drawing.Region (New-RoundRect 0 0 250 76 16)
    $panel = New-Object System.Windows.Forms.Panel
    $panel.Location = New-Object System.Drawing.Point(2, 2); $panel.Size = New-Object System.Drawing.Size(246, 72); $panel.BackColor = [System.Drawing.Color]::White
    $panel.Region = New-Object System.Drawing.Region (New-RoundRect 0 0 246 72 14)
    $tb = New-Object System.Windows.Forms.TextBox
    $tb.Location = New-Object System.Drawing.Point(10, 12); $tb.Size = New-Object System.Drawing.Size(166, 24); $tb.MaxLength = 200
    $btn = New-Object System.Windows.Forms.Button
    $btn.Text = 'Gửi'; $btn.Location = New-Object System.Drawing.Point(182, 10); $btn.Size = New-Object System.Drawing.Size(54, 27)
    $btn.FlatStyle = 'Flat'; $btn.FlatAppearance.BorderSize = 0; $btn.BackColor = $pink; $btn.ForeColor = [System.Drawing.Color]::White
    $btn.Font = New-Object System.Drawing.Font($ff, 9, [System.Drawing.FontStyle]::Bold)
    $st = New-Object System.Windows.Forms.Label
    $st.AutoSize = $false; $st.Location = New-Object System.Drawing.Point(10, 44); $st.Size = New-Object System.Drawing.Size(228, 22)
    $st.Font = New-Object System.Drawing.Font($ff, 8.5)
    $panel.Controls.AddRange(@($tb, $btn, $st))
    $f.Controls.Add($panel)
    $f.AcceptButton = $btn
    $btn.Add_Click({ Send-Chat })
    $f.Add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'Escape') { $script:chat.Form.Hide() } })
    $script:chat = @{ Form = $f; Entry = $tb; Btn = $btn; Status = $st }
}

function Show-Chat {
    if (-not $script:sse.Token) { if ($script:chat) { $script:chat.Form.Hide() }; return }   # chưa đăng nhập thì không cho chat
    if (-not $script:chat) { New-ChatForm }
    $c = $script:chat
    Update-ChatPos
    $c.Form.Show(); $c.Form.Activate(); $c.Entry.Focus()
    if ($script:sse.Token) { Set-ChatStatus 'Enter để gửi · Esc để đóng' '' }
    else { Set-ChatStatus 'Chưa đăng nhập: chuột phải -> Đăng nhập lại' 'err' }
}

function Toggle-Chat {
    if ($script:chat -and $script:chat.Form.Visible) { $script:chat.Form.Hide() } else { Show-Chat }
}

function Send-Chat {
    $c = $script:chat
    $text = $c.Entry.Text.Trim()
    if (-not $text -or $script:chatJob) { return }
    $tok = $script:sse.Token
    if (-not $tok) { Set-ChatStatus 'Chưa đăng nhập: chuột phải -> Đăng nhập lại' 'err'; return }
    Set-ChatStatus 'Đang gửi...' ''
    $c.Btn.Enabled = $false
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    $null = $ps.AddScript({
        param($url, $tok, $text)
        try {
            $req = [Net.HttpWebRequest]::Create($url)
            $req.Method = 'POST'; $req.ContentType = 'application/json; charset=utf-8'; $req.Timeout = 10000
            $req.Headers.Add('Authorization', "Bearer $tok")
            $body = [Text.Encoding]::UTF8.GetBytes(((New-Object PSObject -Property @{ text = $text }) | ConvertTo-Json -Compress))
            $req.ContentLength = $body.Length
            $s = $req.GetRequestStream(); $s.Write($body, 0, $body.Length); $s.Close()
            $r = $req.GetResponse(); $r.Close()
            'ok'
        } catch {
            $ex = $_.Exception; if ($ex.InnerException) { $ex = $ex.InnerException }
            if ($ex.Response) { 'err:' + [int]$ex.Response.StatusCode } else { 'err:net' }
        }
    }).AddArgument($chatUrl).AddArgument($tok).AddArgument($text)
    $script:chatJob = @{ PS = $ps; RS = $rs; Handle = $ps.BeginInvoke(); Text = $text }
}

# gọi từ timer: thu kết quả gửi chat, xoá trạng thái cũ, chạy theo khi kéo đồng hồ
function Update-Chat {
    $job = $script:chatJob
    if ($job -and $job.Handle.IsCompleted) {
        $script:chatJob = $null
        $res = 'err:net'
        try { $out = $job.PS.EndInvoke($job.Handle); if ($out.Count -gt 0) { $res = [string]$out[0] } } catch { }
        $job.PS.Dispose(); $job.RS.Close()
        $c = $script:chat
        $c.Btn.Enabled = $true
        if ($res -eq 'ok') {
            if ($c.Entry.Text.Trim() -eq $job.Text) { $c.Entry.Text = '' }
            Set-ChatStatus 'Đã gửi ✓' 'ok'
        } else {
            $msg = switch ($res) { 'err:401' { 'Phiên hết hạn, thử lại sau vài giây' } 'err:429' { 'Gửi nhanh quá, đợi một chút' } 'err:net' { 'Không nối được server' } default { 'Không gửi được (' + $res.Substring(4) + ')' } }
            Set-ChatStatus $msg 'err'
        }
        $c.Entry.Focus()
    }
    $c = $script:chat
    if ($c -and $c.Form.Visible -and -not $script:sse.Token) { $c.Form.Hide() }   # đăng xuất / mất phiên -> đóng hộp chat
    if ($c -and $c.Form.Visible) {
        Update-ChatPos
        if ($script:chatResetAt -gt 0 -and $sw.Elapsed.TotalSeconds -ge $script:chatResetAt) {
            Set-ChatStatus $(if ($script:sse.Token) { 'Enter để gửi · Esc để đóng' } else { 'Chưa đăng nhập: chuột phải -> Đăng nhập lại' }) ''
        }
    }
}

function Start-Sse($user, $pass, $token) {
    $script:sse = New-SseState 'đang nối...'
    $st = $script:sse
    $st.Token = $token
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    $null = $ps.AddScript({
        param($url, $loginUrl, $user, $pass, $token, $q, $st, $retries, $gap, $everyMin, $loginCode)
        . ([scriptblock]::Create($loginCode))
        $fails = 0
        while (-not $st.Stop) {
            $connected = $false
            try {
                if (-not $token) {   # chưa có / hết hạn phiên -> đăng nhập lại bằng mật khẩu đang giữ trong bộ nhớ
                    $lr = Try-Login $loginUrl $user $pass
                    if ($lr.Result -eq 'bad') { $st.Status = 'sai tài khoản hoặc mật khẩu -> chế độ mặc định'; $st.Bad = $true; return }
                    if ($lr.Result -ne 'ok') { throw 'dang nhap that bai' }
                    $token = $lr.Token; $st.Token = $token
                }
                $req = [Net.HttpWebRequest]::Create($url)
                $req.Accept = 'text/event-stream'
                $req.AllowReadStreamBuffering = $false
                $req.Timeout = 15000
                $req.ReadWriteTimeout = 60000   # server nên gửi ': ping' mỗi ~15-25s
                $req.Headers.Add('Authorization', "Bearer $token")
                $resp = $req.GetResponse()
                $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
                $connected = $true
                $st.Status = 'đã kết nối'
                $buf = New-Object 'System.Collections.Generic.List[string]'
                while (-not $st.Stop) {
                    $line = $sr.ReadLine()
                    if ($null -eq $line) { break }
                    if ($line -eq '') { if ($buf.Count) { $q.Enqueue(($buf -join "`n")); $buf.Clear() } }
                    elseif ($line.StartsWith('data:')) { $buf.Add($line.Substring(5).TrimStart()) }
                }
                $sr.Close(); $resp.Close()
            } catch {
                $ex = $_.Exception; if ($ex.InnerException) { $ex = $ex.InnerException }
                if ($ex.Response -and [int]$ex.Response.StatusCode -eq 401) { $token = $null; $st.Token = $null }   # phiên hết hạn / server restart
            }
            if ($st.Stop) { break }
            # đã từng nối được rồi bị rớt -> bắt đầu vòng thử lại mới; chưa nối được -> tính 1 lần lỗi
            if ($connected) { $fails = 0 } else { $fails++ }
            if ($fails -gt $retries) {
                $fails = 0
                $st.Status = 'ngoại tuyến, thử lại lúc ' + (Get-Date).AddMinutes($everyMin).ToString('HH:mm')
                $wait = $everyMin * 60
            } else {
                $st.Status = if ($fails -eq 0) { 'mất kết nối, đang nối lại...' } else { "mất kết nối, thử lại ($fails/$retries)..." }
                $wait = $gap
            }
            for ($i = 0; $i -lt $wait -and -not $st.Stop; $i++) { Start-Sleep -Seconds 1 }
        }
    }).AddArgument($SseUrl).AddArgument($loginUrl).AddArgument($user).AddArgument($pass).AddArgument($token).AddArgument($inbox).AddArgument($st).AddArgument($SseRetries).AddArgument($SseRetryGapSec).AddArgument($SseRetryMin).AddArgument($LoginCode)
    $null = $ps.BeginInvoke()
}

# Có tài khoản đã ghi nhớ -> tự đăng nhập, không hỏi. Chưa có / sai -> hộp thoại (tối đa $LoginTries lần) rồi ghi nhớ.
# Server xác nhận -> nối SSE; không thì chạy lời nhắn mặc định.
function Invoke-LoginFlow($auto) {
    $script:sse.Stop = $true
    $script:cur = $null
    if (-not $SseUrl) { $script:sse = New-SseState 'tắt (chưa cấu hình server)'; return }
    $err = ''
    if ($auto -and -not $User) {
        $sv = Get-SavedCred
        if ($sv) {
            $lr = Try-Login $loginUrl $sv[0] $sv[1]
            if ($lr.Result -eq 'bad') { Remove-Cred; $err = 'Mật khẩu đã lưu không còn đúng, hãy nhập lại.' }
            else {   # ok, hoặc server tạm không nối được: cứ chạy, luồng nền sẽ tự thử lại
                $tok = $null; if ($lr.Result -eq 'ok') { $tok = $lr.Token }
                Start-Sse $sv[0] $sv[1] $tok; return
            }
        }
    }
    $prefill = $User
    for ($i = 1; $i -le $LoginTries; $i++) {
        $cred = Show-Login $prefill $err
        if (-not $cred) { $script:sse = New-SseState 'chưa đăng nhập -> chế độ mặc định'; return }
        $prefill = $cred[0]
        $lr = Try-Login $loginUrl $cred[0] $cred[1]
        switch ($lr.Result) {
            'ok'     { Save-Cred $cred[0] $cred[1]; Start-Sse $cred[0] $cred[1] $lr.Token; return }
            'net'    { $script:sse = New-SseState 'không nối được server -> chế độ mặc định'; return }
            'locked' { $err = 'Thử sai quá nhiều, đợi vài phút rồi thử lại.'; $i = $LoginTries }
            default  { $err = "Sai tài khoản hoặc mật khẩu ($i/$LoginTries)" }
        }
    }
    $script:sse = New-SseState 'đăng nhập không thành công -> chế độ mặc định'
}

$form.Add_FormClosing({ $sse.Stop = $true })

# chuột phải: trạng thái / đăng nhập lại / đăng xuất / thoát
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$mi = $menu.Items.Add('Server: tắt'); $mi.Enabled = $false
$menu.Add_Opening({ $mi.Text = 'Server: ' + $sse.Status; $miChat.Enabled = [bool]$script:sse.Token })
$null = $menu.Items.Add('Đăng nhập lại...', $null, { Invoke-LoginFlow $false })   # chủ động đăng nhập lại: luôn hỏi (đổi tài khoản được)
$null = $menu.Items.Add('Đăng xuất (chạy mặc định)', $null, {
    $script:sse.Stop = $true; $script:cur = $null
    $script:sse = New-SseState 'đã đăng xuất -> chế độ mặc định'
    Remove-Cred   # đăng xuất = quên tài khoản đã nhớ
})
$miChat = $menu.Items.Add('Chat với admin...', $null, { Show-Chat })
$null = $menu.Items.Add('Thoát', $null, { $form.Close() })
$form.ContextMenuStrip = $menu

# vẽ lại 10 lần/giây, giữ TopMost
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 100
$script:n = 0
$timer.Add_Tick({
    $script:n++
    if ($script:n % 10 -eq 0) {
        [HgWin]::KeepTop($form.Handle)
        if ($script:chat -and $script:chat.Form.Visible) { [HgWin]::KeepTop($script:chat.Form.Handle) }   # hộp chat luôn nằm trên đồng hồ
    }
    # tin mới từ server: tin mới nhất hiện ngay, thay tin đang hiện
    $m = $null
    while ($inbox.TryDequeue([ref]$m)) {
        $text = $m; $face = 'open'; $secs = $DefaultDisplay
        try {
            $o = $m | ConvertFrom-Json
            if ($o.text) {
                $text = [string]$o.text
                if ($o.face) { $face = [string]$o.face }
                if ($o.time_display) { $secs = [double]$o.time_display }
            }
        } catch { }
        if ($text.Length -gt 70) { $text = $text.Substring(0, 69) + '…' }
        if (('happy', 'cheer', 'open', 'heart', 'relax', 'star', 'smile') -notcontains $face) { $face = 'open' }
        $secs = [Math]::Max(3, [Math]::Min(7200, $secs))
        $script:cur = @{ Text = $text; Face = $face; Until = $sw.Elapsed.TotalSeconds + $secs }
    }
    if ($script:cur -and $sw.Elapsed.TotalSeconds -ge $script:cur.Until) { $script:cur = $null }
    if ($script:sse.Bad) { $script:sse.Bad = $false; Remove-Cred }   # server báo mật khẩu đã lưu không còn đúng -> quên đi
    Update-Chat
    $form.Invalidate()
})
if ($NoLogin) { $sse = New-SseState 'chế độ mặc định (-NoLogin)' } else { Invoke-LoginFlow $true }
$timer.Start()

[System.Windows.Forms.Application]::Run($form)
