# อ่านข้อมูลไฟล์อยู่เบื้องหลัง หน้าต่างจึงไม่ค้าง ไฟล์นี้เหมือนกันใน H.265 Converter และ Subtitle Maker
$reading = @{ Pool = $null; Jobs = New-Object Collections.ArrayList; Total = 0 }  # Jobs = ไฟล์ที่ยังอ่านไม่เสร็จ Total = ทั้งหมดของรอบนี้

# $script รันในที่ของตัวเอง มองไม่เห็นตัวแปรหรือฟังก์ชันของหน้าต่าง ต้องส่งทุกอย่างทาง $values
function Start-Read($row, $script, $values) {
    # อ่านพร้อมกัน 4 ไฟล์: หนัง 12 เรื่องบน SSD ใช้ 1.1 วินาที ทีละไฟล์ใช้ 2.8 และ 6 ไฟล์พร้อมกันแทบไม่เร็วขึ้นอีก
    if (-not $reading.Pool) { $reading.Pool = [runspacefactory]::CreateRunspacePool(1, 4); $reading.Pool.Open() }
    $shell = [powershell]::Create()
    $shell.RunspacePool = $reading.Pool
    [void]$shell.AddScript($script)
    foreach ($value in $values) { [void]$shell.AddArgument($value) }
    [void]$reading.Jobs.Add(@{ Row = $row; Shell = $shell; Wait = $shell.BeginInvoke() })
    $reading.Total++
}
# แถวที่อ่านเสร็จแล้วพร้อมผล (Got = $null ถ้าอ่านไม่ได้) ไม่รวมแถวที่ถูกเอาออกจากรายการไประหว่างอ่าน
function Receive-Reads {
    foreach ($read in @($reading.Jobs | Where-Object { $_.Wait.IsCompleted })) {
        $reading.Jobs.Remove($read)
        $got = try { $read.Shell.EndInvoke($read.Wait) | Select-Object -Last 1 } catch { $null }
        $read.Shell.Dispose()
        if ($read.Row.ListView) { @{ Row = $read.Row; Got = $got } }
    }
    if (-not $reading.Jobs.Count) { $reading.Total = 0 }
}
function Get-ReadingText {
    if ($reading.Jobs.Count) { "กำลังอ่านไฟล์ $($reading.Total - $reading.Jobs.Count)/$($reading.Total)" } else { 'พร้อมใช้งาน' }
}
