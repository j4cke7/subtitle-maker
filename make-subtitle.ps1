# สร้างซับ .srt จากเสียงพูดในวิดีโอ ตามภาษาที่พูด ทำงานในเครื่องทั้งหมด
# ตัวอย่าง: .\make-subtitle.ps1 "D:\หนัง.mkv" -Track 2 -Language th
param(
    [Parameter(Mandatory)][string]$Path,
    [int]$Track = 1,              # แทร็กเสียงที่เท่าไร นับจาก 1
    [string]$Language = 'auto',   # รหัสภาษาของ whisper เช่น th en ja
    [string]$OutDir,              # ไม่ใส่ = ข้างวิดีโอ
    [switch]$UseExisting,         # ถ้าในไฟล์มีซับข้อความภาษาที่พูดอยู่แล้ว ดึงมาใช้แทนการถอดเสียง
    [switch]$Embed,               # สร้างวิดีโอ .sub.mkv ที่มีซับอยู่ในไฟล์ด้วย ไม่มีผลเมื่อใช้ซับที่มากับไฟล์
    [string]$Font,                # ชื่อฟอนต์ในเครื่อง ใส่แล้วได้ .ass ที่ระบุฟอนต์เพิ่มอีกไฟล์ และแทร็กในวิดีโอใช้ไฟล์นี้
    [string]$StatusDir            # ที่เก็บไฟล์ชั่วคราวและสถานะ หน้าต่างโปรแกรมใช้อ่านความคืบหน้า
)
. (Join-Path $PSScriptRoot 'subtitle-common.ps1')

$bytesPerSecond = 32000  # 16 kHz 16 บิต ช่องเดียว
$pad = 0.25              # เผื่อหัวท้ายช่วงพูด กันคำขาด
$splitGap = 1.5          # เงียบในหนังนานกว่านี้ ซับหนึ่งบรรทัดไม่ควรค้างข้ามไป
$longest = 84            # ตัวอักษรต่อซับ เกินนี้อ่านไม่ทันและล้นสองบรรทัด
$fewestPerMinute = 1     # ซับในไฟล์ที่มีน้อยกว่านี้น่าจะเป็นแค่ป้ายหรือไม่ครบ
$shortest = 1.0          # ซับสั้นกว่านี้อ่านไม่ทัน
$silentDb = -50          # เสียงที่ดังสุดยังไม่ถึงระดับนี้คือช่องว่างเปล่า
$drift = 5.0             # สองรอบจับเวลาประโยคเดียวกันห่างกันได้ราวนี้

# ประโยคที่ whisper แต่งทับความเงียบหรือดนตรี แม้โผล่ครั้งเดียว เทียบหลังตัดเว้นวรรคและเครื่องหมายแล้ว
# ใช้กับรอบฟังทั้งเรื่องเท่านั้น ถ้าคนพูดจริง รอบหลักจะได้ยินเอง
$invented = @(
    'ご(視聴|清聴)ありがとうございま'
    'チャンネル登録を?お願い'
    '^次回予告$'
    '^音楽$'
    '^(thankyou|thanks)forwatching$'
    '^pleasesubscribe(tomychannel)?$'
    'amaraorg'
    '^(โปรด)?ติดตามตอนต่อไป(นะ)?(ครับ|คะ|ค่ะ)?$'
    '^ขอบคุณ(ที่|สำหรับการ)(รับชม|ติดตาม)(นะ)?(ครับ|คะ|ค่ะ)?$'
) -join '|'

function Write-Status($name, $data) {
    [IO.File]::WriteAllText((Join-Path $work $name), ($data | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
}
function Invoke-Tool($exe, $arguments, $name) {
    $line = ($arguments | ForEach-Object { if ("$_" -match '\s') { "`"$_`"" } else { "$_" } }) -join ' '
    $p = Start-Process $exe -ArgumentList $line -NoNewWindow -PassThru -RedirectStandardOutput "$work\$name.out" -RedirectStandardError "$work\$name.err"
    [void]$p.Handle  # ไม่งั้นอ่าน ExitCode ไม่ได้
    $p.WaitForExit()
    if ($p.ExitCode -ne 0) { throw "$name ทำงานไม่สำเร็จ (รหัส $($p.ExitCode))" }
}

# ช่วงที่มีเสียงพูด: Start/End คือเวลาในหนัง At คือตำแหน่งในเสียงที่ตัดช่วงเงียบออกแล้ว
function Get-SpeechRegions($wav) {
    # เธรดเดียวเร็วกว่าหลายเธรดหลายเท่า เพราะงานแต่ละก้อนเล็กมาก
    Invoke-Tool $tools.vad @('-f', $wav, '-vm', $tools.vadModel, '-t', 1, '-np') 'vad'
    $length = [double]((Get-Item $wav).Length - 44) / $bytesPerSecond
    $regions = New-Object Collections.Generic.List[object]
    foreach ($line in [IO.File]::ReadLines("$work\vad.out")) {
        if ($line -notmatch 'start = ([\d.]+), end = ([\d.]+)') { continue }
        $start = [math]::Max(0.0, [double]$Matches[1] / 100 - $pad); $end = [math]::Min($length, [double]$Matches[2] / 100 + $pad)
        $last = if ($regions.Count) { $regions[$regions.Count - 1] }
        if ($last -and $start -le $last.End) { $last.End = [math]::Max($last.End, $end) }
        else { $regions.Add([pscustomobject]@{ Start = $start; End = $end; At = 0.0 }) }
    }
    $at = 0.0
    foreach ($r in $regions) { $r.At = $at; $at += $r.End - $r.Start }
    , $regions
}

# ต่อเฉพาะช่วงพูดเป็นไฟล์เดียว ช่วงเงียบทำให้ whisper แต่งประโยคขึ้นเอง
function Write-SpeechOnly($wav, $regions, $out) {
    $in = [IO.File]::OpenRead($wav); $to = [IO.File]::Create($out)
    try {
        $head = New-Object byte[] 44
        [void]$in.Read($head, 0, 44); $to.Write($head, 0, 44)
        foreach ($r in $regions) {
            $from = 2 * [int64]($r.Start * $bytesPerSecond / 2); $count = 2 * [int]($r.End * $bytesPerSecond / 2) - $from
            $buffer = New-Object byte[] $count
            [void]$in.Seek(44 + $from, 'Begin')
            $to.Write($buffer, 0, $in.Read($buffer, 0, $count))
        }
        $size = $to.Length
        [void]$to.Seek(4, 'Begin'); $to.Write([BitConverter]::GetBytes([uint32]($size - 8)), 0, 4)
        [void]$to.Seek(40, 'Begin'); $to.Write([BitConverter]::GetBytes([uint32]($size - 44)), 0, 4)
    }
    finally { $in.Dispose(); $to.Dispose() }
}

function ConvertTo-Seconds($stamp) { [TimeSpan]::ParseExact($stamp, 'hh\:mm\:ss\,fff', [Globalization.CultureInfo]::InvariantCulture).TotalSeconds }
function Format-Stamp($seconds) { [TimeSpan]::FromMilliseconds([math]::Round($seconds * 1000)).ToString('hh\:mm\:ss\,fff') }

function Read-Cues($srt) {
    foreach ($block in [IO.File]::ReadAllText($srt) -split '\r?\n\r?\n') {
        if ($block -notmatch '(?s)([\d:,]+) --> ([\d:,]+)\r?\n(.+)') { continue }
        [pscustomobject]@{ Start = ConvertTo-Seconds $Matches[1]; End = ConvertTo-Seconds $Matches[2]; Text = $Matches[3].Trim() }
    }
}

# แบ่งข้อความตามสัดส่วน ตัดเฉพาะตรงช่องว่างหรือท้ายประโยค ส่วนที่หาที่ตัดไม่ได้คืนเป็นข้อความว่าง
function Split-Text($text, $weights) {
    $breaks = @([regex]::Matches($text, '\s+|(?<=[、。？！])') | ForEach-Object {
            # ท้ายประโยคที่ห่างไม่เกินราวสองคำดีกว่าช่องว่างที่ใกล้สุด เพราะสัดส่วนเวลาเป็นแค่ค่าประมาณ
            $ends = $_.Index -gt 0 -and '.?!。？！'.Contains([string]$text[$_.Index - 1])
            [pscustomobject]@{ At = $_.Index + $_.Length; Bonus = $(if ($ends) { 12 } else { 0 }) }
        })
    $total = ($weights | Measure-Object -Sum).Sum
    $from = 0; $sum = 0.0
    for ($i = 0; $i -lt $weights.Count - 1; $i++) {
        $sum += $weights[$i]
        $want = $text.Length * $sum / $total
        $at = ($breaks | Where-Object { $_.At -ge $from } | Sort-Object { [math]::Abs($_.At - $want) - $_.Bonus } | Select-Object -First 1).At
        if ($null -eq $at) { $at = $from }
        $text.Substring($from, $at - $from).Trim(); $from = $at
    }
    $text.Substring($from).Trim()
}

# เวลาในเสียงที่ตัดแล้ว -> เวลาในหนัง
function Restore-Times($cues, $regions) {
    $n = 0
    $result = foreach ($cue in $cues) {
        while ($n -lt $regions.Count - 1 -and $regions[$n + 1].At -le $cue.Start) { $n++ }
        $cueEnd = [math]::Max($cue.End, $cue.Start + 0.01)
        $parts = for ($i = $n; $i -lt $regions.Count -and $regions[$i].At -lt $cueEnd; $i++) {
            $r = $regions[$i]
            $from = [math]::Max(0.0, $cue.Start - $r.At); $to = [math]::Min($r.End - $r.Start, $cueEnd - $r.At)
            if ($to -le $from) { continue }
            [pscustomobject]@{ Start = $r.Start + $from; End = $r.Start + $to; Length = $to - $from }
        }
        # เศษที่ล้นไปในช่วงเงียบเผื่อของช่วงข้างเคียงไม่ใช่คำพูดของบรรทัดนี้
        $real = @($parts | Where-Object { $_.Length -gt 1.5 * $pad })
        if (-not $real) { $real = @($parts | Sort-Object Length -Descending | Select-Object -First 1) }
        if (-not $real) { continue }
        # บรรทัดเดียวที่คร่อมช่วงเงียบในหนังคือหลายประโยคติดกัน แยกตามช่วงที่พูดจริง
        $groups = New-Object Collections.Generic.List[object]
        foreach ($p in $real) {
            $g = if ($groups.Count) { $groups[$groups.Count - 1] }
            if ($g -and $p.Start - $g.End -le $splitGap) { $g.End = $p.End; $g.Length += $p.Length } else { $groups.Add($p) }
        }
        $texts = @(Split-Text $cue.Text @($groups.Length))
        # หาที่ตัดไม่ได้ (ไทยหรือญี่ปุ่นที่ไม่เว้นวรรค) ให้ทั้งประโยคอยู่กับช่วงที่พูดนานสุด
        if ($texts -contains '') { $groups = @($groups | Sort-Object Length -Descending | Select-Object -First 1); $texts = , $cue.Text }
        for ($i = 0; $i -lt $groups.Count; $i++) {
            $count = [int][math]::Ceiling($texts[$i].Length / $longest)
            $step = ($groups[$i].End - $groups[$i].Start) / $count
            $pieces = @(Split-Text $texts[$i] (, 1 * $count))
            $from = 0  # ส่วนที่ว่างยกเวลาให้ส่วนถัดไป ซับจะได้ไม่ขึ้นช้า
            for ($k = 0; $k -lt $count; $k++) {
                if (-not $pieces[$k]) { continue }
                [pscustomobject]@{ Start = $groups[$i].Start + $from * $step; End = $groups[$i].Start + ($k + 1) * $step; Text = $pieces[$k] }
                $from = $k + 1
            }
        }
    }
    Repair-Cues $result
}

# ตัวอักษรล้วน ไว้เทียบว่าเป็นประโยคเดียวกันไหม
function Get-Letters($text) { ($text -replace '[^\p{L}\p{M}\p{Nd}]', '').ToLowerInvariant() }

# ตัดบรรทัดที่ whisper แต่งเองออกจากรอบฟังทั้งเรื่อง
function Remove-Invented($cues) {
    $said = @($cues | ForEach-Object { Get-Letters $_.Text })
    $times = @{}; foreach ($s in $said) { $times[$s]++ }
    for ($i = 0; $i -lt $said.Count; $i = $next) {
        for ($next = $i + 1; $next -lt $said.Count -and $said[$next] -eq $said[$i]; $next++) {}
        $s = $said[$i]
        if ($next - $i -ge 3 -or ($times[$s] -ge 5 -and $s.Length -ge 6)) { continue }
        # ไม่มีตัวอักษร หรือเป็นเสียงเดียวซ้ำตลอดบรรทัด เช่น ああああ
        if ($s -notmatch '\p{L}' -or ($s -replace '[ー〜っッ]', '') -match '^(.)\1{3,}$' -or $s -match $invented) { continue }
        $cues[$i..($next - 1)]
    }
}

# บรรทัดจากรอบฟังทั้งเรื่องที่ไม่ทับกับบรรทัดของรอบหลัก และไม่ใช่ประโยคเดียวกันที่จับเวลาคลาดไป
function Select-Missed($heard, $whole, $length) {
    $said = @($heard | ForEach-Object { [pscustomobject]@{ Start = $_.Start; End = $_.End; Letters = Get-Letters $_.Text } })
    $missed = @(foreach ($c in Remove-Invented @($whole)) {
            # เวลาจบเชื่อได้ แต่เวลาเริ่มอาจยืดย้อนข้ามช่วงเงียบยาว
            $c.Start = [math]::Max($c.Start, $c.End - 0.25 * $c.Text.Length - 0.5)
            $letters = Get-Letters $c.Text
            # คำสั้นๆ คนพูดซ้ำติดกันจริงได้บ่อย จึงไม่ถือว่าเป็นประโยคเดียวกัน
            $near = if ($letters.Length -ge 10) { $drift } else { 0 }
            $taken = $false
            foreach ($h in $said) {
                $gap = [math]::Max($c.Start - $h.End, $h.Start - $c.End)
                if ($gap -lt 0 -or ($gap -lt $near -and $h.Letters -eq $letters)) { $taken = $true; break }
            }
            if (-not $taken) { $c }
        })
    # ถือทั้งไฟล์เป็นช่วงพูดช่วงเดียว จะได้แบ่งบรรทัดยาวแบบเดียวกับรอบหลัก
    if ($missed) { Restore-Times $missed @([pscustomobject]@{ Start = 0.0; End = $length; At = 0.0 }) }
}

# เรียงเวลา ไม่ให้ซับซ้อนกัน และไม่เกินสองบรรทัดต่อซับ
function Repair-Cues($cues) {
    # สองบรรทัดที่เริ่มพร้อมกันต้องรวมกัน ไม่งั้นบรรทัดหนึ่งจะไม่มีเวลาแสดง
    $result = @($cues | Group-Object { Format-Stamp $_.Start } | ForEach-Object {
            $rows = @($_.Group.Text -split '\r?\n' | Select-Object -Unique)
            [pscustomobject]@{ Start = $_.Group[0].Start; End = ($_.Group | Measure-Object End -Maximum).Maximum; Text = $rows -join $(if ($rows.Count -le 2) { "`r`n" } else { ' ' }) }
        } | Sort-Object Start)
    for ($i = 0; $i -lt $result.Count; $i++) {
        $limit = if ($i + 1 -lt $result.Count) { $result[$i + 1].Start } else { [double]::MaxValue }
        $result[$i].End = [math]::Min($limit, [math]::Max($result[$i].End, $result[$i].Start + $shortest))
    }
    $result
}

function Format-AssStamp($seconds) {
    $t = [TimeSpan]::FromMilliseconds([math]::Round($seconds * 100) * 10)
    '{0}:{1:mm\:ss\.ff}' -f [math]::Floor($t.TotalHours), $t
}

# ซับชุดเดียวกับ .srt แต่ระบุฟอนต์และหน้าตาไว้ด้วย
function Write-Ass($cues, $out, $fontName, $aspect) {
    $height = [int][math]::Round(1920 / $aspect)
    $head = @(
        '[Script Info]', 'ScriptType: v4.00+', 'PlayResX: 1920', "PlayResY: $height", 'ScaledBorderAndShadow: yes', 'WrapStyle: 0', ''
        '[V4+ Styles]'
        'Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding'
        "Style: Default,$fontName,80,&H00FFFFFF,&H000000FF,&H00000000,&H80000000,0,0,0,0,100,100,0,0,1,3.5,1.5,2,45,45,45,1", ''
        '[Events]'
        'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text'
    )
    $events = foreach ($c in $cues) {
        # \ { } มีความหมายพิเศษใน ASS ตัว U+2060 ที่มองไม่เห็นกันไม่ให้ \ กลายเป็นคำสั่ง
        $text = $c.Text.Replace('\', "\$([char]0x2060)").Replace('{', '\{').Replace('}', '\}') -replace '\r?\n', '\N'
        "Dialogue: 0,$(Format-AssStamp $c.Start),$(Format-AssStamp $c.End),Default,,0,0,0,,$text"
    }
    [IO.File]::WriteAllText($out, ((@($head) + @($events)) -join "`r`n") + "`r`n", (New-Object Text.UTF8Encoding $true))
}

# ชื่อถูกใช้แล้วถ้ามีไฟล์นั้น หรือมีไฟล์ชื่อเดียวกันนามสกุล $also ที่จะเขียนคู่กัน
function Get-FreeName($folder, $name, $type, $also) {
    $out = Join-Path $folder "$name$type"
    for ($n = 2; (Test-Path -LiteralPath $out) -or ($also -and (Test-Path -LiteralPath ([IO.Path]::ChangeExtension($out, $also)))); $n++) {
        $out = Join-Path $folder "$name.$n$type"
    }
    $out
}

function Assert-FreeSpace($folder, $file) {
    $root = [IO.Path]::GetPathRoot($folder)
    if ($root.StartsWith('\\')) { return }  # โฟลเดอร์ในเครือข่ายถามที่ว่างแบบนี้ไม่ได้
    $free = (New-Object IO.DriveInfo $root).AvailableFreeSpace
    if ($free -lt $file.Length * 1.02) { throw ('ที่ว่างไม่พอ ต้องการราว {0:n1} GB เหลือ {1:n1} GB' -f ($file.Length / 1e9), ($free / 1e9)) }
}

# วิดีโอใหม่ที่มีซับอยู่ในไฟล์ ภาพและเสียงคัดลอกตรงๆ คุณภาพเท่าเดิม
function Add-Subtitle($file, $media, $sub, $spoken, $folder, $fontFile) {
    $out = Get-FreeName $folder "$($file.BaseName).sub" '.mkv'
    $partial = $out -replace '\.mkv$', '.partial.mkv'
    $new = $media.Subtitles.Count
    # ซับแบบ mp4 ใส่ใน mkv ตรงๆ ไม่ได้ ต้องแปลงเป็น srt
    $convert = for ($i = 0; $i -lt $new; $i++) { if ($media.Subtitles[$i].Codec -eq 'mov_text') { "-c:s:$i"; 'srt' } }
    # มีซับเดิมอยู่แล้วให้คงตัวหลักเดิมไว้ ผู้ใช้เลือกซับใหม่จากเมนูได้
    $main = if ($new) { '0' } else { 'default' }
    $codec = if ([IO.Path]::GetExtension($sub) -eq '.ass') { 'ass' } else { 'srt' }
    # แนบไฟล์ฟอนต์ไปด้วย เครื่องอื่นที่ไม่มีฟอนต์นี้จะได้แสดงเหมือนกัน ไฟล์แนบเดิมอยู่ครบ
    $attach = if ($fontFile) {
        $type = if ([IO.Path]::GetExtension($fontFile) -eq '.otf') { 'application/vnd.ms-opentype' } else { 'application/x-truetype-font' }
        '-attach'; $fontFile; "-metadata:s:t:$($media.Attachments)"; "mimetype=$type"
        # ไม่ตั้งชื่อเอง ffmpeg จะเก็บตำแหน่งเต็มในเครื่องลงไฟล์
        "-metadata:s:t:$($media.Attachments)"; "filename=$(Split-Path $fontFile -Leaf)"
    }
    Write-Status 'stage.json' @{ stage = 'embed'; bytes = $file.Length; partial = $partial }
    try {
        Invoke-Tool $tools.ffmpeg (@('-v', 'error', '-nostdin', '-y', '-fflags', '+genpts', '-i', $file.FullName, '-i', $sub, '-map', '0:V', '-map', '0:a', '-map', '0:s?', '-map', '1:0', '-map', '0:t?',
                '-c', 'copy') + $convert + $attach + @("-c:s:$new", $codec, "-metadata:s:s:$new", "language=$((Get-Language $spoken).Tags[0])", "-metadata:s:s:$new", 'title=Subtitle Maker',
                "-disposition:s:$new", $main, $partial)) 'embed'
        $done = Read-Media $partial
        if (-not $done -or $done.Pictures -ne $media.Pictures -or $done.Tracks.Count -ne $media.Tracks.Count -or $done.Subtitles.Count -ne $new + 1) { throw 'แทร็กในไฟล์ใหม่ไม่ครบ' }
        if ($done.Attachments -ne $media.Attachments + [int][bool]$fontFile) { throw 'ไฟล์แนบในไฟล์ใหม่ไม่ครบ' }
        if ($done.Seconds -lt $media.Seconds - 2) { throw 'ไฟล์ใหม่สั้นกว่าต้นฉบับ' }
        [IO.File]::Move($partial, $out)
    }
    finally { if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial } }
    $out
}

# ซับที่มากับไฟล์ แปลงเป็นข้อความล้วน
function Get-ExistingText($file, $media, $index) {
    Write-Status 'stage.json' @{ stage = 'existing' }
    Invoke-Tool $tools.ffmpeg @('-v', 'error', '-nostdin', '-y', '-i', $file.FullName, '-map', "0:s:$index", '-c:s', 'srt', "$work\existing.srt") 'ffmpeg'
    $clean = foreach ($c in Read-Cues "$work\existing.srt") {
        $rows = @(($c.Text -replace '<[^>]+>|\{\\[^}]*\}', '') -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if (-not $rows) { continue }
        $c.Text = $rows -join "`r`n"
        $c
    }
    $cues = @(Repair-Cues @($clean))
    if ($cues.Count -lt $fewestPerMinute * $media.Seconds / 60) { throw "ซับในไฟล์มีแค่ $($cues.Count) บรรทัด น่าจะไม่ครบ ลองถอดจากเสียงแทน" }
    @{ Language = (Get-Language $media.Subtitles[$index].Language).Code; Cues = $cues }
}

# ชื่อช่องกลางของเสียงรอบทิศ บทพูดในหนังอยู่ช่องนั้น ดนตรีและเสียงประกอบอยู่ช่องรอบๆ เป็นส่วนใหญ่
function Get-CentreChannel($audio) {
    if (-not $audio.Layout) { if ($audio.Channels -in 6, 8) { 'c2' } }
    elseif ($audio.Layout -match '^[5-7]\.[01](\((side|wide|wide-side)\))?$|^6\.1\(back\)$') { 'FC' }
}

# เสียงช่องเดียว 16 kHz สำหรับถอดเสียง
function Export-Audio($file, $audio, $out) {
    $from = @('-nostdin', '-y', '-i', $file.FullName, '-map', "0:a:$($audio.Number - 1)")
    # first_pts=0 เติมช่วงเงียบเมื่อเสียงเริ่มช้ากว่าภาพ ไม่งั้นซับจะเลื่อนทั้งเรื่อง
    $resample = 'aresample=16000:async=1:first_pts=0'
    $to = @('-ac', 1, '-c:a', 'pcm_s16le', '-bitexact', '-map_metadata', '-1', $out)
    $centre = Get-CentreChannel $audio
    if ($centre) {
        Invoke-Tool $tools.ffmpeg (@('-v', 'info', '-hide_banner', '-nostats') + $from + @('-af', "pan=mono|c0=$centre,$resample,volumedetect") + $to) 'ffmpeg'
        # ช่องกลางว่างเปล่า เช่น เสียงจริงอยู่แค่ซ้ายขวา ให้ฟังเสียงรวมแทน
        if ([IO.File]::ReadAllText("$work\ffmpeg.err") -notmatch 'max_volume: (-?[\d.]+) dB' -or [double]$Matches[1] -ge $silentDb) { return }
    }
    Invoke-Tool $tools.ffmpeg (@('-v', 'error') + $from + @('-af', $resample) + $to) 'ffmpeg'
}

function Invoke-Whisper($wav, $language, $stage, $seconds) {
    Write-Status 'stage.json' @{ stage = $stage; seconds = $seconds; lines = "$stage.out" }
    # ใช้ beam search ค่าเริ่มต้น: -bs 1 เร็วกว่าราว 20 วินาทีต่อเสียง 10 นาที แต่ทดสอบแล้วบทพูดไทยหายเป็นช่วง
    # -mc 0: ไม่ส่งข้อความก่อนหน้าไปช่วยเดา ไม่งั้นพอพลาดครั้งหนึ่งจะพูดซ้ำยาว
    Invoke-Tool $tools.whisper @('-m', $tools.model, '-f', $wav, '-l', $language, '-mc', 0, '-t', 1, '-osrt', '-of', "$work\$stage") $stage
    if ($language -eq 'auto') {
        if ([IO.File]::ReadAllText("$work\$stage.err") -notmatch 'auto-detected language: (\w+)') { throw 'ตรวจไม่ได้ว่าพูดภาษาอะไร ลองเลือกภาษาเอง' }
        $language = $Matches[1]
    }
    @{ Language = $language; Cues = @(Read-Cues "$work\$stage.srt") }
}

# ถอดเสียงเป็นข้อความ สองรอบ: ช่วงที่มีคนพูดก่อน แล้วฟังทั้งเรื่องเก็บบรรทัดที่รอบแรกไม่ได้ยิน
function Get-SpokenText($file, $audio, $language) {
    Write-Status 'stage.json' @{ stage = 'audio' }
    Export-Audio $file $audio "$work\audio.wav"
    $length = [double]((Get-Item "$work\audio.wav").Length - 44) / $bytesPerSecond

    Write-Status 'stage.json' @{ stage = 'speech' }
    $regions = Get-SpeechRegions "$work\audio.wav"
    $cues = @()
    if ($regions.Count) {
        Write-SpeechOnly "$work\audio.wav" $regions "$work\speech.wav"
        $last = $regions[$regions.Count - 1]
        $heard = Invoke-Whisper "$work\speech.wav" $language 'text' ($last.At + $last.End - $last.Start)
        $language = $heard.Language
        if ($heard.Cues) { $cues = @(Restore-Times $heard.Cues $regions) }
    }
    $whole = Invoke-Whisper "$work\audio.wav" $language 'rest' $length
    Remove-Item -LiteralPath "$work\audio.wav"
    $cues = @($cues) + @(Select-Missed $cues $whole.Cues $length)
    if (-not $cues) { throw 'ไม่พบเสียงพูดในวิดีโอนี้' }
    @{ Language = $whole.Language; Cues = @(Repair-Cues $cues) }
}

function Get-SrtPath($folder, $name, $spoken, $existing, $also) {
    # รหัสภาษาต้องอยู่ติด .srt เสมอ เพราะโปรเจ็กต์แปลซับอ่านภาษาจากตรงนั้น
    $out = Get-FreeName $folder $name ".$spoken.srt" $also
    if ($out -eq (Join-Path $folder "$name.$spoken.srt")) { return $out }
    # ชื่อซ้ำ: ใส่ .ai ให้ซับที่ถอดจากเสียง จะได้รู้ว่าไฟล์ไหนโปรแกรมทำ
    Get-FreeName $folder $(if ($existing) { "$name.embedded" } else { "$name.ai" }) ".$spoken.srt" $also
}

function New-Subtitle($file) {
    $media = Read-Media $file.FullName
    if (-not $media) { throw 'อ่านไฟล์ไม่ได้' }
    if (-not $media.Tracks) { throw 'วิดีโอนี้ไม่มีเสียง' }
    if ($Track -lt 1 -or $Track -gt $media.Tracks.Count) { throw "ไม่มีแทร็กเสียงที่ $Track (มี $($media.Tracks.Count))" }

    $face = if ($Font) { Resolve-Font $Font }  # ชื่อผิดต้องรู้ก่อนถอดเสียง
    if ($Font -and -not $face) { throw "ไม่มีฟอนต์ '$Font' ในเครื่องนี้" }

    $index = if ($UseExisting) { Find-SpokenSubtitle $media $Track $Language }
    $existing = $null -ne $index
    $folder = if ($OutDir) { (Get-Item -LiteralPath $OutDir).FullName.TrimEnd('.').TrimEnd('\') + '\' } else { $file.DirectoryName }
    if ($Embed -and -not $existing) { Assert-FreeSpace $folder $file }  # รู้ก่อนถอดเสียงนานหลายนาที
    $found = if ($existing) { Get-ExistingText $file $media $index } else { Get-SpokenText $file $media.Tracks[$Track - 1] $Language }
    $spoken = $found.Language; $cues = $found.Cues

    $out = Get-SrtPath $folder $file.BaseName $spoken $existing $(if ($face) { '.ass' })
    $number = 0
    $text = foreach ($c in $cues) { $number++; "$number`r`n$(Format-Stamp $c.Start) --> $(Format-Stamp $c.End)`r`n$($c.Text)`r`n" }
    # BOM ช่วยให้โปรแกรมเล่นรุ่นเก่ารู้ว่าเป็น UTF-8 ไม่งั้นภาษาไทยเพี้ยน
    [IO.File]::WriteAllText($out, ($text -join "`r`n"), (New-Object Text.UTF8Encoding $true))
    $result = @{ out = $out; srt = $out; message = "เสร็จ: ภาษา$(Get-LanguageName $spoken) $($cues.Count) บรรทัด" }
    $sub = $out
    if ($face) {
        $sub = [IO.Path]::ChangeExtension($out, '.ass')
        Write-Ass $cues $sub $face.Name $media.Aspect
        $result.message += " มี .ass ฟอนต์ $($face.Name)"
    }
    if ($existing) { $result.message += ' (ซับที่มากับไฟล์)' }
    elseif ($Embed) {
        try {
            $result.out = Add-Subtitle $file $media $sub $spoken $folder $face.File
            $result.message += ' ใส่ในวิดีโอแล้ว'
            if ($face -and -not $face.File) { $result.message += ' (หาไฟล์ฟอนต์ไม่เจอ จึงไม่ได้แนบไปกับวิดีโอ)' }
        }
        catch { $result.message = "ได้ไฟล์ซับแล้ว แต่ใส่ในวิดีโอไม่สำเร็จ: $($_.Exception.Message)" }
    }
    $result
}

$work = if ($StatusDir) { $StatusDir } else { (New-Item -ItemType Directory (Join-Path $env:TEMP ('subtitle-' + [guid]::NewGuid().ToString('N')))).FullName }
$failed = $false
$clock = [Diagnostics.Stopwatch]::StartNew()
try {
    if ($missingTools) { throw "ไม่พบ: $($missingTools -join ', ') ใน $HOME\Tools" }
    $file = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    if (-not $file) { throw "ไม่พบไฟล์: $Path" }
    $result = New-Subtitle $file
}
catch { $result = @{ message = $_.Exception.Message }; $failed = $true }
finally { if (-not $StatusDir) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue } }
Write-Host ('{0}  [{1:hh\:mm\:ss}]' -f $result.message, $clock.Elapsed)
if ($StatusDir) { Write-Status 'result.json' $result }
exit [int]$failed
