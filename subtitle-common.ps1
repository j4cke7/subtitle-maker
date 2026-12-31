# ส่วนที่ make-subtitle.ps1 และ subtitle-gui.ps1 ใช้ร่วมกัน
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false

$videoTypes = '.mkv', '.mp4', '.m4v', '.mov', '.avi', '.ts', '.m2ts', '.wmv', '.webm', '.mpg', '.mpeg', '.flv'

function Find-Newest($pattern) { (Get-ChildItem $pattern -ErrorAction SilentlyContinue | Sort-Object FullName | Select-Object -Last 1).FullName }
function Find-Ffmpeg($name) {
    $cmd = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { $cmd.Source } else { Find-Newest "$HOME\Tools\ffmpeg*\bin\$name.exe" }
}
$tools = [ordered]@{
    ffmpeg  = Find-Ffmpeg ffmpeg
    ffprobe = Find-Ffmpeg ffprobe
    whisper = Find-Newest "$HOME\Tools\whisper.cpp-cuda\*\Release\whisper-cli.exe"
    vad     = Find-Newest "$HOME\Tools\whisper.cpp-cuda\*\Release\whisper-vad-speech-segments.exe"
    model   = Find-Newest "$HOME\Tools\whisper-models\ggml-large-v3.bin"
    vadModel = Find-Newest "$HOME\Tools\whisper-models\ggml-silero-*.bin"
}
$missingTools = @($tools.Keys | Where-Object { -not $tools[$_] })

# Code คือรหัสที่ whisper ใช้และใส่ในชื่อไฟล์ Tags คือรหัสที่เจอในไฟล์วิดีโอ
$languages = @(
    [pscustomobject]@{ Code = 'th'; Name = 'ไทย'; Tags = 'tha', 'th' }
    [pscustomobject]@{ Code = 'en'; Name = 'อังกฤษ'; Tags = 'eng', 'en' }
    [pscustomobject]@{ Code = 'ja'; Name = 'ญี่ปุ่น'; Tags = 'jpn', 'ja' }
    [pscustomobject]@{ Code = 'ko'; Name = 'เกาหลี'; Tags = 'kor', 'ko' }
    [pscustomobject]@{ Code = 'zh'; Name = 'จีน'; Tags = 'chi', 'zho', 'zh' }
    [pscustomobject]@{ Code = 'yue'; Name = 'จีนกวางตุ้ง'; Tags = , 'yue' }
    [pscustomobject]@{ Code = 'fr'; Name = 'ฝรั่งเศส'; Tags = 'fre', 'fra', 'fr' }
    [pscustomobject]@{ Code = 'de'; Name = 'เยอรมัน'; Tags = 'ger', 'deu', 'de' }
    [pscustomobject]@{ Code = 'es'; Name = 'สเปน'; Tags = 'spa', 'es' }
    [pscustomobject]@{ Code = 'it'; Name = 'อิตาลี'; Tags = 'ita', 'it' }
    [pscustomobject]@{ Code = 'ru'; Name = 'รัสเซีย'; Tags = 'rus', 'ru' }
    [pscustomobject]@{ Code = 'hi'; Name = 'ฮินดี'; Tags = 'hin', 'hi' }
    [pscustomobject]@{ Code = 'vi'; Name = 'เวียดนาม'; Tags = 'vie', 'vi' }
    [pscustomobject]@{ Code = 'id'; Name = 'อินโดนีเซีย'; Tags = 'ind', 'id' }
    [pscustomobject]@{ Code = 'ms'; Name = 'มาเลย์'; Tags = 'may', 'msa', 'ms' }
    [pscustomobject]@{ Code = 'pt'; Name = 'โปรตุเกส'; Tags = 'por', 'pt' }
    [pscustomobject]@{ Code = 'nl'; Name = 'ดัตช์'; Tags = 'dut', 'nld', 'nl' }
    [pscustomobject]@{ Code = 'sv'; Name = 'สวีเดน'; Tags = 'swe', 'sv' }
    [pscustomobject]@{ Code = 'pl'; Name = 'โปแลนด์'; Tags = 'pol', 'pl' }
    [pscustomobject]@{ Code = 'tr'; Name = 'ตุรกี'; Tags = 'tur', 'tr' }
    [pscustomobject]@{ Code = 'ar'; Name = 'อาหรับ'; Tags = 'ara', 'ar' }
)
# รับได้ทั้งรหัสของ whisper และรหัสในไฟล์วิดีโอ ภาษานอกตารางใช้รหัสนั้นเป็นชื่อ ไม่ระบุคืน $null
function Get-Language($code) {
    if (-not $code -or $code -eq 'und') { return $null }
    $known = $languages | Where-Object { $_.Tags -contains $code } | Select-Object -First 1
    if ($known) { $known } else { [pscustomobject]@{ Code = $code; Name = $code; Tags = , $code } }
}
function Get-LanguageName($code) { $l = Get-Language $code; if ($l) { $l.Name } else { 'ไม่ระบุภาษา' } }

# ไม่นับวิดีโอที่โปรแกรมนี้สร้าง
function Get-FolderVideos($folder) { Get-ChildItem -LiteralPath $folder -File | Where-Object { $videoTypes -contains $_.Extension -and $_.Name -notmatch '\.sub(\.\d+)?(\.partial)?\.mkv$' } }

# ความยาวและแทร็กในไฟล์ หรือ $null ถ้าอ่านไม่ได้
function Read-Media($file) {
    $json = & $tools.ffprobe -v quiet -show_streams -show_format -of json $file
    if ($LASTEXITCODE -ne 0) { return $null }
    $media = ($json -join "`n") | ConvertFrom-Json
    $number = 0
    $tracks = @($media.streams | Where-Object { $_.codec_type -eq 'audio' } | ForEach-Object {
            $number++
            [pscustomobject]@{ Number = $number; Language = $_.tags.language; Title = $_.tags.title; Channels = $_.channels; Layout = $_.channel_layout; Default = $_.disposition.default -eq 1 }
        })
    [pscustomobject]@{
        Seconds        = [double]$media.format.duration
        Tracks         = $tracks
        Pictures       = @($media.streams | Where-Object { $_.codec_type -eq 'video' -and $_.disposition.attached_pic -ne 1 }).Count
        Subtitles      = @($media.streams | Where-Object { $_.codec_type -eq 'subtitle' } | ForEach-Object {
                [pscustomobject]@{ Codec = $_.codec_name; Language = $_.tags.language; Title = $_.tags.title; Forced = $_.disposition.forced -eq 1 }
            })
    }
}

# ลำดับของซับข้อความในไฟล์ที่เป็นภาษาเดียวกับเสียง หรือ $null ถ้าไม่มี
function Find-SpokenSubtitle($media, $track, $language) {
    $spoken = Get-Language $(if ($language -eq 'auto') { $media.Tracks[$track - 1].Language } else { $language })
    if (-not $spoken) { return $null }
    for ($i = 0; $i -lt $media.Subtitles.Count; $i++) {
        $s = $media.Subtitles[$i]
        # ซับ forced มีแค่ป้ายหรือคำต่างประเทศ ส่วนซับจากโปรแกรมนี้ก็ถอดจากเสียงเหมือนกัน
        if ($s.Codec -in 'subrip', 'ass', 'ssa', 'mov_text', 'webvtt', 'text' -and $spoken.Tags -contains $s.Language -and
            -not $s.Forced -and $s.Title -notmatch 'forced|signs|Subtitle Maker') { return $i }
    }
}
