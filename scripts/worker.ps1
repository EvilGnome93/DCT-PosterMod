# PosterMod image worker. The mod starts it hidden; one instance runs at a time.
#
# Jobs arrive as cache\job_<id>.url (the URL is file content, never part of a
# command line). The worker checks the URL again, resolves the host and refuses
# private/local addresses, downloads with curl.exe through a config file with
# the checked IP pinned (no curl auto-redirects: every hop is checked again),
# checks size, type and resolution, converts to PNG and writes
# cache\job_<id>.res ("ok" + path, or "fail" + reason).
# Clipboard requests arrive as cache\clip_<id>.req; the answer (first line of
# the clipboard text, never logged) goes to cache\clip_<id>.res.
# It exits when the game stops writing cache\game_alive.txt.

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

# This script is in <mod folder>\scripts; everything it writes goes to <mod folder>\cache.
$Base = Join-Path (Split-Path $PSScriptRoot -Parent) 'cache'
$Img  = Join-Path $Base 'img'
$Tmp  = Join-Path $Base 'tmp'
$Ui   = Join-Path $Base 'ui'
foreach ($d in @($Base, $Img, $Tmp, $Ui)) { [void][IO.Directory]::CreateDirectory($d) }

$created = $false
$Mutex = New-Object Threading.Mutex($true, 'Local\DCTPosterModWorker', [ref]$created)
if (-not $created) { exit 0 }

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
$Curl = Join-Path $env:SystemRoot 'System32\curl.exe'
$LogFile = Join-Path $Base 'worker.log'
$Utf8 = New-Object Text.UTF8Encoding($false)

function Log([string]$m) {
  try { [IO.File]::AppendAllText($LogFile, ('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $m) + "`r`n", $Utf8) } catch {}
}
function Now { [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }
function WriteAtomic([string]$path, [string]$text) {
  $t = "$path.tmp"
  [IO.File]::WriteAllText($t, $text, $Utf8)
  Move-Item -LiteralPath $t -Destination $path -Force
}

# --- settings (written by the mod, clamped again here) ---------------------
$Defaults = @{ max_url_length = 512; max_download_mb = 8; max_image_px = 4096; max_texture_px = 1024
               timeout_s = 15; max_redirects = 3; cache_mb = 200; key = 'V'; image_fit = 'fill'; fill_aspect = 1.55 }
function Clamp($v, [double]$lo, [double]$hi, [double]$def) {
  try { $n = [double]$v } catch { return $def }
  if ([double]::IsNaN($n)) { return $def }
  [math]::Min($hi, [math]::Max($lo, $n))
}
function ReadSettings {
  $s = @{} + $Defaults
  try {
    $j = [IO.File]::ReadAllText((Join-Path $Base 'worker.json')) | ConvertFrom-Json
    foreach ($k in @($Defaults.Keys)) { if ($j.PSObject.Properties[$k]) { $s[$k] = $j.$k } }
  } catch {}
  $s.max_url_length  = [int](Clamp $s.max_url_length 32 2048 512)
  $s.max_download_mb = Clamp $s.max_download_mb 1 32 8
  $s.max_image_px    = [int](Clamp $s.max_image_px 256 8192 4096)
  $s.max_texture_px  = [int](Clamp $s.max_texture_px 256 2048 1024)
  $s.timeout_s       = [int](Clamp $s.timeout_s 3 60 15)
  $s.max_redirects   = [int](Clamp $s.max_redirects 0 5 3)
  $s.cache_mb        = [int](Clamp $s.cache_mb 10 2000 200)
  if ("$($s.key)" -cnotmatch '^[A-Z0-9]{1,12}$') { $s.key = 'V' }
  if ("$($s.image_fit)" -cne 'fit') { $s.image_fit = 'fill' }
  # Width / height of the poster paper (sent by the mod); "fill" crops images to it.
  $s.fill_aspect     = [math]::Round((Clamp $s.fill_aspect 0.5 3 1.55), 3)
  $s
}

# --- URL and address checks -------------------------------------------------
$UrlChars = '^[A-Za-z0-9\-._~:/?#\[\]@!$&''()*+,;=%]+$'
$BlockedSuffix = @('.localhost', '.local', '.internal', '.lan', '.home.arpa', '.intranet', '.corp')

function CheckUrl([string]$u, $s) {
  if ($null -eq $u) { throw 'bad URL' }
  $u = $u.Trim()
  if ($u.Length -eq 0 -or $u.Length -gt $s.max_url_length) { throw 'bad URL (length)' }
  if ($u -cnotmatch $UrlChars) { throw 'bad URL (characters)' }
  if (($u -replace '%[0-9A-Fa-f]{2}', '').Contains('%')) { throw 'bad URL (escape)' }
  $uri = $null
  if (-not [Uri]::TryCreate($u, [UriKind]::Absolute, [ref]$uri)) { throw 'bad URL' }
  if ($uri.Scheme -ne 'http' -and $uri.Scheme -ne 'https') { throw 'only http and https' }
  if ($uri.UserInfo) { throw 'bad URL (user name)' }
  if ($uri.HostNameType -ne [UriHostNameType]::Dns -and $uri.HostNameType -ne [UriHostNameType]::IPv4) { throw 'bad URL (host)' }
  $h = $uri.IdnHost.ToLowerInvariant().TrimEnd('.')
  if ($h -eq 'localhost') { throw 'blocked address' }
  foreach ($x in $BlockedSuffix) { if ($h.EndsWith($x)) { throw 'blocked address' } }
  $uri
}

function IsBlocked4([int]$a, [int]$b, [int]$c) {
  ($a -eq 0) -or ($a -eq 10) -or ($a -eq 127) -or ($a -ge 224) -or
  ($a -eq 100 -and $b -ge 64 -and $b -le 127) -or ($a -eq 169 -and $b -eq 254) -or
  ($a -eq 172 -and $b -ge 16 -and $b -le 31) -or ($a -eq 192 -and $b -eq 168) -or
  ($a -eq 192 -and $b -eq 0 -and ($c -eq 0 -or $c -eq 2)) -or ($a -eq 192 -and $b -eq 88 -and $c -eq 99) -or
  ($a -eq 198 -and ($b -eq 18 -or $b -eq 19)) -or ($a -eq 198 -and $b -eq 51 -and $c -eq 100) -or
  ($a -eq 203 -and $b -eq 0 -and $c -eq 113)
}

function IsBlocked([Net.IPAddress]$ip) {
  $b = $ip.GetAddressBytes()
  if ($ip.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork) { return (IsBlocked4 $b[0] $b[1] $b[2]) }
  if ($ip.IsIPv4MappedToIPv6) { return (IsBlocked $ip.MapToIPv4()) }
  if ([Net.IPAddress]::IsLoopback($ip) -or $ip.IsIPv6LinkLocal -or $ip.IsIPv6SiteLocal -or $ip.IsIPv6Multicast) { return $true }
  if (($b[0] -band 0xFE) -eq 0xFC) { return $true }                                         # fc00::/7
  if (($b | Measure-Object -Sum).Sum -eq 0) { return $true }                                # ::
  if ($b[0] -eq 0x20 -and $b[1] -eq 0x01 -and $b[2] -eq 0x0D -and $b[3] -eq 0xB8) { return $true }  # docs
  if ($b[0] -eq 0x00 -and $b[1] -eq 0x64 -and $b[2] -eq 0xFF -and $b[3] -eq 0x9B) { return (IsBlocked4 $b[12] $b[13] $b[14]) }  # NAT64
  if ($b[0] -eq 0x20 -and $b[1] -eq 0x02) { return (IsBlocked4 $b[2] $b[3] $b[4]) }         # 6to4
  $false
}

# Every address of the host must be public (a mix is refused). Returns the
# first IPv4 address; curl is pinned to it.
function ResolveHost([string]$h) {
  $ip = $null
  if ([Net.IPAddress]::TryParse($h, [ref]$ip)) { $addrs = @($ip) }
  else {
    try {
      $t = [Net.Dns]::GetHostAddressesAsync($h)
      if (-not $t.Wait(6000)) { throw 'timeout' }
      $addrs = @($t.Result)
    } catch { throw 'host not found' }
  }
  if ($addrs.Count -eq 0) { throw 'host not found' }
  foreach ($a in $addrs) { if (IsBlocked $a) { throw 'blocked address' } }
  $v4 = @($addrs | Where-Object { $_.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork })
  if ($v4.Count -eq 0) { throw 'host has no IPv4 address' }
  $v4[0].ToString()
}

# --- download -----------------------------------------------------------------
function Download($uri, [string]$ip, $s, [string]$out, [string]$id) {
  $h = $uri.IdnHost
  $port = $uri.Port
  # Rebuilt from the parsed parts, so curl sees exactly the host that was checked.
  $target = '{0}://{1}:{2}{3}' -f $uri.Scheme, $h, $port, $uri.PathAndQuery
  if ($target -cnotmatch $UrlChars) { throw 'bad URL (characters)' }
  $max = [long]($s.max_download_mb * 1MB)
  $cfg = Join-Path $Tmp "$id.cfg"
  $lines = @(
    "url = `"$target`"",
    "resolve = `"${h}:${port}:${ip}`"",
    "output = `"$($out.Replace('\', '/'))`"",
    "max-filesize = $max",
    "max-time = $($s.timeout_s)",
    'connect-timeout = 8',
    'proto = "=http,https"',
    'noproxy = "*"',
    'user-agent = "PosterMod/1.0"',
    'header = "Accept: image/png,image/jpeg,image/gif,image/bmp;q=0.9,*/*;q=0.1"',
    'silent',
    'show-error',
    'write-out = "%{http_code}|%{redirect_url}"'
  )
  [IO.File]::WriteAllText($cfg, ($lines -join "`n") + "`n", $Utf8)
  try {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $Curl
    $psi.Arguments = '-K "' + $cfg + '"'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = [Diagnostics.Process]::Start($psi)
    $so = $p.StandardOutput.ReadToEndAsync()
    $se = $p.StandardError.ReadToEndAsync()
    $deadline = (Get-Date).AddSeconds($s.timeout_s + 5)
    while (-not $p.WaitForExit(100)) {
      $big = $false
      try { $big = ([IO.FileInfo]$out).Length -gt $max } catch {}
      if ($big -or (Get-Date) -gt $deadline) {
        try { $p.Kill() } catch {}
        [void]$p.WaitForExit(3000)
        if ($big) { throw 'file too large' } else { throw 'timed out' }
      }
    }
    $p.WaitForExit()
    $code = $p.ExitCode
    $wo = $so.Result
    $err = $se.Result
  } finally { Remove-Item -LiteralPath $cfg -Force -ErrorAction SilentlyContinue }
  if ($code -eq 63) { throw 'file too large' }
  if ($code -eq 28) { throw 'timed out' }
  if ($code -eq 6 -or $code -eq 7) { throw 'could not connect' }
  if ($code -eq 35 -or $code -eq 60) { throw 'secure connection failed' }
  if ($code -ne 0) { Log "curl exit $code $($err.Trim())"; throw "download failed (curl $code)" }
  $parts = "$wo".Split('|', 2)
  $status = 0
  [void][int]::TryParse($parts[0], [ref]$status)
  @{ status = $status; redirect = $(if ($parts.Count -gt 1) { $parts[1].Trim() } else { '' }) }
}

# --- image check and conversion -------------------------------------------------
function ImageKind([string]$path) {
  $hd = New-Object byte[] 12
  $fs = [IO.File]::OpenRead($path)
  try { $n = $fs.Read($hd, 0, 12) } finally { $fs.Close() }
  if ($n -lt 4) { throw 'not an image' }
  if ($hd[0] -eq 0x89 -and $hd[1] -eq 0x50 -and $hd[2] -eq 0x4E -and $hd[3] -eq 0x47) { return 'png' }
  if ($hd[0] -eq 0xFF -and $hd[1] -eq 0xD8 -and $hd[2] -eq 0xFF) { return 'jpeg' }
  if ($hd[0] -eq 0x47 -and $hd[1] -eq 0x49 -and $hd[2] -eq 0x46 -and $hd[3] -eq 0x38) { return 'gif' }
  if ($hd[0] -eq 0x42 -and $hd[1] -eq 0x4D) { return 'bmp' }
  if ($n -ge 12 -and $hd[0] -eq 0x52 -and $hd[1] -eq 0x49 -and $hd[8] -eq 0x57 -and $hd[9] -eq 0x45 -and $hd[10] -eq 0x42 -and $hd[11] -eq 0x50) {
    throw 'WebP is not supported (use PNG, JPEG or GIF)'
  }
  throw 'not an image (PNG, JPEG, GIF or BMP)'
}

# Returns a new bitmap: the centre of $bmp with width/height = $aspect, or $bmp
# itself when it already has (almost) that shape.
function CropToAspect([Drawing.Bitmap]$bmp, [double]$aspect) {
  $w = $bmp.Width; $h = $bmp.Height
  $cw = $w; $ch = $h
  if ($w / [double]$h -gt $aspect) { $cw = [math]::Max(1, [int][math]::Round($h * $aspect)) }
  else { $ch = [math]::Max(1, [int][math]::Round($w / $aspect)) }
  if ([math]::Abs($cw - $w) -le 1 -and [math]::Abs($ch - $h) -le 1) { return $bmp }
  $x = [int](($w - $cw) / 2); $y = [int](($h - $ch) / 2)
  $bmp.Clone((New-Object Drawing.Rectangle($x, $y, $cw, $ch)), $bmp.PixelFormat)
}

function ConvertImage([string]$raw, [string]$png, $s) {
  $len = ([IO.FileInfo]$raw).Length
  if ($len -le 0) { throw 'empty file' }
  if ($len -gt [long]($s.max_download_mb * 1MB)) { throw 'file too large' }
  [void](ImageKind $raw)
  $fs = [IO.File]::OpenRead($raw)
  try {
    # validateImageData = false: reads the header only, so the size is known
    # before any pixels are decoded.
    $img = [Drawing.Image]::FromStream($fs, $false, $false)
    try {
      $w = $img.Width; $h = $img.Height
      if ($w -lt 1 -or $h -lt 1 -or $w -gt $s.max_image_px -or $h -gt $s.max_image_px) {
        throw "image too big (${w}x${h}, max $($s.max_image_px))"
      }
      $flip = $null
      if ($img.PropertyIdList -contains 0x0112) {
        switch ([int]$img.GetPropertyItem(0x0112).Value[0]) {
          2 { $flip = 'RotateNoneFlipX' } 3 { $flip = 'Rotate180FlipNone' } 4 { $flip = 'Rotate180FlipX' }
          5 { $flip = 'Rotate90FlipX' }   6 { $flip = 'Rotate90FlipNone' }  7 { $flip = 'Rotate270FlipX' }
          8 { $flip = 'Rotate270FlipNone' }
        }
      }
      $scale = [math]::Min(1.0, $s.max_texture_px / [double][math]::Max($w, $h))
      $tw = [math]::Max(1, [int][math]::Round($w * $scale))
      $th = [math]::Max(1, [int][math]::Round($h * $scale))
      $bmp = New-Object Drawing.Bitmap($tw, $th, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
      try {
        $g = [Drawing.Graphics]::FromImage($bmp)
        try {
          $g.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
          $g.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
          $g.CompositingQuality = [Drawing.Drawing2D.CompositingQuality]::HighQuality
          $g.Clear([Drawing.Color]::White)   # transparent parts show white
          $attr = New-Object Drawing.Imaging.ImageAttributes
          $attr.SetWrapMode([Drawing.Drawing2D.WrapMode]::TileFlipXY)
          $g.DrawImage($img, (New-Object Drawing.Rectangle(0, 0, $tw, $th)), 0, 0, $w, $h, [Drawing.GraphicsUnit]::Pixel, $attr)
        } finally { $g.Dispose() }
        if ($flip) { $bmp.RotateFlip([Drawing.RotateFlipType]$flip) }
        if ($s.image_fit -eq 'fill') {
          # Cut the middle out at the face's shape, so the image covers the
          # whole white face (no bars; the edges of other shapes are lost).
          $cut = CropToAspect $bmp $s.fill_aspect
          if ($cut -ne $bmp) { $bmp.Dispose(); $bmp = $cut }
        }
        $t = "$png.tmp"
        $bmp.Save($t, [Drawing.Imaging.ImageFormat]::Png)
        Move-Item -LiteralPath $t -Destination $png -Force
      } finally { $bmp.Dispose() }
    } finally { $img.Dispose() }
  } finally { $fs.Close() }
}

function Sha([string]$t) {
  $sha = [Security.Cryptography.SHA256]::Create()
  try { -join ($sha.ComputeHash($Utf8.GetBytes($t)) | ForEach-Object { $_.ToString('x2') }) } finally { $sha.Dispose() }
}

# Returns @{ ask; file }: the image as PNG, or (ask = true) a card that names the
# website, when the image is not cached and the job says "download no" (the
# player has not allowed this download).
function ProcessJob([string]$id, [string]$job) {
  $s = ReadSettings
  # Line 1: the URL. Optional lines: "aspect <width/height>" of the poster paper
  # (for the "fill" crop), "download yes|no" and "lang en|nl" (for the card).
  # Anything else is ignored.
  $lines = "$job" -split "`r?`n"
  $url = "$($lines[0])".Trim()
  $download = $true
  $lang = 'en'
  foreach ($line in @($lines | Select-Object -Skip 1)) {
    if ($line -match '^aspect ([0-9]{1,2}(\.[0-9]{1,4})?)$') {
      $s.fill_aspect = [math]::Round((Clamp $Matches[1] 0.3 3 1.55), 3)
    } elseif ($line -ceq 'download no') {
      $download = $false
    } elseif ($line -ceq 'lang nl') {
      $lang = 'nl'
    }
  }
  # Separate files per fit mode, so changing the setting never shows an old shape.
  $sha = Sha $url
  $png = Join-Path $Img ($sha + $(if ($s.image_fit -eq 'fill') { "_fill$([int]($s.fill_aspect * 1000)).png" } else { '.png' }))
  if (Test-Path -LiteralPath $png) {
    ([IO.FileInfo]$png).LastWriteTimeUtc = [DateTime]::UtcNow
    return @{ ask = $false; file = $png }
  }
  # The file as it was downloaded: another shape is cut from it without
  # contacting the website again. ConvertImage checks it again like a new file.
  $src = Join-Path $Img "$sha.src"
  if (Test-Path -LiteralPath $src) {
    ConvertImage $src $png $s
    ([IO.FileInfo]$src).LastWriteTimeUtc = [DateTime]::UtcNow
    return @{ ask = $false; file = $png }
  }
  $uri = CheckUrl $url $s
  if (-not $download) { return @{ ask = $true; file = (MakeAskCard $uri.IdnHost $lang $s.key) } }
  $raw = Join-Path $Tmp "$id.bin"
  try {
    for ($hop = 0; ; $hop++) {
      $ip = ResolveHost $uri.IdnHost
      Remove-Item -LiteralPath $raw -Force -ErrorAction SilentlyContinue
      $r = Download $uri $ip $s $raw $id
      if ($r.status -ge 300 -and $r.status -lt 400) {
        if (-not $r.redirect) { throw "redirect without target ($($r.status))" }
        if ($hop -ge $s.max_redirects) { throw 'too many redirects' }
        $uri = CheckUrl $r.redirect $s
        continue
      }
      if ($r.status -ne 200) { throw "server answered $($r.status)" }
      break
    }
    ConvertImage $raw $png $s
    Move-Item -LiteralPath $raw -Destination $src -Force
  } finally { Remove-Item -LiteralPath $raw -Force -ErrorAction SilentlyContinue }
  @{ ask = $false; file = $png }
}

# --- placeholders and cache upkeep -----------------------------------------------
# A strip of silver duct tape: fabric weave, a soft sheen along the middle, and
# torn (see-through) ends. Same picture every time (fixed random seed).
function MakeDuctTape([string]$path) {
  $W = 256; $H = 76
  $rnd = New-Object Random 7
  $bmp = New-Object Drawing.Bitmap($W, $H, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
  try {
    # Torn ends: per row, how far the tape is missing at each end.
    $left = New-Object int[] $H; $right = New-Object int[] $H
    $l = 6; $r = 6
    for ($y = 0; $y -lt $H; $y++) {
      $l = [math]::Max(0, [math]::Min(14, $l + $rnd.Next(-3, 4))); $left[$y] = $l
      $r = [math]::Max(0, [math]::Min(14, $r + $rnd.Next(-3, 4))); $right[$y] = $r
    }
    for ($y = 0; $y -lt $H; $y++) {
      $v = $y / [double]($H - 1)
      $sheen = 26 * [math]::Exp(-[math]::Pow(($v - 0.38) / 0.18, 2))   # light band
      $edge = if ($y -lt 2 -or $y -ge $H - 2) { -28 } else { 0 }        # darker long edges
      for ($x = 0; $x -lt $W; $x++) {
        if ($x -lt $left[$y] -or $x -ge $W - $right[$y]) {
          $bmp.SetPixel($x, $y, [Drawing.Color]::FromArgb(0, 0, 0, 0)); continue
        }
        $weave = 0
        if ($x % 4 -eq 0) { $weave += 9 }    # threads along the tape
        if ($y % 3 -eq 0) { $weave -= 7 }    # threads across
        $fray = if ($x -lt $left[$y] + 2 -or $x -ge $W - $right[$y] - 2) { -18 } else { 0 }
        $n = 150 + $sheen + $edge + $weave + $fray + $rnd.Next(-7, 8)
        $g = [int][math]::Max(0, [math]::Min(255, $n))
        $bmp.SetPixel($x, $y, [Drawing.Color]::FromArgb(255, $g, [math]::Min(255, $g + 2), [math]::Min(255, $g + 6)))
      }
    }
    $t = "$path.tmp"
    $bmp.Save($t, [Drawing.Imaging.ImageFormat]::Png)
    Move-Item -LiteralPath $t -Destination $path -Force
  } finally { $bmp.Dispose() }
}

# A dark card with white text; the text gets smaller until it fits.
function DrawCard([string]$path, [string]$text, [int]$size) {
  $bmp = New-Object Drawing.Bitmap(1024, 660)
  try {
    $g = [Drawing.Graphics]::FromImage($bmp)
    try {
      $g.TextRenderingHint = [Drawing.Text.TextRenderingHint]::AntiAliasGridFit
      $g.Clear([Drawing.Color]::FromArgb(255, 36, 40, 46))
      $pen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(255, 90, 98, 110), 8)
      $g.DrawRectangle($pen, 24, 24, 976, 612)
      $pen.Dispose()
      $sf = New-Object Drawing.StringFormat
      $sf.Alignment = [Drawing.StringAlignment]::Center
      $sf.LineAlignment = [Drawing.StringAlignment]::Center
      while ($true) {
        $font = New-Object Drawing.Font('Segoe UI', $size, [Drawing.FontStyle]::Bold, [Drawing.GraphicsUnit]::Pixel)
        if ($size -le 20 -or $g.MeasureString($text, $font).Width -le 930) { break }
        $font.Dispose()
        $size -= 4
      }
      $g.DrawString($text, $font, [Drawing.Brushes]::White, (New-Object Drawing.RectangleF(0, 0, 1024, 660)), $sf)
      $font.Dispose()
    } finally { $g.Dispose() }
    $t = "$path.tmp"
    $bmp.Save($t, [Drawing.Imaging.ImageFormat]::Png)
  } finally { $bmp.Dispose() }
  Move-Item -LiteralPath $t -Destination $path -Force
}

# The card on a poster whose image waits for this player's OK. It names the
# website, so the player can decide. The host name comes from CheckUrl (plain
# ASCII; look-alike letters show as xn--...). Of a long one the end is shown:
# that is the part that says whose website it is.
function MakeAskCard([string]$site, [string]$lang, [string]$key) {
  $path = Join-Path $Ui ("v2_ask_{0}_{1}_{2}.png" -f $lang, $key, (Sha $site).Substring(0, 16))
  if (-not (Test-Path -LiteralPath $path)) {
    if ($site.Length -gt 40) { $site = '...' + $site.Substring($site.Length - 37) }
    $text = if ($lang -eq 'nl') { "Afbeelding van`n$site`n`nKijk hier en druk op $key`nom te laden" }
            else { "Image from`n$site`n`nLook here and press $key`nto load it" }
    DrawCard $path $text 60
  }
  $path
}

function MakePlaceholders {
  $key = (ReadSettings).key
  $Placeholders = @{
    'loading_en' = 'Loading image...'; 'failed_en' = 'Image failed'
    'loading_nl' = 'Afbeelding laden...'; 'failed_nl' = 'Afbeelding mislukt'
    "empty_en_$key" = "Copy an image link,`nlook here and press $key"
    "empty_nl_$key" = "Kopieer een afbeeldingslink,`nkijk hier en druk op $key"
  }
  foreach ($k in $Placeholders.Keys) {
    $path = Join-Path $Ui "v2_$k.png"
    if (Test-Path -LiteralPath $path) { continue }
    DrawCard $path $Placeholders[$k] $(if ($k.StartsWith('empty')) { 60 } else { 84 })
  }
  # Plain colours: the paper behind the image, and the tape on the corners.
  $path = Join-Path $Ui 'v2_ducttape.png'
  if (-not (Test-Path -LiteralPath $path)) { MakeDuctTape $path }
  # Build preview of a Poster: see-through green (can place) and red (can't),
  # with a stronger edge.
  foreach ($c in @(@('ghost_ok', 70, 230, 120), @('ghost_bad', 235, 70, 60))) {
    $path = Join-Path $Ui "v2_$($c[0]).png"
    if (Test-Path -LiteralPath $path) { continue }
    $bmp = New-Object Drawing.Bitmap(90, 58, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.Clear([Drawing.Color]::FromArgb(110, $c[1], $c[2], $c[3]))
    $pen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(230, $c[1], $c[2], $c[3]), 2)
    $g.DrawRectangle($pen, 1, 1, 87, 55)
    $pen.Dispose(); $g.Dispose()
    $t = "$path.tmp"
    $bmp.Save($t, [Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    Move-Item -LiteralPath $t -Destination $path -Force
  }
  # The leading comma keeps this a list with ONE list in it; without it PowerShell
  # flattens it and loops over 'backing', 240, ... (made "v2_b.png", then failed).
  foreach ($c in @(,@('backing', 240, 240, 236))) {
    $path = Join-Path $Ui "v2_$($c[0]).png"
    if (Test-Path -LiteralPath $path) { continue }
    $bmp = New-Object Drawing.Bitmap(32, 32)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.Clear([Drawing.Color]::FromArgb(255, $c[1], $c[2], $c[3]))
    $g.Dispose()
    $t = "$path.tmp"
    $bmp.Save($t, [Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    Move-Item -LiteralPath $t -Destination $path -Force
  }
}

# Placeholder images of older mod versions (v1_*, the black tape, a test image)
# and the website cards of earlier sessions (made again when needed).
# Only files directly in the mod's own cache folders, never anything else.
function RemoveOldFiles {
  $old = @(Get-ChildItem -LiteralPath $Ui -Filter '*.png' -File | Where-Object { -not $_.Name.StartsWith('v2_') -or $_.Name.StartsWith('v2_ask_') })
  foreach ($n in @('v2_b.png', 'v2_tape.png')) {
    $f = Join-Path $Ui $n
    if (Test-Path -LiteralPath $f) { $old += Get-Item -LiteralPath $f }
  }
  $t = Join-Path $Base 'test.png'
  if (Test-Path -LiteralPath $t) { $old += Get-Item -LiteralPath $t }
  foreach ($f in $old) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
  if ($old.Count -gt 0) { Log "removed $($old.Count) old cache files" }
}

function PruneCache {
  $s = ReadSettings
  $files = @(Get-ChildItem -LiteralPath $Img -File | Sort-Object LastWriteTimeUtc -Descending)
  $total = 0L
  foreach ($f in $files) {
    $total += $f.Length
    if ($total -gt [long]$s.cache_mb * 1MB) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
  }
  Get-ChildItem -LiteralPath $Tmp -File | Remove-Item -Force -ErrorAction SilentlyContinue
}

# First line of the clipboard text. The text can be anything (even a password),
# so it is only handed to the game, never logged; the game checks it as a URL.
function ReadClipboard {
  $t = ''
  try { $t = [Windows.Forms.Clipboard]::GetText() } catch { return "fail`nclipboard not readable" }
  if (-not $t) { return "fail`nclipboard is empty" }
  $line = ($t -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1)
  if (-not $line) { return "fail`nclipboard is empty" }
  $line = $line.Trim()
  if ($line.Length -gt 2048) { return "fail`nclipboard text is too long" }
  # Only a valid image link is written to the cache folder; any other text
  # (it could be a password) never leaves this process.
  try { [void](CheckUrl $line (ReadSettings)) } catch { return "fail`nthe clipboard has no valid image link" }
  "ok`n$line"
}

# Clipboard answers and requests left over from an earlier session: an old
# answer may hold a link, and an old request must not read the clipboard now.
# A request younger than 15 s can belong to the key press that started this worker.
function RemoveStaleClipFiles {
  Get-ChildItem -LiteralPath $Base -Filter 'clip_*.res' -File | Remove-Item -Force -ErrorAction SilentlyContinue
  $limit = (Get-Date).ToUniversalTime().AddSeconds(-15)
  Get-ChildItem -LiteralPath $Base -Filter 'clip_*.req' -File |
    Where-Object { $_.LastWriteTimeUtc -lt $limit } | Remove-Item -Force -ErrorAction SilentlyContinue
}

function CleanReason([string]$m) {
  $m = ($m -replace '[^A-Za-z0-9 .,()/:%x-]', ' ').Trim()
  if ($m.Length -gt 90) { $m = $m.Substring(0, 90) }
  if (-not $m) { $m = 'unknown error' }
  $m
}

# --- main loop ----------------------------------------------------------------
Log "worker started (pid $PID)"
try { RemoveStaleClipFiles } catch { Log "old clipboard files not removed: $($_.Exception.Message)" }
try { RemoveOldFiles } catch { Log "old cache files not removed: $($_.Exception.Message)" }
try { MakePlaceholders } catch { Log "placeholders failed: $($_.Exception.Message)" }
try { PruneCache } catch { Log "cache prune failed: $($_.Exception.Message)" }

$aliveFile = Join-Path $Base 'worker_alive.txt'
$gameFile  = Join-Path $Base 'game_alive.txt'
$lastAlive = 0
# Last heartbeat seen from the game. A failed read (the game replaces the file
# every 2 s, so it can be missing for a moment) keeps the old value: only a
# heartbeat that really stays old for 30 s ends the worker.
$game = Now
# A mod update replaces this file: then this (old) worker stops, so the next
# start runs the new code instead of finding the old one still alive.
$scriptFile = $PSCommandPath
$scriptTime = try { (Get-Item -LiteralPath $scriptFile).LastWriteTimeUtc } catch { $null }
try {
  while ($true) {
    $now = Now
    if ($now - $lastAlive -ge 2) {
      try { WriteAtomic $aliveFile "$now" } catch {}
      $lastAlive = $now
      try {
        if ($scriptTime -and (Get-Item -LiteralPath $scriptFile).LastWriteTimeUtc -ne $scriptTime) {
          Log 'worker script changed (mod update), exiting'; break
        }
      } catch {}
    }
    try {
      $t = [long]([IO.File]::ReadAllText($gameFile).Trim())
      if ($t -gt $game) { $game = $t }
    } catch {}
    if ($now - $game -gt 30) { Log 'game heartbeat stopped, exiting'; break }

    foreach ($f in @(Get-ChildItem -LiteralPath $Base -Filter 'job_*.url' -File | Sort-Object LastWriteTimeUtc)) {
      if ($f.Name -notmatch '^job_([a-z0-9_]{1,40})\.url$') { Remove-Item -LiteralPath $f.FullName -Force; continue }
      $id = $Matches[1]
      $url = $null
      try { $url = [IO.File]::ReadAllText($f.FullName, $Utf8) } catch { continue }
      if ($url.Length -gt 4096) { $url = '' }   # longer than any allowed URL + shape line
      Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
      $t0 = Get-Date
      try {
        $r = ProcessJob $id $url
        if (-not $r.ask) {
          $res = "ok`n$($r.file)"
          Log ("{0} ok in {1:N1} s" -f $id, ((Get-Date) - $t0).TotalSeconds)
        } else {
          $res = "ask`n$($r.file)"
          Log "$id not in the cache, download not allowed by the player"
        }
      } catch {
        $reason = CleanReason $_.Exception.Message
        $res = "fail`n$reason"
        Log "$id failed: $reason"
      }
      WriteAtomic (Join-Path $Base "job_$id.res") $res
      $now = Now
      try { WriteAtomic $aliveFile "$now" } catch {}
      $lastAlive = $now
    }
    foreach ($f in @(Get-ChildItem -LiteralPath $Base -Filter 'clip_*.req' -File)) {
      if ($f.Name -notmatch '^clip_([a-z0-9_]{1,40})\.req$') { Remove-Item -LiteralPath $f.FullName -Force; continue }
      $id = $Matches[1]
      Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
      WriteAtomic (Join-Path $Base "clip_$id.res") (ReadClipboard)
      Log "$id clipboard read"
    }
    if ($now % 30 -eq 0) { try { MakePlaceholders } catch {} }
    Start-Sleep -Milliseconds 200
  }
} finally {
  Remove-Item -LiteralPath $aliveFile -Force -ErrorAction SilentlyContinue
  $Mutex.ReleaseMutex()
}
