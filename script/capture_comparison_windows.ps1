param(
    [Parameter(Mandatory=$true)][string]$RequestPath
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$summary = [ordered]@{schemaVersion=1; projects=@(); error=$null}
Start-Transcript -Path (Join-Path $root 'capture.log') | Out-Null
try {
    $request = Get-Content -LiteralPath $RequestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($request.fps -notin @(24,30,60) -or $request.seconds -lt 2 -or $request.seconds -gt 30 -or !$request.ids.Count) {
        throw 'Invalid capture dimensions or timing.'
    }
    if ($null -ne $request.stock -and $request.stock -isnot [bool]) { throw 'Invalid capture mode.' }
    $stock = $request.stock -eq $true
    $stockProjects = @(
        'fantasticcar', 'neon_sunset', 'dna_fragment', 'ricepod',
        'retro', 'demon_core', 'shimmering_particles', 'razer_vortex',
        'arsenal', 'beach', 'razer_bedroom', 'eagleflag', 'deep_space', 'dino_run'
    )
    if ($stock -and $request.ids.Count -gt 4) { throw 'Too many stock scenes in a capture batch.' }
    if ((Get-Process -Id $PID).SessionId -eq 0) { throw 'The helper must run in the logged-in desktop session.' }
    Add-Type -AssemblyName System.Drawing
    Add-Type -ReferencedAssemblies System.Drawing @'
using System;
using System.Runtime.InteropServices;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Threading;
using System.Globalization;
public static class KEIRAReferenceWindow {
    [StructLayout(LayoutKind.Sequential)]
    public struct Point { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string name);
    public static IntPtr FindNamed(string title) { return FindWindow(null, title); }
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr window, IntPtr order, int x, int y, int w, int h, uint flags);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr window, ref Point p);
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(Point p);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr window, uint flags);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);

    public static int Capture(IntPtr window, string folder, int x, int y, int width, int height, int fps, int frameSlots) {
        ImageCodecInfo jpeg = Array.Find(ImageCodecInfo.GetImageEncoders(), codec => codec.MimeType == "image/jpeg");
        using (Bitmap bitmap = new Bitmap(width, height, PixelFormat.Format24bppRgb))
        using (Graphics graphics = Graphics.FromImage(bitmap))
        using (EncoderParameters options = new EncoderParameters(1))
        using (StreamWriter timing = new StreamWriter(Path.Combine(folder, "timing.csv"))) {
            options.Param[0] = new EncoderParameter(Encoder.Quality, 96L);
            var clock = Stopwatch.StartNew();
            timing.WriteLine("file,time");
            int count = 0;
            for (int tick = 0; tick < frameSlots; ++tick) {
                double due = tick / (double)fps;
                double rest;
                while ((rest = due - clock.Elapsed.TotalSeconds) > 0) {
                    if (rest > .003) Thread.Sleep(1);
                    else Thread.SpinWait(20);
                }
                if (clock.Elapsed.TotalSeconds - due > 1.0 / fps) continue;
                for (int row = 1; row < 6; ++row) {
                    for (int col = 1; col < 6; ++col) {
                        var point = new Point { X = x + (width - 1) * col / 6, Y = y + (height - 1) * row / 6 };
                        var owner = WindowFromPoint(point);
                        if (owner != window && GetAncestor(owner, 2) != window)
                            throw new InvalidOperationException("Wallpaper Engine preview was covered during capture.");
                    }
                }
                double time = clock.Elapsed.TotalSeconds;
                graphics.CopyFromScreen(x, y, 0, 0, bitmap.Size);
                string name = string.Format("frame-{0:D4}.jpg", ++count);
                bitmap.Save(Path.Combine(folder, name), jpeg, options);
                timing.WriteLine(name + "," + time.ToString("F6", CultureInfo.InvariantCulture));
            }
            return count;
        }
    }

}
'@
    [void][KEIRAReferenceWindow]::SetProcessDPIAware()
    $engine = (Get-Process wallpaper64, wallpaper32 -ErrorAction SilentlyContinue | Where-Object {
        $_.SessionId -eq (Get-Process -Id $PID).SessionId
    } | Select-Object -First 1).Path
    if (!$engine -or !(Test-Path -LiteralPath $engine -PathType Leaf)) { throw 'Wallpaper Engine is not running on this desktop.' }

    if (!$stock) {
        $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam').SteamPath
        $libraries = @($steam)
        foreach ($line in Get-Content (Join-Path $steam 'steamapps\libraryfolders.vdf') -ErrorAction SilentlyContinue) {
            if ($line -match '^\s*"path"\s*"(.+)"\s*$') { $libraries += $Matches[1].Replace('\\','\') }
        }
    }
    $version = (Get-Item -LiteralPath $engine).VersionInfo.ProductVersion
    $engineHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $engine).Hash.ToLowerInvariant()
    $fps = [int]$request.fps
    $seconds = [double]$request.seconds
    $frameSlots = [int][Math]::Round($seconds * $fps)
    $minFrames = [int][Math]::Ceiling($frameSlots * 0.65)

    foreach ($id in $request.ids) {
        if ($stock) {
            if ($id -isnot [string] -or $id -cnotin $stockProjects) { throw 'Invalid stock Scene name.' }
        } elseif ([string]$id -notmatch '^\d{1,20}$') { throw 'Invalid Workshop ID.' }
        $state = [ordered]@{id=[string]$id; status='error'; error=$null}
        $folder = Join-Path $root $id
        $title = "Keira Reference $id " + (Split-Path -Leaf $root)
        $opened = $false
        try {
            if ($stock) {
                $project = Split-Path -Parent $engine
                if ($project -notmatch '^[A-Za-z]:\\') { throw 'Expected a local Wallpaper Engine installation.' }
                foreach ($name in @('projects', 'defaultprojects', $id, 'project.json')) {
                    $project = Join-Path $project $name
                    $part = Get-Item -LiteralPath $project -Force
                    if ($part.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked stock projects are unsupported.' }
                }
                if (!(Test-Path -LiteralPath $project -PathType Leaf)) { throw 'Missing stock Scene project.' }
            } else {
                $project = $libraries | ForEach-Object { Join-Path $_ "steamapps\workshop\content\431960\$id\project.json" } |
                    Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
                if (!$project) { throw 'Project is absent from all Steam Workshop library folders.' }
            }
            $entry = Get-Content -LiteralPath $project -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($entry.type -ine 'scene') { throw "Only Scene projects are supported by this capture. Found: $($entry.type)." }
            $projectRoot = (Split-Path -Parent $project).TrimEnd('\','/') + '\'
            $projectRoot = [IO.Path]::GetFullPath($projectRoot)
            if ($stock) {
                $sceneFile = if ($id -in @('fantasticcar', 'ricepod')) { "$id.json" } else { 'scene.json' }
                if ($entry.file -isnot [string] -or $entry.file -cne $sceneFile) { throw 'Unexpected stock Scene file.' }
            }
            if ([IO.Path]::IsPathRooted([string]$entry.file)) { throw 'Absolute package path is unsupported.' }
            $package = [IO.Path]::GetFullPath((Join-Path $projectRoot $entry.file))
            if (!$package.StartsWith($projectRoot, [StringComparison]::OrdinalIgnoreCase)) { throw 'Package path leaves the Workshop project.' }
            if (!$stock -and [IO.Path]::GetExtension($package) -ine '.pkg') { $package = [IO.Path]::ChangeExtension($package, '.pkg') }
            if (!(Test-Path -LiteralPath $package -PathType Leaf)) { throw 'No matching Scene package.' }
            for ($part = Get-Item -LiteralPath $package; $part -ne $null -and ($part.FullName+'\').StartsWith($projectRoot, [StringComparison]::OrdinalIgnoreCase);) {
                if ($part.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked Scene files are unsupported.' }
                if ($part -is [IO.FileInfo]) { $part = $part.Directory } else { $part = $part.Parent }
            }
            $projectHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $project).Hash.ToLowerInvariant()
            $packageHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $package).Hash.ToLowerInvariant()
            New-Item -Path $folder -ItemType Directory -ErrorAction Stop | Out-Null
            Start-Process -FilePath $engine -WorkingDirectory (Split-Path -Parent $engine) -ArgumentList "-control openWallpaper -file `"$package`" -playInWindow `"$title`" -width 1280 -height 720 -x 30 -y 30 -activate -borderless"
            $opened = $true
            $window = [IntPtr]::Zero
            $clock = [Diagnostics.Stopwatch]::StartNew()
            while (!$window.ToInt64() -and $clock.Elapsed.TotalSeconds -lt 35) {
                Start-Sleep -Milliseconds 150
                $window = [KEIRAReferenceWindow]::FindNamed($title)
            }
            if (!$window.ToInt64()) { throw 'Wallpaper Engine did not open the capture pop-out.' }
            $windowReadySeconds = $clock.Elapsed.TotalSeconds
            [uint32]$owner = 0
            [void][KEIRAReferenceWindow]::GetWindowThreadProcessId($window,[ref]$owner)
            if ((Get-Process -Id $owner).ProcessName -notin @('wallpaper64','wallpaper32')) { throw 'Unexpected capture window owner.' }
            [void][KEIRAReferenceWindow]::SetWindowPos($window, [IntPtr](-1), 30, 30, 1280, 720, 0x50)
            if ($stock) { Start-Sleep -Milliseconds 380 } else { Start-Sleep -Milliseconds 250 }
            $rect = New-Object KEIRAReferenceWindow+Rect
            $origin = New-Object KEIRAReferenceWindow+Point
            if (![KEIRAReferenceWindow]::GetClientRect($window,[ref]$rect) -or ![KEIRAReferenceWindow]::ClientToScreen($window,[ref]$origin)) { throw 'Could not get the preview client bounds.' }
            $width = $rect.Right - $rect.Left
            $height = $rect.Bottom - $rect.Top
            if ($width -ne 1280 -or $height -ne 720) { throw "Unexpected viewport $width x $height." }
            $readyDelaySeconds = $clock.Elapsed.TotalSeconds - $windowReadySeconds
            $frames = [KEIRAReferenceWindow]::Capture($window,$folder,$origin.X,$origin.Y,$width,$height,$fps,$frameSlots)
            if ($frames -lt $minFrames) { throw "Capture cadence was too low: $frames of $frameSlots slots." }
            if ((Get-FileHash -Algorithm SHA256 -LiteralPath $project).Hash.ToLowerInvariant() -ne $projectHash -or (Get-FileHash -Algorithm SHA256 -LiteralPath $package).Hash.ToLowerInvariant() -ne $packageHash) {
                throw 'Steam changed the project package during capture.'
            }
            [ordered]@{
                schemaVersion=1; id=[string]$id; title=$entry.title; width=$width; height=$height
                projectHash=$projectHash; packageHash=$packageHash
                packageFile=(Split-Path -Leaf $package)
                productVersion=$version; rendererHash=$engineHash
                fps=$fps; seconds=$seconds; frameSlots=$frameSlots; frames=$frames
                windowReadySeconds=$windowReadySeconds; readyDelaySeconds=$readyDelaySeconds
                capture='GDI pop-out client area, JPEG quality 96, actual sample offsets in timing.csv'
                properties='Existing Wallpaper Engine properties, unchanged'
            } | ConvertTo-Json -Depth 6 | Set-Content -Encoding UTF8 (Join-Path $folder 'manifest.json')
            $state.status = 'complete'
        } catch {
            $state.error = $_.Exception.Message
        } finally {
            if ($opened) {
                Start-Process -FilePath $engine -WorkingDirectory (Split-Path -Parent $engine) -ArgumentList "-control closeWallpaper -location `"$title`"" -Wait
            }
            $summary.projects += $state
            $summary | ConvertTo-Json -Depth 6 | Set-Content -Encoding UTF8 (Join-Path $root 'summary.json')
        }
    }
} catch {
    $summary.error = $_.Exception.Message
} finally {
    $summary | ConvertTo-Json -Depth 6 | Set-Content -Encoding UTF8 (Join-Path $root 'summary.json')
    Stop-Transcript | Out-Null
}
