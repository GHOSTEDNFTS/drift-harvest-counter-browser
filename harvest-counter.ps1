param(
    [string]$LogPath = (Join-Path $env:LOCALAPPDATA 'M2Development\Saved\Logs\M2Development.log'),
    [string]$GuideResource,
    [ValidateSet('N', 'E', 'S', 'W')][string]$GuideSector,
    [switch]$InspectLog
)

$ErrorActionPreference = 'Stop'
$deedMap = '/Game/Otherdeeds/Maps/Otherdeed_P'
$mapLoaded = 'UEngine::LoadMap Load map complete '
$browseStarted = 'UEngine::Browse Started Browse:'
$hpPattern = [regex]'LogResourceHarvestPoint: \[(?<node>[^\]]+)\] HP Update \(current = (?<hp>-?\d+), harvestable = (?<ready>true|false)\)'
$readyPattern = [regex]'LogResourceHarvestPoint: \[(?<node>[^\]]+)\] Harvestable updated \(Harvestable=(?<ready>true|false)'
$resourcePattern = [regex]'RHP_(?<resource>.+?)_C_\d+$'

function New-LogState {
    @{
        Offset = [long]0
        Created = [DateTime]::MinValue
        Remainder = ''
        OnDeed = $false
        Landing = 0
        Nodes = @{}
    }
}

function Read-HarvestLog($state, [string]$path) {
    $file = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
    if (!$file) {
        $state.OnDeed = $false
        return
    }

    if ($state.Created -ne $file.CreationTimeUtc -or $file.Length -lt $state.Offset) {
        $state.Created = $file.CreationTimeUtc
        $state.Offset = 0
        $state.Remainder = ''
        $state.OnDeed = $false
        $state.Nodes.Clear()
    }
    if ($file.Length -eq $state.Offset) { return }

    # Leave room for long-running sessions while keeping an initial read bounded.
    $limit = 8MB
    if ($file.Length - $state.Offset -gt $limit) {
        $state.Offset = $file.Length - $limit
        $state.Remainder = ''
        $state.OnDeed = $false
        $state.Nodes.Clear()
    }

    $stream = [IO.FileStream]::new($file.FullName, 'Open', 'Read', 'ReadWrite, Delete')
    try {
        $stream.Position = $state.Offset
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8)
        $chunk = $state.Remainder + $reader.ReadToEnd()
        $state.Offset = $stream.Position
    } finally {
        $stream.Dispose()
    }

    $lines = $chunk.Split("`n")
    $state.Remainder = $lines[$lines.Length - 1]
    for ($i = 0; $i -lt $lines.Length - 1; $i++) {
        $line = $lines[$i]
        if ($line.Contains($mapLoaded)) {
            $state.OnDeed = $line.TrimEnd().EndsWith($mapLoaded + $deedMap, [StringComparison]::Ordinal)
            if ($state.OnDeed) { $state.Landing++ }
            $state.Nodes.Clear()
            continue
        }
        if ($state.OnDeed -and $line.Contains($browseStarted)) {
            $state.OnDeed = $false
            $state.Nodes.Clear()
            continue
        }
        if (!$state.OnDeed -or !$line.Contains('LogResourceHarvestPoint:')) { continue }

        $hp = $hpPattern.Match($line)
        if ($hp.Success) {
            $node = $hp.Groups['node'].Value
            if ([int]$hp.Groups['hp'].Value -lt 0) {
                $state.Nodes.Remove($node)
            } else {
                $resource = $resourcePattern.Match($node).Groups['resource'].Value.Replace('_', ' ')
                $state.Nodes[$node] = @{
                    Ready = $hp.Groups['ready'].Value -eq 'true'
                    Resource = $resource
                }
            }
            continue
        }
        $ready = $readyPattern.Match($line)
        if ($ready.Success -and $state.Nodes.ContainsKey($ready.Groups['node'].Value)) {
            $state.Nodes[$ready.Groups['node'].Value].Ready = $ready.Groups['ready'].Value -eq 'true'
        }
    }
}

function Count-Harvestable($state) {
    $count = 0
    foreach ($node in $state.Nodes.Values) {
        if ($node.Ready) { $count++ }
    }
    return $count
}

function Get-ReadyResources($state) {
    $counts = @{}
    foreach ($node in $state.Nodes.Values) {
        if ($node.Ready -and $node.Resource) { $counts[$node.Resource]++ }
    }
    return $counts
}

function Resolve-HudResources($signatures, $knownIcons, [string[]]$observedResources) {
    $bindings = @{}
    foreach ($sector in $signatures.Keys) {
        $best = [double]::PositiveInfinity
        $runnerUp = [double]::PositiveInfinity
        $match = ''
        foreach ($resource in $knownIcons.Keys) {
            $distance = [DriftResourceHud]::SignatureDistance($signatures[$sector], $knownIcons[$resource])
            if ($distance -lt $best) {
                $runnerUp = $best
                $best = $distance
                $match = $resource
            } elseif ($distance -lt $runnerUp) {
                $runnerUp = $distance
            }
        }
        if ($best -le 7 -and $runnerUp - $best -ge 4 -and $match -in $observedResources) {
            $bindings[$sector] = $match
        }
    }
    if ($observedResources.Count -eq 1 -and $signatures.Count -eq 1) {
        $bindings[@($signatures.Keys)[0]] = $observedResources[0]
    } elseif ($observedResources.Count -eq $signatures.Count) {
        $unmatchedSectors = @($signatures.Keys | Where-Object { !$bindings.ContainsKey($_) })
        $unmatchedResources = @($observedResources | Where-Object { $_ -notin $bindings.Values })
        if ($unmatchedSectors.Count -eq 1 -and $unmatchedResources.Count -eq 1) {
            $bindings[$unmatchedSectors[0]] = $unmatchedResources[0]
        }
    }
    return $bindings
}

function Get-AvailableHudResources($bindings, $ready) {
    $available = @{}
    foreach ($sector in $bindings.Keys) {
        $resource = $bindings[$sector]
        if ($ready.ContainsKey($resource)) { $available[$sector] = $resource }
    }
    return $available
}

function Read-ResourceIcons([string]$path, $destination) {
    if (!(Test-Path -LiteralPath $path)) { return }
    try {
        $document = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        foreach ($entry in $document.PSObject.Properties) {
            if ($entry.Value -is [string] -and $entry.Value -match '^[A-Za-z0-9+/]{576}$') {
                $destination[$entry.Name] = $entry.Value
            }
        }
    } catch {
        Write-Warning "Could not load resource icons from $path."
    }
}

function Remember-HudResource([string]$resource, [string]$sector) {
    if (!$guide.HudSignatures.ContainsKey($sector)) { return }
    $signature = $guide.HudSignatures[$sector]
    $knownIcons[$resource] = $signature
    $learnedIcons[$resource] = $signature
    try {
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($learnedIconPath))
        $temporaryPath = "$learnedIconPath.$PID.tmp"
        $learnedIcons | ConvertTo-Json | Set-Content -LiteralPath $temporaryPath -Encoding UTF8
        if ([IO.File]::Exists($learnedIconPath)) {
            [IO.File]::Replace($temporaryPath, $learnedIconPath, [NullString]::Value)
        } else {
            [IO.File]::Move($temporaryPath, $learnedIconPath)
        }
    } catch {
        Write-Warning 'Could not save the learned icon. It remains available during this overlay session.'
    }
}

function Get-NearCenterMarkerBearing([double]$heading, [int]$markerX, [int]$width, [int]$height) {
    if ([double]::IsNaN($heading) -or $width -le 0 -or $height -le 0) { return [double]::NaN }
    $scale = [Math]::Min($height / 1080.0, $width / 1600.0)
    $offset = ($markerX - $width / 2.0) / $scale
    if ([Math]::Abs($offset) -gt 80) { return [double]::NaN }
    return ($heading + $offset * 45 / 320 + 360) % 360
}

$logState = New-LogState
if ($InspectLog) {
    Read-HarvestLog $logState $LogPath
    [pscustomobject]@{
        OnDeed = $logState.OnDeed
        Harvestable = Count-Harvestable $logState
        ObservedNodes = $logState.Nodes.Count
        ReadyResources = Get-ReadyResources $logState
    }
    return
}

$primaryInstance = $false
$instance = [Threading.Mutex]::new($true, 'DriftHarvestCounter', [ref]$primaryInstance)
if (!$primaryInstance) {
    $instance.Dispose()
    return
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -ReferencedAssemblies System.Drawing -Path (Join-Path $PSScriptRoot 'compass-reader.cs')
Add-Type -ReferencedAssemblies System.Drawing -Path (Join-Path $PSScriptRoot 'resource-marker.cs')
Add-Type -ReferencedAssemblies System.Drawing -Path (Join-Path $PSScriptRoot 'resource-hud.cs')
$learnedIconPath = Join-Path $env:LOCALAPPDATA 'DriftHarvestCounter/resource-icons.json'
$learnedIcons = @{}
$knownIcons = @{}
Read-ResourceIcons (Join-Path $PSScriptRoot 'resource-icons.json') $knownIcons
Read-ResourceIcons $learnedIconPath $learnedIcons
foreach ($resource in $learnedIcons.Keys) { $knownIcons[$resource] = $learnedIcons[$resource] }
Add-Type -ReferencedAssemblies System.Windows.Forms,System.Drawing -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

public sealed class DriftCounterWindow : Form
{
    [StructLayout(LayoutKind.Sequential)]
    public struct Point { public int X; public int Y; }
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int Left; public int Top; public int Right; public int Bottom; }

    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr window, ref Point point);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr window, out Rect rectangle);

    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams {
        get {
            CreateParams parameters = base.CreateParams;
            parameters.ExStyle |= 0x08000000 | 0x00000080 | 0x00000020;
            return parameters;
        }
    }
}

public sealed class DriftCompass : Control
{
    private string sector = "";
    private double heading = Double.NaN;
    private double target = Double.NaN;
    public string Sector {
        get { return sector; }
        set {
            if (sector == value) return;
            sector = value;
            Invalidate();
        }
    }
    public double Heading {
        get { return heading; }
        set {
            if (heading.Equals(value)) return;
            heading = value;
            Invalidate();
        }
    }
    public double Target {
        get { return target; }
        set {
            if (target.Equals(value)) return;
            target = value;
            Invalidate();
        }
    }

    public DriftCompass() { DoubleBuffered = true; }

    protected override void OnPaint(PaintEventArgs args) {
        base.OnPaint(args);
        Graphics graphics = args.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        float x = Width / 2f;
        float y = Height / 2f;
        int index = Array.IndexOf(new[] { "N", "E", "S", "W" }, Sector);
        bool relative = !Double.IsNaN(Heading);
        double bearing = Double.IsNaN(Target) && index >= 0 ? index * 90 : Target;
        float angle = (float)(bearing - (relative ? Heading : 0));
        using (Pen rim = new Pen(Color.FromArgb(94, 120, 104)))
        using (SolidBrush accent = new SolidBrush(Color.FromArgb(224, 244, 172)))
        using (SolidBrush dim = new SolidBrush(Color.FromArgb(195, 213, 199)))
        using (Font labelFont = new Font("Segoe UI", 6, FontStyle.Bold))
        {
            graphics.DrawEllipse(rim, x - 13, y - 13, 26, 26);
            if (!relative) graphics.DrawString("N", labelFont, dim, x - 4, y - 24);
            if (Double.IsNaN(bearing)) return;
            GraphicsState state = graphics.Save();
            graphics.TranslateTransform(x, y);
            graphics.RotateTransform(angle);
            graphics.FillPolygon(accent, new[] {
                new PointF(0, -10), new PointF(6, 3), new PointF(0, 0), new PointF(-6, 3)
            });
            graphics.Restore(state);
        }
    }
}

public sealed class DriftMarkerBrackets : Control
{
    protected override void OnPaint(PaintEventArgs args)
    {
        base.OnPaint(args);
        using (Pen shadow = new Pen(Color.FromArgb(22, 30, 25), 4))
        using (Pen color = new Pen(Color.FromArgb(230, 245, 119), 2)) {
            DrawCorners(args.Graphics, shadow);
            DrawCorners(args.Graphics, color);
        }
    }

    private void DrawCorners(Graphics graphics, Pen pen)
    {
        const int start = 4, length = 7;
        int x = Width - 1 - start, y = Height - 1 - start;
        graphics.DrawLines(pen, new[] { new Point(start, start + length), new Point(start, start), new Point(start + length, start) });
        graphics.DrawLines(pen, new[] { new Point(x - length, start), new Point(x, start), new Point(x, start + length) });
        graphics.DrawLines(pen, new[] { new Point(start, y - length), new Point(start, y), new Point(start + length, y) });
        graphics.DrawLines(pen, new[] { new Point(x - length, y), new Point(x, y), new Point(x, y - length) });
    }
}
'@

[System.Windows.Forms.Application]::EnableVisualStyles()
$overlay = [DriftCounterWindow]::new()
$overlay.FormBorderStyle = 'None'
$overlay.StartPosition = 'Manual'
$overlay.ShowInTaskbar = $false
$overlay.TopMost = $true
$overlay.Opacity = 0.94
$overlay.BackColor = [Drawing.Color]::FromArgb(16, 29, 24)
$overlay.Size = [Drawing.Size]::new(218, 58)

$countLabel = [Windows.Forms.Label]::new()
$countLabel.Font = [Drawing.Font]::new('Segoe UI Semibold', 13)
$countLabel.ForeColor = [Drawing.Color]::FromArgb(224, 244, 172)
$countLabel.SetBounds(11, 5, 196, 25)
$overlay.Controls.Add($countLabel)

$caption = [Windows.Forms.Label]::new()
$caption.Font = [Drawing.Font]::new('Segoe UI', 8.5)
$caption.ForeColor = [Drawing.Color]::FromArgb(195, 213, 199)
$caption.SetBounds(12, 31, 193, 20)
$overlay.Controls.Add($caption)

$compass = [DriftCompass]::new()
$compass.BackColor = $overlay.BackColor
$compass.SetBounds(10, 61, 47, 47)
$compass.Visible = $false
$overlay.Controls.Add($compass)

$directionLabel = [Windows.Forms.Label]::new()
$directionLabel.Font = [Drawing.Font]::new('Segoe UI Semibold', 9.5)
$directionLabel.ForeColor = $countLabel.ForeColor
$directionLabel.SetBounds(63, 64, 151, 19)
$directionLabel.AutoEllipsis = $true
$directionLabel.Visible = $false
$overlay.Controls.Add($directionLabel)

$directionHint = [Windows.Forms.Label]::new()
$directionHint.Font = $caption.Font
$directionHint.ForeColor = $caption.ForeColor
$directionHint.SetBounds(64, 85, 149, 18)
$directionHint.Visible = $false
$overlay.Controls.Add($directionHint)

$markerWindow = [DriftCounterWindow]::new()
$markerWindow.FormBorderStyle = 'None'
$markerWindow.StartPosition = 'Manual'
$markerWindow.ShowInTaskbar = $false
$markerWindow.TopMost = $true
$markerWindow.BackColor = [Drawing.Color]::Magenta
$markerWindow.TransparencyKey = $markerWindow.BackColor
$markerWindow.Size = [Drawing.Size]::new(36, 36)
$brackets = [DriftMarkerBrackets]::new()
$brackets.BackColor = $markerWindow.BackColor
$brackets.Dock = 'Fill'
$markerWindow.Controls.Add($brackets)

$sectors = [ordered]@{ N = 'North'; S = 'South'; E = 'East'; W = 'West' }
$hudRows = [ordered]@{}
foreach ($sector in $sectors.Keys) {
    $arrow = [DriftCompass]::new()
    $arrow.BackColor = $overlay.BackColor
    $arrow.Sector = $sector
    $arrow.Size = [Drawing.Size]::new(47, 43)
    $icon = [Windows.Forms.PictureBox]::new()
    $icon.SizeMode = 'CenterImage'
    $icon.Size = [Drawing.Size]::new(40, 43)
    $label = [Windows.Forms.Label]::new()
    $label.Font = $directionLabel.Font
    $label.ForeColor = $directionLabel.ForeColor
    $label.Size = [Drawing.Size]::new(118, 21)
    $label.AutoEllipsis = $true
    $overlay.Controls.AddRange(@($arrow, $icon, $label))
    $hudRows[$sector] = @{ Arrow = $arrow; Icon = $icon; Label = $label }
}

function Set-HudSectors([string]$occupied, $frame) {
    $guide.HudSignatures.Clear()
    foreach ($sector in $hudRows.Keys) {
        $icon = $hudRows[$sector].Icon
        if ($icon.Image) { $icon.Image.Dispose() }
        if ($occupied.Contains($sector)) {
            $icon.Image = $frame.CopyIcon($sector)
            $guide.HudSignatures[$sector] = $frame.ReadSignature($sector)
        } else {
            $icon.Image = $null
        }
    }
    $guide.HudSectors = $occupied
}

$guide = @{
    Landing = 0
    Resource = ''
    Sector = ''
    Ready = @{}
    PendingPreset = [bool]($GuideResource -and $GuideSector)
    Heading = [double]::NaN
    Marker = [Drawing.Point]::Empty
    ScanAt = [DateTime]::MinValue
    LastSeenAt = [DateTime]::MinValue
    LastSeenBearing = [double]::NaN
    LastReady = ''
    AutoHud = $true
    HudSectors = ''
    HudSignatures = @{}
    HudPending = $null
    HudScanAt = [DateTime]::MinValue
}
$app = [Windows.Forms.ApplicationContext]::new()
$menu = [Windows.Forms.ContextMenuStrip]::new()
$targetMenu = [Windows.Forms.ToolStripMenuItem]$menu.Items.Add('Set resource sector')
$menu.Add_Opening({
    $targetMenu.DropDownItems.Clear()
    foreach ($resource in ($guide.Ready.Keys | Sort-Object)) {
        $resourceMenu = [Windows.Forms.ToolStripMenuItem]$targetMenu.DropDownItems.Add(
            "$resource ($($guide.Ready[$resource]))"
        )
        foreach ($sector in $sectors.Keys) {
            $choice = [Windows.Forms.ToolStripMenuItem]$resourceMenu.DropDownItems.Add($sectors[$sector])
            $choice.Tag = @{ Resource = $resource; Sector = $sector; Landing = $guide.Landing }
            $choice.Add_Click({
                param($sender, $eventArgs)
                if ($sender.Tag.Landing -ne $logState.Landing -or !$logState.OnDeed) { return }
                $guide.Resource = $sender.Tag.Resource
                $guide.Sector = $sender.Tag.Sector
                $guide.AutoHud = $true
                Remember-HudResource $sender.Tag.Resource $sender.Tag.Sector
            })
        }
    }
    $targetMenu.Enabled = $logState.OnDeed -and $targetMenu.DropDownItems.Count -gt 0
})
$autoItem = $menu.Items.Add('Show all harvestable HUD sectors')
$autoItem.Add_Click({ $guide.Resource = ''; $guide.Sector = ''; $guide.AutoHud = $true })
$clearItem = $menu.Items.Add('Clear sector arrows for this deed')
$clearItem.Add_Click({ $guide.Resource = ''; $guide.Sector = ''; $guide.AutoHud = $false })
$showMarkers = [Windows.Forms.ToolStripMenuItem]$menu.Items.Add('Highlight visible resource markers')
$showMarkers.CheckOnClick = $true
$showMarkers.Checked = $true
$exitItem = $menu.Items.Add('Exit Harvest Counter')
$exitItem.Add_Click({ $app.ExitThread() })
$tray = [Windows.Forms.NotifyIcon]::new()
$tray.Icon = [Drawing.SystemIcons]::Information
$tray.Text = 'Drift Harvest Counter'
$tray.ContextMenuStrip = $menu
$tray.Visible = $true

$timer = [Windows.Forms.Timer]::new()
$timer.Interval = 240
$timer.Add_Tick({
    try {
        $window = [DriftCounterWindow]::GetForegroundWindow()
        [uint32]$gameProcessId = 0
        [void][DriftCounterWindow]::GetWindowThreadProcessId($window, [ref]$gameProcessId)
        $gameProcess = Get-Process -Id $gameProcessId -ErrorAction SilentlyContinue
        if ($gameProcess.ProcessName -ne 'M2DevelopmentClient-Win64-Shipping') {
            $guide.Heading = [double]::NaN
            $guide.Marker = [Drawing.Point]::Empty
            $guide.LastSeenAt = [DateTime]::MinValue
            $guide.HudPending = $null
            $markerWindow.Hide()
            $overlay.Hide()
            return
        }

        Read-HarvestLog $logState $LogPath
        if (!$logState.OnDeed -or $logState.Landing -ne $guide.Landing) {
            $guide.Landing = $logState.Landing
            $guide.Resource = ''
            $guide.Sector = ''
            $guide.Heading = [double]::NaN
            $guide.Marker = [Drawing.Point]::Empty
            $guide.LastSeenAt = [DateTime]::MinValue
            $guide.LastReady = ''
            $guide.AutoHud = $true
            $guide.HudPending = $null
            $guide.HudScanAt = [DateTime]::UtcNow
            Set-HudSectors '' $null
            $markerWindow.Hide()
        }
        $guide.Ready = Get-ReadyResources $logState
        if (!$logState.OnDeed) {
            $guide.Marker = [Drawing.Point]::Empty
            $markerWindow.Hide()
            $overlay.Hide()
            return
        }
        if ($guide.PendingPreset -and $logState.Nodes.Count) {
            $guide.Resource = $GuideResource
            $guide.Sector = $GuideSector
            $guide.PendingPreset = $false
        }
        $origin = New-Object 'DriftCounterWindow+Point'
        if (![DriftCounterWindow]::ClientToScreen($window, [ref]$origin)) {
            $markerWindow.Hide()
            $overlay.Hide()
            return
        }
        $rect = New-Object 'DriftCounterWindow+Rect'
        $validBounds = [DriftCounterWindow]::GetClientRect($window, [ref]$rect) -and $rect.Right -ge 640 -and $rect.Bottom -ge 480
        $overlay.Location = [Drawing.Point]::new($origin.X + 24, $origin.Y + 24)
        $harvestable = Count-Harvestable $logState
        $now = [DateTime]::UtcNow
        $sectorSelected = $guide.Resource -ne '' -and $guide.Ready.ContainsKey($guide.Resource)
        if ($validBounds -and $guide.AutoHud -and ($now - $guide.HudScanAt).TotalMilliseconds -ge 500) {
            $guide.HudScanAt = $now
            $hudFrame = $null
            try {
                try {
                    $area = [Drawing.Rectangle]::new($origin.X, $origin.Y, $rect.Right, $rect.Bottom)
                    $hudFrame = [DriftResourceHud]::ReadScreen($area)
                } catch {
                    # A hidden HUD or unavailable screen capture yields no automatic sectors.
                }
                $occupied = if ($hudFrame) { $hudFrame.OccupiedSectors } else { '' }
                if ($occupied -ceq $guide.HudPending -and $occupied -cne $guide.HudSectors) {
                    Set-HudSectors $occupied $hudFrame
                }
                $guide.HudPending = $occupied
            } finally {
                if ($hudFrame) { $hudFrame.Dispose() }
            }
        }
        $readyState = ($guide.Ready.Keys | Sort-Object | ForEach-Object { "$_=$($guide.Ready[$_])" }) -join '|'
        if ($readyState -cne $guide.LastReady -or !$showMarkers.Checked) {
            $guide.LastSeenAt = [DateTime]::MinValue
        }
        $guide.LastReady = $readyState
        if ($logState.Nodes.Count) {
            $countLabel.Text = "$harvestable harvestable"
            $caption.Text = "$($logState.Nodes.Count) nodes observed"
        } else {
            $countLabel.Text = 'Reading nodes...'
            $caption.Text = 'Waiting for the game log'
        }
        if ($validBounds -and $showMarkers.Checked -and $harvestable -gt 0) {
            $area = [Drawing.Rectangle]::new($origin.X, $origin.Y, $rect.Right, $rect.Bottom)
            if (($now - $guide.ScanAt).TotalMilliseconds -ge 260) {
                $guide.ScanAt = $now
                $marker = [Drawing.Point]::Empty
                try { $marker = [DriftResourceMarker]::ReadScreen($area) } catch {}
                $prior = $guide.Marker
                $guide.Marker = $marker
                if (!$marker.IsEmpty -and !$prior.IsEmpty -and
                    [Math]::Abs($marker.X - $prior.X) -le 75 -and [Math]::Abs($marker.Y - $prior.Y) -le 75) {
                    $markerWindow.Location = [Drawing.Point]::new($origin.X + $marker.X - 18, $origin.Y + $marker.Y - 18)
                    if (!$markerWindow.Visible) { $markerWindow.Show() }
                } else {
                    $markerWindow.Hide()
                }
            }
            if ($markerWindow.Visible) { $caption.Text = 'Visible resource marker' }
        } else {
            $guide.Marker = [Drawing.Point]::Empty
            $markerWindow.Hide()
        }
        $hudAvailable = @{}
        if ($guide.AutoHud -and !$sectorSelected -and $harvestable -gt 0 -and $guide.HudSignatures.Count) {
            $observedResources = @($logState.Nodes.Values | ForEach-Object { $_.Resource } | Where-Object { $_ } | Sort-Object -Unique)
            $bindings = Resolve-HudResources $guide.HudSignatures $knownIcons $observedResources
            $hudAvailable = Get-AvailableHudResources $bindings $guide.Ready
            if (!$hudAvailable.Count -and $bindings.Count -lt $guide.HudSignatures.Count -and !$markerWindow.Visible) {
                $caption.Text = 'Set a resource sector in the tray'
            }
        }
        $hudSelected = $hudAvailable.Count -gt 0
        $remembered = ($now - $guide.LastSeenAt).TotalSeconds -le 8
        $heading = [double]::NaN
        if ($validBounds -and ($sectorSelected -or $hudSelected -or $markerWindow.Visible -or $remembered)) {
            try {
                $area = [Drawing.Rectangle]::new($origin.X, $origin.Y, $rect.Right, $rect.Bottom)
                $heading = [DriftCompassReader]::ReadScreen($area)
            } catch {
                # An unavailable compass leaves the fixed cardinal sector as the fallback.
            }
        }
        $previous = $guide.Heading
        $guide.Heading = $heading
        $change = [Math]::Abs((($heading - $previous + 540) % 360) - 180)
        $headingReady = ![double]::IsNaN($change) -and $change -le 30
        if ($markerWindow.Visible -and $headingReady) {
            $bearing = Get-NearCenterMarkerBearing $heading $guide.Marker.X $rect.Right $rect.Bottom
            if (![double]::IsNaN($bearing)) {
                $guide.LastSeenBearing = $bearing
                $guide.LastSeenAt = $now
            }
        }
        $showLastSeen = !$markerWindow.Visible -and $remembered -and $headingReady
        $showSector = !$markerWindow.Visible -and !$showLastSeen -and $sectorSelected
        $showDirection = $showLastSeen -or $showSector
        $showHud = !$markerWindow.Visible -and !$showDirection -and $hudSelected
        $compass.Visible = $showDirection -and $headingReady
        $directionLabel.Visible = $showDirection
        $directionHint.Visible = $showDirection
        $labelX = if ($headingReady) { 63 } else { 12 }
        $directionLabel.Left = $labelX
        $directionHint.Left = $labelX
        if ($showLastSeen) {
            $compass.Sector = ''
            $compass.Target = $guide.LastSeenBearing
            $compass.Heading = $heading
            $directionLabel.Text = 'Last seen marker'
            $directionHint.Text = 'Heading from last sighting'
        } elseif ($showSector) {
            $compass.Sector = $guide.Sector
            $compass.Target = [double]::NaN
            $directionLabel.Text = "$($guide.Resource) - $($sectors[$guide.Sector])"
            if ($headingReady) {
                $compass.Heading = $heading
                $directionHint.Text = 'Camera-relative sector'
            } else {
                $compass.Heading = [double]::NaN
                $directionHint.Text = "Heading unclear - center $($guide.Sector)"
            }
        }
        $rowTop = 58
        foreach ($sector in $hudRows.Keys) {
            $row = $hudRows[$sector]
            $visible = $showHud -and $hudAvailable.ContainsKey($sector)
            $row.Arrow.Visible = $visible -and $headingReady
            $row.Icon.Visible = $visible
            $row.Label.Visible = $visible
            if (!$visible) { continue }
            $row.Arrow.Heading = $heading
            $row.Arrow.Location = [Drawing.Point]::new(10, $rowTop)
            $iconX = if ($headingReady) { 53 } else { 12 }
            $row.Icon.Location = [Drawing.Point]::new($iconX, $rowTop)
            $row.Label.Location = [Drawing.Point]::new(($iconX + 49), ($rowTop + 12))
            $row.Label.Text = "$($hudAvailable[$sector]) - $($sectors[$sector])"
            $rowTop += 43
        }
        $overlay.Height = if ($showDirection) { 111 } else { $rowTop }
        if (!$overlay.Visible) { $overlay.Show() }
    } catch {
        $markerWindow.Hide()
        $overlay.Hide()
    }
})

try {
    $timer.Start()
    [Windows.Forms.Application]::Run($app)
} finally {
    Set-HudSectors '' $null
    $timer.Dispose()
    $tray.Dispose()
    $menu.Dispose()
    $markerWindow.Dispose()
    $overlay.Dispose()
    $app.Dispose()
    $instance.ReleaseMutex()
    $instance.Dispose()
}
