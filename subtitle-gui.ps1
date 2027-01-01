# หน้าต่างโปรแกรมของ make-subtitle.ps1 เปิดด้วย Subtitle-Maker.bat
param([switch]$NoShow)
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace Native -Name Win -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);
'@
[void][Native.Win]::SetProcessDPIAware()
[Windows.Forms.Application]::EnableVisualStyles()
. (Join-Path $PSScriptRoot 'subtitle-common.ps1')
. (Join-Path $PSScriptRoot 'theme.ps1')
. (Join-Path $PSScriptRoot 'reader.ps1')
$engine = Join-Path $PSScriptRoot 'make-subtitle.ps1'
$settings = Join-Path $PSScriptRoot 'settings.json'  # จำฟอนต์ที่เลือกไว้
$stages = @{
    audio    = @{ Row = 'ดึงเสียง'; Line = 'ขั้นที่ 1: ดึงเสียงออกจากวิดีโอ' }
    speech   = @{ Row = 'หาช่วงที่พูด'; Line = 'ขั้นที่ 2: หาช่วงที่มีคนพูด' }
    text     = @{ Row = 'ถอดเสียง'; Line = 'ขั้นที่ 3: ถอดเสียงเป็นข้อความ' }
    rest     = @{ Row = 'ฟังอีกรอบ'; Line = 'ขั้นที่ 4: ฟังทั้งเรื่องอีกรอบ เก็บบรรทัดที่ตกหล่น' }
    existing = @{ Row = 'ดึงซับที่มี'; Line = 'ดึงซับที่มากับไฟล์' }
    embed    = @{ Row = 'ใส่ซับเข้าวิดีโอ'; Line = 'ขั้นที่ 5: ใส่ซับเข้าไฟล์วิดีโอ' }
}
$ui = @{ File = $null; Loading = $false; Waiting = $false }  # File = ไฟล์ที่ช่องเลือกเสียงกำลังแสดง Waiting = รอวาดหลังเลือกแถว
$job = @{ Queue = New-Object System.Collections.Queue; Rows = @(); Row = $null; Process = $null; Dir = $null; Clock = $null; Total = $null; Spent = $null; Heard = 0; Took = 0; Stop = $false; UseExisting = $false; From = 0; Stage = $null }

function Show-Error($text) { [void][Windows.Forms.MessageBox]::Show($form, $text, 'Subtitle Maker', 'OK', 'Warning') }
function Confirm-User($text) { [Windows.Forms.MessageBox]::Show($form, $text, 'Subtitle Maker', 'YesNo', 'Question') -eq 'Yes' }

function Read-Choice($text) { [Windows.Forms.MessageBox]::Show($form, $text, 'Subtitle Maker', 'YesNoCancel', 'Question') }

# ---------- หน้าจอ ----------
$form = New-Object Windows.Forms.Form
$form.SuspendLayout()
$form.AutoScaleDimensions = New-Object Drawing.SizeF 96, 96
$form.AutoScaleMode = 'Dpi'
$form.Text = 'Subtitle Maker'
$form.Font = New-Object Drawing.Font 'Segoe UI', 10
$form.ClientSize = New-Object Drawing.Size 860, 674
$form.MinimumSize = New-Object Drawing.Size 876, 674
$form.StartPosition = 'CenterScreen'
$form.AllowDrop = $true

function Add-Control($type, $text, $x, $y, $w, $h, $anchor = 'Top,Left') {
    $c = New-Object "Windows.Forms.$type"
    $c.Text = $text; $c.SetBounds($x, $y, $w, $h); $c.Anchor = $anchor
    $form.Controls.Add($c); $c
}
$addButton = Add-Control Button 'เพิ่มไฟล์...' 16 14 120 34
$removeButton = Add-Control Button 'เอาออก' 144 14 100 34
[void](Add-Control Label 'หรือลากไฟล์/โฟลเดอร์มาวางที่นี่ได้เลย' 258 21 400 24)
$countLabel = Add-Control Label '' 664 21 180 24 'Top,Right'
$countLabel.TextAlign = 'TopRight'

$list = Add-Control ListView '' 16 58 828 132 'Top,Bottom,Left,Right'
$list.View = 'Details'; $list.FullRowSelect = $true; $list.HideSelection = $false; $list.ShowItemToolTips = $true
foreach ($col in @('ไฟล์', 298), @('ความยาว', 80), @('เสียงที่จะถอด', 130), @('สถานะ', 255), @('ที่', 40)) { [void]$list.Columns.Add($col[0], $col[1]) }
# เลขแถวเก็บเป็นช่องสุดท้ายแต่แสดงหน้าสุด ชื่อไฟล์จึงยังเป็นข้อความหลักของแถว
$list.Columns[4].DisplayIndex = 0; $list.Columns[4].TextAlign = 'Right'

[void](Add-Control Label 'เสียงที่จะถอด' 16 205 110 24 'Bottom,Left')
$trackBox = Add-Control ComboBox '' 130 202 330 28 'Bottom,Left'
$trackBox.DropDownStyle = 'DropDownList'
$trackHint = Add-Control Label '' 470 205 374 24 'Bottom,Left,Right'
[void](Add-Control Label 'ภาษาที่พูด' 16 241 110 24 'Bottom,Left')
$languageBox = Add-Control ComboBox '' 130 238 330 28 'Bottom,Left'
$languageBox.DropDownStyle = 'DropDownList'
[void]$languageBox.Items.Add('ให้โปรแกรมฟังเอง (แนะนำ)')
[void]$languageBox.Items.AddRange(@($languages.Name))
$languageBox.SelectedIndex = 0
[void](Add-Control Label 'เลือกเองเมื่อโปรแกรมฟังแล้วเดาภาษาผิด' 470 241 374 24 'Bottom,Left,Right')
[void](Add-Control Label 'เก็บซับไว้ที่' 16 277 110 24 'Bottom,Left')
$outBox = Add-Control TextBox '' 130 274 570 28 'Bottom,Left,Right'
$outBox.ReadOnly = $true; $outBox.Text = 'ข้างไฟล์วิดีโอ'
$outButton = Add-Control Button 'เปลี่ยน...' 708 272 136 32 'Bottom,Right'

[void](Add-Control Label 'ฟอนต์ซับ' 16 313 110 24 'Bottom,Left')
$fontBox = Add-Control ComboBox '' 130 310 330 28 'Bottom,Left'
$fontBox.DropDownStyle = 'DropDownList'
# พิมพ์ชื่อต่อกันได้ ช่องจะกระโดดไปหาชื่อนั้น
$fontBox.AutoCompleteSource = 'ListItems'; $fontBox.AutoCompleteMode = 'Append'
[void]$fontBox.Items.Add('ตามโปรแกรมเล่นหนัง (ไม่กำหนด)')
[void]$fontBox.Items.AddRange(@(Get-FontNames))
$fontBox.SelectedIndex = 0
$sample = Add-Control Label '' 470 309 226 30 'Bottom,Left'
$sample.TextAlign = 'MiddleLeft'; $sample.UseMnemonic = $false; $sample.AutoEllipsis = $true
$fontHint = Add-Control Label '' 702 313 142 24 'Bottom,Left,Right'

$embedBox = Add-Control CheckBox 'ใส่ซับเข้าไฟล์วิดีโอด้วย (ได้วิดีโอใหม่ .sub.mkv อีกไฟล์ ขนาดพอๆ กับต้นฉบับ คุณภาพเท่าเดิม)' 130 344 714 28 'Bottom,Left,Right'
$note = Add-Control Label "ซับจะเป็นภาษาเดียวกับที่พูดในวิดีโอ ไม่ใช่คำแปล ไฟล์วิดีโอไม่ถูกแก้ไข ได้ไฟล์ .srt แยกออกมา`nช่วงที่มีเพลง เสียงเบา หรือพูดซ้อนกันอาจผิดหรือขาดบ้าง ลองเปิดดูคู่กับหนังก่อนใช้จริง" 16 384 828 52 'Bottom,Left,Right'
$note.Padding = New-Object Windows.Forms.Padding 8, 5, 8, 4

[void](Add-Control Label 'ข้อความที่ถอดได้' 16 446 200 22 'Bottom,Left')
$preview = Add-Control TextBox '' 16 470 828 92 'Bottom,Left,Right'
$preview.Multiline = $true; $preview.ReadOnly = $true; $preview.ScrollBars = 'Vertical'
$bar = Add-Control ProgressBar '' 16 572 828 16 'Bottom,Left,Right'
$bar.Maximum = 1000
$status = Add-Control Label 'พร้อมใช้งาน' 16 594 828 22 'Bottom,Left,Right'
$status.AutoEllipsis = $true; $status.UseMnemonic = $false

$openButton = Add-Control Button 'เปิดดูผลลัพธ์' 16 622 140 40 'Bottom,Left'
$openButton.Enabled = $false
$stopButton = Add-Control Button 'หยุด' 578 622 110 40 'Bottom,Right'
$stopButton.Enabled = $false
$startButton = Add-Control Button 'เริ่มสร้างซับ' 696 622 148 40 'Bottom,Right'
$startButton.Font = New-Object Drawing.Font 'Segoe UI', 10, ([Drawing.FontStyle]::Bold)

$tips = New-Object Windows.Forms.ToolTip
$tips.AutoPopDelay = 20000
$tips.SetToolTip($trackBox, 'หนังบางเรื่องมีหลายเสียง เช่น ไทยกับอังกฤษ ซับจะเป็นภาษาของเสียงที่เลือก')
$tips.SetToolTip($fontBox, 'เลือกแล้วได้ไฟล์ .ass ที่ระบุฟอนต์เพิ่มจาก .srt และถ้าใส่ซับเข้าวิดีโอจะแนบฟอนต์ไปด้วย')
$tips.SetToolTip($embedBox, 'ไฟล์เดียวมีซับติดไปด้วย ย้ายหรือก๊อปสะดวก ต้นฉบับยังอยู่ ดูไฟล์ใหม่ให้พอใจก่อนแล้วค่อยลบเอง')
$tips.SetToolTip($openButton, 'เปิดโฟลเดอร์ที่เก็บผลของไฟล์ที่เลือก')
$tips.SetToolTip($startButton, 'สร้างซับให้ทุกไฟล์ที่ยังไม่เสร็จในรายการ ทีละไฟล์ (Ctrl+Enter)')
$tips.SetToolTip($stopButton, 'หยุดไฟล์ที่กำลังทำและที่รอคิว ไฟล์ที่เสร็จแล้วยังอยู่ (Esc)')
$tips.SetToolTip($addButton, 'เพิ่มไฟล์วิดีโอ (Ctrl+O)')
$tips.SetToolTip($removeButton, 'เอาไฟล์ที่เลือกออกจากรายการ (ไม่ได้ลบไฟล์จริง) (Delete) เลือกทั้งหมดด้วย Ctrl+A')

# ---------- รายการไฟล์และแทร็กเสียง ----------
function Get-ShownRow {
    if ($list.SelectedItems.Count) { $list.SelectedItems[0] }
    elseif ($job.Row -and $job.Row.ListView) { $job.Row }
    else { $list.Items | Where-Object { $_.Tag.Ready } | Select-Object -First 1 }
}
function Get-TrackText($t) {
    $text = "$($t.Number). $(Get-LanguageName $t.Language)  $($t.Channels) ช่อง"
    if ($t.Title) { $text += "  - $($t.Title)" }
    $text
}
function Update-View {
    $row = Get-ShownRow
    $ui.File = if ($row -and $row.Tag.Ready) { $row.Tag }
    $ui.Loading = $true
    $trackBox.Items.Clear()
    $count = 0
    if ($ui.File) {
        $count = $ui.File.Media.Tracks.Count
        foreach ($t in $ui.File.Media.Tracks) { [void]$trackBox.Items.Add((Get-TrackText $t)) }
        $trackBox.SelectedIndex = $ui.File.Track - 1
    }
    $trackHint.Text = if ($count -gt 1) { "ไฟล์นี้มี $count เสียง เลือกเสียงที่อยากได้ซับ" } elseif ($count) { 'ไฟล์นี้มีเสียงเดียว' } else { '' }
    $ui.Loading = $false
    Update-FontHint
    $openButton.Enabled = [bool]($ui.File -and $ui.File.Out)
    # ระหว่างทำงาน ช่องข้อความแสดงของไฟล์ที่กำลังทำ
    if (-not $stopButton.Enabled) {
        $preview.Text = if ($row.Tag.Srt -and (Test-Path -LiteralPath $row.Tag.Srt)) { [IO.File]::ReadAllText($row.Tag.Srt) } else { '' }
    }
}
function Get-ChosenFont { if ($fontBox.SelectedIndex -gt 0) { [string]$fontBox.SelectedItem } }
# เตือนเมื่อฟอนต์ไม่มีตัวไทย และภาษาที่พูดเป็นไทยหรือยังไม่รู้
function Update-FontHint {
    $name = Get-ChosenFont
    $code = Get-ChosenLanguage
    if ($code -eq 'auto') { $code = if ($ui.File) { $ui.File.Media.Tracks[$ui.File.Track - 1].Language } }
    $spoken = Get-Language $code
    $noThai = $name -and (-not $spoken -or $spoken.Code -eq 'th') -and (Resolve-Font $name).Thai -eq $false
    $fontHint.Text = if ($noThai) { 'ฟอนต์นี้ไม่มีตัวไทย' } else { '' }
}
function Update-Sample {
    $name = Get-ChosenFont
    $sample.Text = if ($name) { 'ตัวอย่างซับ Subtitle 123' } else { '' }
    $sample.Font = $form.Font
    # บางฟอนต์ไม่มีตัวธรรมดาให้วาดตัวอย่าง ใช้ฟอนต์ของหน้าต่างแทน
    if ($name) { try { $sample.Font = New-Object Drawing.Font $name, 12 } catch {} }
}
function Get-ChosenLanguage { if ($languageBox.SelectedIndex -gt 0) { $languages[$languageBox.SelectedIndex - 1].Code } else { 'auto' } }
function Test-HasSubtitle($row) { $null -ne (Find-SpokenSubtitle $row.Tag.Media $row.Tag.Track (Get-ChosenLanguage)) }
function Get-IdleText($row) { if (Test-HasSubtitle $row) { 'รอ (มีซับภาษาที่พูดอยู่แล้ว)' } else { 'รอ' } }
function Update-Numbers {
    foreach ($row in $list.Items) { $row.SubItems[4].Text = "$($row.Index + 1)" }
    $countLabel.Text = "รวม $($list.Items.Count) ไฟล์"
}
# ใส่ชื่อไฟล์ลงรายการทันที ข้อมูลในไฟล์อ่านอยู่เบื้องหลัง หน้าต่างจึงไม่ค้าง
function Add-Files($paths) {
    $files = foreach ($p in $paths) {
        $item = Get-Item -LiteralPath $p -ErrorAction SilentlyContinue
        if ($item.PSIsContainer) { Get-FolderVideos $item.FullName } elseif ($item -and $videoTypes -contains $item.Extension) { $item }
    }
    $known = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($row in $list.Items) { [void]$known.Add($row.Tag.Path) }
    $list.BeginUpdate()
    foreach ($file in $files) {
        if (-not $known.Add($file.FullName)) { continue }
        $row = New-Object Windows.Forms.ListViewItem (, [string[]]($file.Name, '', '', '', ''))
        $row.ToolTipText = $file.FullName
        # Media = $null จนกว่าจะอ่านเสร็จ Ready = อ่านแล้วและมีเสียงให้ถอด
        $row.Tag = @{ Path = $file.FullName; Media = $null; Ready = $false; Track = $null; Done = $false; State = 'Idle'; Out = $null; Srt = $null }
        [void]$list.Items.Add($row)
        Set-Row $row 'Wait' 'กำลังอ่าน'
        Start-Read $row $readMedia @((Join-Path $PSScriptRoot 'subtitle-common.ps1'), $file.FullName)
    }
    $list.EndUpdate()
    Update-Numbers
    Update-Reading
}
$readMedia = {
    param($common, $path)
    if (-not (Get-Command Read-Media -ErrorAction Ignore)) { . $common }  # ที่เดิมถูกใช้ซ้ำ โหลดครั้งแรกครั้งเดียวพอ
    Read-Media $path
}
function Complete-Read($row, $media) {
    $f = $row.Tag
    $f.Media = $media
    $f.Ready = $media -and $media.Tracks.Count -gt 0
    $track = $media.Tracks | Sort-Object { -not $_.Default }, Number | Select-Object -First 1
    $f.Track = $track.Number
    $row.SubItems[1].Text = if ($media) { Format-Time $media.Seconds } else { '-' }
    $row.SubItems[2].Text = if ($f.Ready) { Get-LanguageName $track.Language } else { '-' }
    if ($f.Ready) { Set-Row $row 'Idle' (Get-IdleText $row) } else { Set-Row $row 'Fail' $(if ($media) { 'ไม่มีเสียง' } else { 'อ่านไฟล์ไม่ได้' }) }
}
# รับไฟล์ที่อ่านเสร็จแล้ว และบอกว่าเหลืออีกเท่าไหร่
function Update-Reading {
    foreach ($read in @(Receive-Reads)) { Complete-Read $read.Row $read.Got }
    $readTimer.Enabled = $reading.Jobs.Count -gt 0
    $status.Text = Get-ReadingText
    # เริ่มก่อนอ่านครบ ไฟล์ที่ยังอ่านไม่เสร็จจะถูกข้าม
    $startButton.Enabled = -not $readTimer.Enabled
    # ไฟล์ที่แสดงยังเป็นไฟล์เดิม ไม่เติมช่องเลือกเสียงใหม่ รายการที่กางอยู่จะได้ไม่หุบ
    if (-not $ui.File -or (Get-ShownRow).Tag -ne $ui.File) { Update-View }
}
$readTimer = New-Object Windows.Forms.Timer
$readTimer.Interval = 60
$readTimer.Add_Tick({ Update-Reading })

# ---------- ทำงาน ----------
function Set-Row($row, $state, $text) {
    if ($row.Tag.State -eq $state -and $row.SubItems[3].Text -eq $text) { return }  # ลงค่าเดิมซ้ำทำให้แถวกะพริบ
    $row.Tag.State = $state; $row.SubItems[3].Text = $text
    Update-RowColor $row
}
function Update-RowColor($row) {
    $row.UseItemStyleForSubItems = $false
    foreach ($n in 0, 1, 2, 4) { $row.SubItems[$n].ForeColor = $list.ForeColor }
    $row.SubItems[3].ForeColor = Get-StateColor $row.Tag.State
}
function Update-Queue {
    $n = 0
    foreach ($row in $job.Queue) { $n++; Set-Row $row 'Wait' "รอคิวที่ $n" }
}
function Get-Place { "ไฟล์ $([array]::IndexOf($job.Rows, $job.Row) + 1) จาก $($job.Rows.Count)" }
function Format-Time($seconds) { [TimeSpan]::FromSeconds([int]$seconds).ToString() }
function Get-Summary {
    $done = @($job.Rows | Where-Object { $_.Tag.State -eq 'Done' }).Count
    $failed = @($job.Rows | Where-Object { $_.Tag.State -eq 'Fail' }).Count
    $text = $(if ($job.Stop) { 'หยุดแล้ว' } else { 'เสร็จแล้ว' }) + " $done จาก $($job.Rows.Count) ไฟล์"
    if ($failed) { $text += "  ไม่สำเร็จ $failed ไฟล์ (แถวสีแดง ชี้เมาส์เพื่อดูสาเหตุ)" }
    $text + "  ใช้เวลา $(Format-Time $job.Total.Elapsed.TotalSeconds)"
}
# ไฟล์ที่ดึงซับเดิมใช้เวลาแค่ครู่เดียว จึงไม่นับ
function Test-Heard($row) { -not ($job.UseExisting -and (Test-HasSubtitle $row)) }
# เวลาที่เหลือทั้งคิว คิดจากความเร็วของไฟล์ที่ถอดเสียงเสร็จแล้ว ไฟล์แรกจึงยังบอกไม่ได้
function Get-TotalLeft([double]$stageLeft) {
    if (-not $job.Heard -or $job.Rows.Count -lt 2) { return '' }
    $rate = $job.Took / $job.Heard
    $left = 0
    if (Test-Heard $job.Row) { $left = [math]::Max($stageLeft, $rate * $job.Row.Tag.Media.Seconds - $job.Spent.Elapsed.TotalSeconds) }
    foreach ($row in $job.Queue) { if (Test-Heard $row) { $left += $rate * $row.Tag.Media.Seconds } }
    if ($left -ge 1) { "  ทั้งหมดราว $(Format-Time $left)" }
}
function Set-Busy($busy) {
    foreach ($c in $addButton, $removeButton, $trackBox, $languageBox, $fontBox, $embedBox, $outButton, $startButton) { $c.Enabled = -not $busy }
    $stopButton.Enabled = $busy
    # กันเครื่องหลับระหว่างทำงาน
    [void][Native.Win]::SetThreadExecutionState($(if ($busy) { [uint32]'0x80000001' } else { [uint32]'0x80000000' }))
}
# เปลี่ยนตัวเลือกแล้วกดเริ่มใหม่ = อยากทำซ้ำ
function Reset-Done($rows) {
    foreach ($row in $rows) { if ($row.Tag.Ready) { $row.Tag.Done = $false; Set-Row $row 'Idle' (Get-IdleText $row); $row.ToolTipText = $row.Tag.Path } }
}
function Start-Queue {
    $rows = @($list.Items | Where-Object { $_.Tag.Ready -and -not $_.Tag.Done })
    if (-not $rows) {
        Show-Error $(if ($list.Items | Where-Object { $_.Tag.Done }) { 'ทุกไฟล์ในรายการเสร็จแล้ว ถ้าอยากทำใหม่ให้เปลี่ยนเสียงหรือภาษาก่อน' } else { 'ยังไม่มีไฟล์ให้สร้างซับ' })
        return
    }
    $job.UseExisting = $false
    $have = @($rows | Where-Object { Test-HasSubtitle $_ })
    if ($have) {
        $names = @($have | Select-Object -First 8 | ForEach-Object { "- $($_.Text)" }) -join "`n"
        if ($have.Count -gt 8) { $names += "`nและอีก $($have.Count - 8) ไฟล์" }
        $video = if ($embedBox.Checked) { ' (ไม่สร้างวิดีโอใหม่ เพราะซับอยู่ในไฟล์อยู่แล้ว)' }
        $answer = Read-Choice "ไฟล์เหล่านี้มีซับภาษาที่พูดอยู่แล้ว`n$names`n`nใช้ซับนั้นไหม? มักแม่นกว่าและเร็วกว่าถอดจากเสียง`n`nใช่ = ดึงซับที่มีออกมาเป็นไฟล์ .srt$video`nไม่ใช่ = ถอดจากเสียงใหม่"
        if ($answer -eq 'Cancel') { return }
        $job.UseExisting = $answer -eq 'Yes'
    }
    $job.Queue.Clear(); $job.Stop = $false; $job.Rows = $rows; $job.Heard = 0; $job.Took = 0
    $job.Total = [Diagnostics.Stopwatch]::StartNew()
    foreach ($row in $rows) { $job.Queue.Enqueue($row) }
    Set-Busy $true
    Start-Next
}
function Start-Next {
    if ($job.Queue.Count -eq 0) {
        Set-Busy $false; $timer.Stop()
        $status.Text = Get-Summary; $form.Text = 'Subtitle Maker'
        Update-View
        return
    }
    $row = $job.Row = $job.Queue.Dequeue()
    $job.Dir = (New-Item -ItemType Directory (Join-Path $env:TEMP ('subtitle-' + [guid]::NewGuid().ToString('N')))).FullName
    $line = "-NoProfile -ExecutionPolicy Bypass -File `"$engine`" `"$($row.Tag.Path)`" -Track $($row.Tag.Track) -StatusDir `"$($job.Dir)`""
    $line += " -Language $(Get-ChosenLanguage)"
    if ($job.UseExisting) { $line += ' -UseExisting' }
    if ($outBox.Tag) { $line += " -OutDir `"$($outBox.Tag.TrimEnd('\'))\.`"" }
    if ($embedBox.Checked) { $line += ' -Embed' }
    if (Get-ChosenFont) { $line += " -Font `"$(Get-ChosenFont)`"" }
    $job.Clock = $null; $job.Stage = $null; $job.Spent = [Diagnostics.Stopwatch]::StartNew()
    $job.Process = Start-Process powershell -ArgumentList $line -WindowStyle Hidden -PassThru -RedirectStandardOutput "$($job.Dir)\log.txt" -RedirectStandardError "$($job.Dir)\error.txt"
    [void]$job.Process.Handle  # ไม่งั้นอ่าน ExitCode ไม่ได้
    Set-Row $row 'Run' 'กำลังเตรียม'; $row.EnsureVisible(); Update-Queue; $bar.Value = 0; $preview.Clear()
    $form.Text = "($(Get-Place)) Subtitle Maker"
    $status.Text = "$(Get-Place)  กำลังเตรียม  $($row.Text)"
    Update-View
    $timer.Start()
}
# $null เมื่อยังไม่มีไฟล์ หรืออีกฝั่งกำลังเขียนอยู่
function Read-Status($name) {
    try { Get-Content -LiteralPath (Join-Path $job.Dir $name) -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json } catch { $null }
}
function Update-Progress {
    $now = Read-Status 'stage.json'
    if (-not $now) { return }
    $stage = $stages[$now.stage]
    Set-Row $job.Row 'Run' $stage.Row
    $status.Text = "$(Get-Place)  $($stage.Line)$(Get-TotalLeft)  $($job.Row.Text)"
    # แต่ละขั้นมีแถบและเวลาที่เหลือของตัวเอง
    if ($now.stage -ne $job.Stage) { $job.Stage = $now.stage; $job.Clock = $null; $bar.Value = 0 }
    if ($now.stage -eq 'embed') {
        $made = Get-Item -LiteralPath $now.partial -ErrorAction SilentlyContinue
        if ($made) { $made.Refresh(); $bar.Value = [int](1000 * [math]::Min(1.0, $made.Length / $now.bytes)); Set-Row $job.Row 'Run' ('{0} {1:p0}' -f $stage.Row, ($bar.Value / 1000)) }
        return
    }
    if (-not $now.lines) { return }
    $lines = @(Get-Content -LiteralPath "$($job.Dir)\$($now.lines)" -Tail 40 -Encoding UTF8 -ErrorAction SilentlyContinue | Where-Object { $_ -match '^\[' })
    if (-not $lines) { return }
    # เริ่มจับเวลาหลังได้บรรทัดแรก เวลาโหลดโมเดลจะได้ไม่ทำให้เวลาที่เหลือเพี้ยน
    [void]($lines[-1] -match '--> (\d+):(\d+):([\d.]+)\]')
    $done = [int]$Matches[1] * 3600 + [int]$Matches[2] * 60 + [double]$Matches[3]
    if (-not $job.Clock) { $job.Clock = [Diagnostics.Stopwatch]::StartNew(); $job.From = $done }
    $part = [math]::Min(1.0, $done / $now.seconds)
    $bar.Value = [int]($part * 1000)
    $seconds = if ($done - $job.From -gt 60) { $job.Clock.Elapsed.TotalSeconds * ($now.seconds - $done) / ($done - $job.From) }
    $left = if ($null -ne $seconds) { "ขั้นนี้เหลือราว $(Format-Time $seconds)" } else { 'กำลังคำนวณเวลา' }
    Set-Row $job.Row 'Run' ('{0} {1:p0}' -f $stage.Row, $part)
    $status.Text = '{0}  {1}  {2:p0}  {3}{4}  {5}' -f (Get-Place), $stage.Line, $part, $left, (Get-TotalLeft $seconds), $job.Row.Text
    $text = ($lines | ForEach-Object { ($_ -replace '^\[[^\]]+\]\s*', '') }) -join "`r`n"
    if ($text -ne $preview.Text) { $preview.Text = $text; $preview.SelectionStart = $text.Length; $preview.ScrollToCaret() }
}
function Stop-Job {
    $job.Stop = $true
    foreach ($row in $job.Queue) { Set-Row $row 'Idle' (Get-IdleText $row) }
    $job.Queue.Clear()
    if ($job.Process -and -not $job.Process.HasExited) { & taskkill /T /F /PID $job.Process.Id *> $null; $job.Process.WaitForExit() }
}
# โปรแกรมที่เพิ่งถูกหยุดใช้เวลาครู่หนึ่งกว่าจะปล่อยไฟล์
function Remove-Leftover($path) {
    for ($n = 0; $n -lt 25 -and (Test-Path -LiteralPath $path); $n++) {
        Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $path) { Start-Sleep -Milliseconds 200 }
    }
}
function Complete-Row {
    $row = $job.Row
    $result = Read-Status 'result.json'
    if ($job.Process.ExitCode -eq 0 -and $result) {
        $state = 'Done'; $text = $result.message; $bar.Value = 1000; $row.Tag.Done = $true
        $row.Tag.Out = $result.out; $row.Tag.Srt = $result.srt
        if (Test-Heard $row) { $job.Heard += $row.Tag.Media.Seconds; $job.Took += $job.Spent.Elapsed.TotalSeconds }
        $row.ToolTipText = "$($row.Tag.Path)`n$text`n$($result.out)"
    }
    elseif ($job.Stop) {
        $state = 'Idle'; $text = 'หยุดแล้ว'; $bar.Value = 0
        $now = Read-Status 'stage.json'
        if ($now.stage -eq 'embed') { Remove-Leftover $now.partial; $text = 'หยุดแล้ว ได้เฉพาะไฟล์ซับ' }
    }
    else {
        $why = @(Get-Content -LiteralPath "$($job.Dir)\error.txt" -Encoding UTF8 -ErrorAction SilentlyContinue | Where-Object { $_.Trim() })
        $state = 'Fail'
        $text = 'ไม่สำเร็จ: ' + $(if ($result) { $result.message } elseif ($why) { $why[0] } else { 'ไม่ทราบสาเหตุ' })
        $row.ToolTipText = "$($row.Tag.Path)`n$text"
    }
    Set-Row $row $state $text
    Remove-Leftover $job.Dir
}

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 500
$timer.Add_Tick({
    if ($job.Process.HasExited) { $timer.Stop(); $job.Process.WaitForExit(); Complete-Row; Start-Next } else { Update-Progress }
})
# คีย์ลัด ช่องที่กำลังพิมพ์หรือเลือกข้อความอยู่ยังใช้ Delete และ Ctrl+A ของตัวเอง
$form.KeyPreview = $true
$form.Add_KeyDown({
    $typing = $form.ActiveControl -in $outBox, $preview, $fontBox
    $action = switch ("$($_.KeyData)") {
        'O, Control' { $addButton }
        'Return, Control' { $startButton }
        'Escape' { $stopButton }
        'Delete' { if (-not $typing -and $list.SelectedItems.Count) { $removeButton } }
        'A, Control' { if (-not $typing) { $list } }
    }
    # ปุ่มที่ปิดอยู่ปล่อยคีย์ผ่านไป เช่น Esc ยังปิดรายการที่กางอยู่ได้
    if (-not $action -or -not $action.Enabled) { return }
    $_.Handled = $true; $_.SuppressKeyPress = $true
    if ($action -eq $list) { [void]$list.Focus(); foreach ($row in $list.Items) { $row.Selected = $true } } else { $action.PerformClick() }
})
$form.Add_DragEnter({ if ($addButton.Enabled -and $_.Data.GetDataPresent('FileDrop')) { $_.Effect = 'Copy' } })
$form.Add_DragDrop({ Add-Files $_.Data.GetData('FileDrop') })
$addButton.Add_Click({
    $d = New-Object Windows.Forms.OpenFileDialog
    $d.Multiselect = $true
    $d.Filter = 'วิดีโอ|' + (($videoTypes | ForEach-Object { "*$_" }) -join ';') + '|ทุกไฟล์|*.*'
    if ($d.ShowDialog($form) -eq 'OK') { Add-Files $d.FileNames }
})
$removeButton.Add_Click({ foreach ($row in @($list.SelectedItems)) { $list.Items.Remove($row) }; Update-Numbers; Update-View })
# เลือกหลายแถวพร้อมกันเกิดเหตุการณ์ทีละแถว รอให้ครบแล้ววาดครั้งเดียว
$list.Add_SelectedIndexChanged({
    if ($ui.Waiting) { return }
    $ui.Waiting = $true
    [void]$form.BeginInvoke([Action]{ $ui.Waiting = $false; Update-View })
})
$trackBox.Add_SelectedIndexChanged({
    if ($ui.Loading) { return }
    $ui.File.Track = $trackBox.SelectedIndex + 1
    Reset-Done @(Get-ShownRow)
    (Get-ShownRow).SubItems[2].Text = Get-LanguageName $ui.File.Media.Tracks[$trackBox.SelectedIndex].Language
    Update-FontHint
})
$languageBox.Add_SelectedIndexChanged({ Reset-Done $list.Items; Update-FontHint })
$fontBox.Add_SelectedIndexChanged({
    Update-Sample; Update-FontHint; Reset-Done $list.Items
    try { ConvertTo-Json @{ font = Get-ChosenFont } | Set-Content -LiteralPath $settings -Encoding UTF8 -ErrorAction Stop } catch {}
})
$embedBox.Add_CheckedChanged({ Reset-Done $list.Items })
$outButton.Add_Click({
    $d = New-Object Windows.Forms.FolderBrowserDialog
    if ($d.ShowDialog($form) -eq 'OK') { $outBox.Tag = $d.SelectedPath; $outBox.Text = $d.SelectedPath; Reset-Done $list.Items }
})
$startButton.Add_Click({ Start-Queue })
$stopButton.Add_Click({ if (Confirm-User 'หยุดสร้างซับ? ไฟล์ที่ทำค้างอยู่จะไม่ถูกเก็บ (วิดีโอไม่ถูกแตะ)') { Stop-Job } })
$openButton.Add_Click({ if (Test-Path -LiteralPath $ui.File.Out) { & explorer.exe "/select,`"$($ui.File.Out)`"" } })
$form.Add_FormClosing({
    if ($stopButton.Enabled) {
        if (Confirm-User 'กำลังสร้างซับอยู่ ปิดเลยไหม? ไฟล์ที่ทำค้างจะไม่ถูกเก็บ') { $timer.Stop(); Stop-Job; Complete-Row } else { $_.Cancel = $true }
    }
})
function Update-Theme {
    $colors = Set-FormTheme $form
    $note.BackColor = $colors.Note
    foreach ($row in $list.Items) { Update-RowColor $row }
}
$form.ResumeLayout($false)
Update-Theme
$themeWatcher = New-Object ThemeWatcher $form.Handle
$themeWatcher.Add_Changed({ Update-Theme })
Update-Numbers
Update-View
# ไฟล์หายหรือเสีย หรือฟอนต์ถูกถอนไปแล้ว ให้กลับไปตัวเลือกแรก
try {
    $saved = [string](Get-Content -LiteralPath $settings -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json).font
    $fontBox.SelectedIndex = [math]::Max(0, $fontBox.Items.IndexOf($saved))
} catch {}
if ($missingTools) { Show-Error "ไม่พบ: $($missingTools -join ', ') ใน $HOME\Tools"; return }
if (-not $NoShow) { [void]$form.ShowDialog() }
