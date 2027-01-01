# สีหน้าจอตามธีมสว่างหรือมืดของ Windows ไฟล์นี้เหมือนกันใน H.265 Converter และ Subtitle Maker
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;
public static class Theme {
    [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)] static extern int SetWindowTheme(IntPtr h, string app, string ids);
    // Windows ไม่มีคำสั่งทางการสำหรับธีมมืดของปุ่มและแถบเลื่อน สองคำสั่งนี้มีตั้งแต่ Windows 10 1903
    [DllImport("uxtheme.dll", EntryPoint = "#135")] static extern int SetPreferredAppMode(int mode);
    [DllImport("uxtheme.dll", EntryPoint = "#133")] static extern bool AllowDarkModeForWindow(IntPtr h, bool allow);
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int attribute, ref int value, int size);
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, int message, IntPtr w, IntPtr l);
    public static void SetApp(bool dark) { SetPreferredAppMode(dark ? 2 : 3); }
    public static void SetTitleBar(IntPtr h, bool dark) { int on = dark ? 1 : 0; DwmSetWindowAttribute(h, 20, ref on, 4); }
    public static void SetControl(IntPtr h, bool dark, string name) {
        AllowDarkModeForWindow(h, dark);
        SetWindowTheme(h, dark ? name : null, dark && name == "" ? "" : null);
    }
    // WinForms วาดข้อความของตัวเลือกที่ถูกปิดเป็นตัวนูนสีดำ อ่านไม่ออกบนพื้นมืด จึงวาดทับ
    public static void DrawDisabledText(object sender, PaintEventArgs e) {
        ButtonBase b = (ButtonBase)sender;
        if (b.Enabled || b.BackColor.GetBrightness() > 0.5f) return;
        int left = CheckBoxRenderer.GetGlyphSize(e.Graphics, System.Windows.Forms.VisualStyles.CheckBoxState.UncheckedDisabled).Width + 3;
        Rectangle area = new Rectangle(left, 0, b.Width - left, b.Height);
        using (SolidBrush back = new SolidBrush(b.BackColor)) e.Graphics.FillRectangle(back, area);
        TextRenderer.DrawText(e.Graphics, b.Text, b.Font, area, Color.FromArgb(130, 130, 130), TextFormatFlags.VerticalCenter | TextFormatFlags.Left);
    }
    public static readonly PaintEventHandler DisabledText = DrawDisabledText;
    public static IntPtr GetHeader(IntPtr list) { return SendMessage(list, 0x101F, IntPtr.Zero, IntPtr.Zero); }
}
// หัวตารางไม่มีค่าให้ตั้งสีตัวอักษร ต้องตั้งตอนที่ Windows กำลังวาด
public class HeaderColor : NativeWindow {
    [StructLayout(LayoutKind.Sequential)] struct Header { public IntPtr From; public IntPtr Id; public int Code; }
    [StructLayout(LayoutKind.Sequential)] struct Draw { public Header Head; public int Stage; public IntPtr Dc; }
    [DllImport("gdi32.dll")] static extern int SetTextColor(IntPtr dc, int color);
    public Color Text;
    public HeaderColor(IntPtr list) { AssignHandle(list); }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x4E) {
            Draw d = (Draw)Marshal.PtrToStructure(m.LParam, typeof(Draw));
            if (d.Head.Code == -12 && d.Head.From == Theme.GetHeader(Handle)) {
                if (d.Stage == 1) { m.Result = (IntPtr)0x20; return; }
                if (d.Stage == 0x10001) { SetTextColor(d.Dc, ColorTranslator.ToWin32(Text)); m.Result = IntPtr.Zero; return; }
            }
        }
        base.WndProc(ref m);
    }
}
public class ThemeWatcher : NativeWindow {
    public event EventHandler Changed;
    public ThemeWatcher(IntPtr form) { AssignHandle(form); }
    protected override void WndProc(ref Message m) {
        base.WndProc(ref m);
        if (m.Msg == 0x1A && m.LParam != IntPtr.Zero && Marshal.PtrToStringUni(m.LParam) == "ImmersiveColorSet" && Changed != null) Changed(this, EventArgs.Empty);
    }
}
'@

$palettes = @{
    Light = @{ Back = [Drawing.SystemColors]::Control; Text = [Drawing.SystemColors]::ControlText; Field = [Drawing.SystemColors]::Window; Note = [Drawing.Color]::FromArgb(255, 250, 230); Dim = [Drawing.Color]::DimGray }
    Dark  = @{ Back = [Drawing.Color]::FromArgb(32, 32, 32); Text = [Drawing.Color]::FromArgb(240, 240, 240); Field = [Drawing.Color]::FromArgb(45, 45, 45); Note = [Drawing.Color]::FromArgb(62, 55, 34); Dim = [Drawing.Color]::FromArgb(170, 170, 170) }
}
# สีช่องสถานะของแถวในรายการไฟล์
$stateColors = @{
    Light = @{ Idle = 'ControlText'; Wait = 'DimGray'; Run = '#0A5FB4'; Done = '#1A7F37'; Fail = '#C42B1C' }
    Dark  = @{ Idle = '#F0F0F0'; Wait = '#AAAAAA'; Run = '#6CB8FF'; Done = '#5FD07A'; Fail = '#FF8A80' }
}
$headerColors = @{}
$themeState = @{ Used = $false; Now = 'Light' }  # Used = เคยเป็นธีมมืด Now = ชุดสีที่ลงไว้ล่าสุด

function Test-DarkMode {
    if ([Environment]::OSVersion.Version.Build -lt 18362 -or [Windows.Forms.SystemInformation]::HighContrast) { return $false }
    (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction SilentlyContinue).AppsUseLightTheme -eq 0
}
# ใช้ธีมที่ลงไว้ ไม่ถาม Windows ใหม่ทุกแถว
function Get-StateColor($state) { [Drawing.ColorTranslator]::FromHtml($stateColors[$themeState.Now][$state]) }
# ลงสีทั้งหน้าต่างแล้วคืนชุดสี ให้ผู้เรียกลงสีช่องพิเศษของตัวเอง
function Set-FormTheme($form) {
    $dark = Test-DarkMode
    $themeState.Now = if ($dark) { 'Dark' } else { 'Light' }
    $colors = $palettes[$themeState.Now]
    # ยังไม่เคยเป็นธีมมืด หน้าจอปกติของ Windows ถูกอยู่แล้ว
    if (-not $dark -and -not $themeState.Used) { return $colors }
    $themeState.Used = $true
    [Theme]::SetApp($dark)
    [Theme]::SetTitleBar($form.Handle, $dark)
    $form.BackColor = $colors.Back; $form.ForeColor = $colors.Text
    foreach ($c in $form.Controls) {
        $kind = $c.GetType().Name
        # ปุ่มที่ Windows วาดเองเปลี่ยนตามธีมได้ ปุ่มแบบปกติของ WinForms เป็นสีสว่างเสมอ
        if ($kind -eq 'Button') { $c.FlatStyle = 'System' }
        if ($kind -in 'ListView', 'ComboBox', 'NumericUpDown', 'CheckedListBox', 'TextBox') {
            $c.BackColor = if ($kind -eq 'TextBox' -and $c.ReadOnly -and -not $c.Multiline) { $colors.Back } else { $colors.Field }
            $c.ForeColor = $colors.Text
            # กรอบแบบปกติเป็นสีขาวบนพื้นมืด
            if ($kind -ne 'ComboBox') { $c.BorderStyle = if ($dark) { 'FixedSingle' } else { 'Fixed3D' } }
        }
        if ($kind -in 'RadioButton', 'CheckBox') { $c.remove_Paint([Theme]::DisabledText); $c.add_Paint([Theme]::DisabledText) }
        if ($kind -eq 'ProgressBar') { $c.BackColor = $colors.Field; $c.ForeColor = [Drawing.Color]::FromArgb(38, 160, 65) }
        $name = switch ($kind) { 'ComboBox' { 'DarkMode_CFD' } 'ProgressBar' { '' } default { 'DarkMode_Explorer' } }
        [Theme]::SetControl($c.Handle, $dark, $name)
        if ($kind -eq 'ListView') {
            if (-not $headerColors[$c] -or $headerColors[$c].Handle -ne $c.Handle) { $headerColors[$c] = New-Object HeaderColor $c.Handle }
            $headerColors[$c].Text = $colors.Text
            [Theme]::SetControl([Theme]::GetHeader($c.Handle), $dark, 'DarkMode_ItemsView')
        }
    }
    $form.Invalidate($true)
    $colors
}
