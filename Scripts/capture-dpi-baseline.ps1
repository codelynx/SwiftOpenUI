# Capture DPI screenshots of all mapped examples at the CURRENT system display
# scale, with a dimensions.csv of each window's client and outer size. The scale
# is detected from the active DPI; output goes to
#   docs/evidence/dpi/win32-<scalePercent>/<file>.png  (+ dimensions.csv)
# so the committed screenshots/windows/ baselines are never touched.
#
# Run once per display scale (set the scale in Windows Settings between runs):
#   .\Scripts\capture-dpi-baseline.ps1                   # capture all examples
#   .\Scripts\capture-dpi-baseline.ps1 ColorMixer        # capture one
#   .\Scripts\capture-dpi-baseline.ps1 -Label before     # compare two code
#   .\Scripts\capture-dpi-baseline.ps1 -Label after      # states at one scale
#   .\Scripts\capture-dpi-baseline.ps1 -OutDir C:\tmp\dpi # somewhere else
# -Label nests output under .../win32-<scalePercent>/<label>/ so e.g. bare `develop`
# (before) and a fix branch (after) at the same scale don't overwrite each other.
#
# Compare scales on the client rect (the content area the logical-point contract
# governs), not the outer bounds. See docs/evidence/dpi/README.md.

param(
    [string]$Target,
    [string]$Label,  # optional sub-folder, e.g. "before"/"after", to compare two code states at the same scale
    [string]$OutDir  # optional root instead of docs/evidence/dpi; win32-<scalePercent>/ is still appended
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Windows.Forms

Add-Type @"
using System;
using System.Runtime.InteropServices;

public class Win32Window {
    [DllImport("user32.dll")]
    public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")]
    public static extern bool GetClientRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern IntPtr FindWindow(string lpClassName, string lpWindowName);
    [DllImport("user32.dll")]
    public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdcBlt, uint nFlags);
    [DllImport("dwmapi.dll")]
    public static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out RECT pvAttribute, int cbAttribute);
    [DllImport("user32.dll")]
    public static extern IntPtr GetDC(IntPtr hWnd);
    [DllImport("user32.dll")]
    public static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);
    [DllImport("gdi32.dll")]
    public static extern int GetDeviceCaps(IntPtr hdc, int nIndex);
    [DllImport("user32.dll")]
    public static extern bool SetProcessDPIAware();

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }
}
"@

# Be DPI-aware before measuring anything. Otherwise, above 100% Windows reports
# this process scaled-down (96 DPI) values: LOGPIXELSX reads 96, and the window
# and client rects come back in virtualized pixels instead of physical ones.
[Win32Window]::SetProcessDPIAware() | Out-Null

# Detect current system scale
$dc =[Win32Window]::GetDC([IntPtr]::Zero)
$lpx = [Win32Window]::GetDeviceCaps($dc, 88)  # LOGPIXELSX
[Win32Window]::ReleaseDC([IntPtr]::Zero, $dc) | Out-Null
$scalePct = [math]::Round($lpx / 96 * 100)
Write-Host "Detected system scale: $scalePct% ($lpx DPI)" -ForegroundColor Cyan

$repoRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$outRoot = if ($OutDir) { $OutDir } else { Join-Path $repoRoot "docs\evidence\dpi" }
$outDir = Join-Path $outRoot "win32-$scalePct"
if ($Label) { $outDir = Join-Path $outDir $Label }
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
if ($Label) { Write-Host "Label: $Label" -ForegroundColor Cyan }

# Dimension manifest: the layout contract governs the CLIENT rect (content),
# which should scale ~linearly with DPI. The outer visible bounds include
# title bar/borders that scale in discrete steps, so compare on client px.
$script:records = @()

$delay = 5

$examples = [ordered]@{
    "HelloWorld"  = @{ File = "showcase-HelloWorld";  Title = "Hello World" }
    "Stopwatch"   = @{ File = "showcase-Stopwatch";   Title = "Stopwatch" }
    "ColorMixer"  = @{ File = "showcase-ColorMixer";  Title = "Color Studio" }
    "Calculator"  = @{ File = "showcase-Calculator";  Title = "Calculator" }
    "SimplePaint" = @{ File = "showcase-SimplePaint"; Title = "SimplePaint" }
    "ParityViewsBasic"      = @{ File = "parity-ViewsBasic";      Title = "Parity: Views Basic" }
    "ParityViewsLayout"     = @{ File = "parity-ViewsLayout";     Title = "Parity: Views Layout" }
    "ParityViewsContainers" = @{ File = "parity-ViewsContainers"; Title = "Parity: Views Containers" }
    "ParityModifiers"       = @{ File = "parity-Modifiers";       Title = "Parity: Modifiers" }
    "ParityStateData"       = @{ File = "parity-StateData";       Title = "Parity: State & Data" }
    "ParityNavigation"      = @{ File = "parity-Navigation";      Title = "Parity: Navigation" }
    "ParityEnvironment"     = @{ File = "parity-Environment";     Title = "Parity: Environment" }
    "ParityGestures"        = @{ File = "parity-Gestures";        Title = "Parity: Gestures" }
    "ParityAnimation"       = @{ File = "parity-Animation";       Title = "Parity: Animation" }
    "ParityFocus"           = @{ File = "parity-Focus";           Title = "Parity: Focus" }
    "ParityAppStructure"    = @{ File = "parity-AppStructure";    Title = "Parity: App Structure" }
}

function Capture-WindowToPng {
    param([IntPtr]$hwnd, [string]$outPath)
    $fullRect = New-Object Win32Window+RECT
    [Win32Window]::GetWindowRect($hwnd, [ref]$fullRect) | Out-Null
    $fullW = $fullRect.Right - $fullRect.Left
    $fullH = $fullRect.Bottom - $fullRect.Top
    if ($fullW -le 0 -or $fullH -le 0) { return $false }
    $fullBmp = New-Object System.Drawing.Bitmap($fullW, $fullH)
    $graphics = [System.Drawing.Graphics]::FromImage($fullBmp)
    $hdc = $graphics.GetHdc()
    [Win32Window]::PrintWindow($hwnd, $hdc, 2) | Out-Null
    $graphics.ReleaseHdc($hdc)
    $graphics.Dispose()
    $visRect = New-Object Win32Window+RECT
    $hr = [Win32Window]::DwmGetWindowAttribute($hwnd, 9, [ref]$visRect,
        [System.Runtime.InteropServices.Marshal]::SizeOf($visRect))
    if ($hr -eq 0) {
        $cropX = $visRect.Left - $fullRect.Left
        $cropY = $visRect.Top - $fullRect.Top
        $cropW = $visRect.Right - $visRect.Left
        $cropH = $visRect.Bottom - $visRect.Top
        if ($cropW -gt 0 -and $cropH -gt 0) {
            $cropRect = New-Object System.Drawing.Rectangle($cropX, $cropY, $cropW, $cropH)
            $croppedBmp = $fullBmp.Clone($cropRect, $fullBmp.PixelFormat)
            $croppedBmp.Save($outPath, [System.Drawing.Imaging.ImageFormat]::Png)
            $croppedBmp.Dispose(); $fullBmp.Dispose()
            return $true
        }
    }
    $fullBmp.Save($outPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $fullBmp.Dispose()
    return $true
}

function Capture-One {
    param([string]$TargetName)
    $info = $examples[$TargetName]
    if (-not $info) { Write-Host "  Unknown target: $TargetName" -ForegroundColor Red; return }
    $outFile = Join-Path $outDir "$($info.File).png"
    Write-Host "==> $TargetName @ $scalePct% -> $outFile"
    Push-Location $repoRoot
    & swift build --product $TargetName 2>&1 | Out-Null
    $built = $LASTEXITCODE -eq 0
    Pop-Location
    # A failed build would leave an older binary to capture, from other code.
    if (-not $built) { Write-Host "    ERROR: swift build failed" -ForegroundColor Red; return }
    $exePath = Join-Path $repoRoot ".build\aarch64-unknown-windows-msvc\debug\$TargetName.exe"
    if (-not (Test-Path $exePath)) { $exePath = Join-Path $repoRoot ".build\x86_64-unknown-windows-msvc\debug\$TargetName.exe" }
    if (-not (Test-Path $exePath)) { $exePath = Join-Path $repoRoot ".build\debug\$TargetName.exe" }
    if (-not (Test-Path $exePath)) { Write-Host "    ERROR: binary not found" -ForegroundColor Red; return }
    $proc = Start-Process -FilePath $exePath -PassThru -WindowStyle Normal
    Start-Sleep -Seconds $delay
    $hwnd = [Win32Window]::FindWindow("SwiftOpenUIMainWindow", $info.Title)
    if ($hwnd -eq [IntPtr]::Zero) { $hwnd = [Win32Window]::FindWindow([NullString]::Value, $info.Title) }
    if ($hwnd -eq [IntPtr]::Zero) { $proc.Refresh(); $hwnd = $proc.MainWindowHandle }
    if ($hwnd -ne [IntPtr]::Zero) {
        [Win32Window]::SetForegroundWindow($hwnd) | Out-Null
        Start-Sleep -Milliseconds 500
        $ok = Capture-WindowToPng -hwnd $hwnd -outPath $outFile
        if ($ok -and (Test-Path $outFile)) {
            $size = (Get-Item $outFile).Length / 1KB
            # Record the client rect (content area, physical px) — the number
            # the DPI layout contract actually governs — alongside outer bounds.
            $cr = New-Object Win32Window+RECT
            [Win32Window]::GetClientRect($hwnd, [ref]$cr) | Out-Null
            $wr = New-Object Win32Window+RECT
            [Win32Window]::GetWindowRect($hwnd, [ref]$wr) | Out-Null
            $clientW = $cr.Right - $cr.Left; $clientH = $cr.Bottom - $cr.Top
            $outerW = $wr.Right - $wr.Left;  $outerH = $wr.Bottom - $wr.Top
            $script:records += [PSCustomObject]@{
                Example = $TargetName; File = "$($info.File).png"; Scale = $scalePct
                ClientW = $clientW; ClientH = $clientH; OuterW = $outerW; OuterH = $outerH
            }
            Write-Host "    Saved ($([math]::Round($size,1)) KB)  client=${clientW}x${clientH} outer=${outerW}x${outerH}" -ForegroundColor Green
        } else { Write-Host "    WARNING: capture failed" -ForegroundColor Yellow }
    } else { Write-Host "    WARNING: no window found" -ForegroundColor Yellow }
    try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch {}
    Start-Sleep -Milliseconds 400
}

if ($Target) {
    Capture-One $Target
} else {
    foreach ($name in $examples.Keys) { Capture-One $name; Start-Sleep -Milliseconds 800 }
}
Write-Host ""
Write-Host "Done -> $outDir" -ForegroundColor Cyan

# Write/merge the dimension manifest for this scale. Append so a single-target
# re-run updates just that row instead of discarding the rest.
$manifest = Join-Path $outDir "dimensions.csv"
if (Test-Path $manifest) {
    $existing = @(Import-Csv $manifest)
    $captured = $script:records.File
    $kept = $existing | Where-Object { $captured -notcontains $_.File }
    $script:records = @($kept) + @($script:records)
}
$script:records | Sort-Object File | Export-Csv -Path $manifest -NoTypeInformation
Write-Host "Manifest -> $manifest" -ForegroundColor Cyan
$script:records | Sort-Object File | Format-Table Example, ClientW, ClientH, OuterW, OuterH -AutoSize
