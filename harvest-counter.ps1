param(
    [string]$LogPath = (Join-Path $env:LOCALAPPDATA 'M2Development\Saved\Logs\M2Development.log'),
    [string]$GuideResource,
    [ValidateSet('N', 'E', 'S', 'W')][string]$GuideSector,
    [switch]$HudOnly,
    [switch]$InspectLog
)

$ErrorActionPreference = 'Stop'
$deedMap = '/Game/Otherdeeds/Maps/Otherdeed_P'
$mapLoaded = 'UEngine::LoadMap Load map complete '
$browseStarted = 'UEngine::Browse Started Browse:'
$hpPattern = [regex]'LogResourceHarvestPoint: \[(?<node>[^\]]+)\] HP Update \(current = (?<hp>-?\d+), harvestable = (?<ready>true|false)\)'
$readyPattern = [regex]'LogResourceHarvestPoint: \[(?<node>[^\]]+)\] Harvestable updated \(Harvestable=(?<ready>true|false)'
$resourcePattern = [regex]'RHP_(?<resource>.+?)_C_\d+$'
# Actor class names can differ from the resource names on the deed card and in metadata.
$resourceAliases = @{
    BoneStone = 'Bonestone'
    KinsoulStone = 'Kinsoul'
    LusterStone = 'Luster'
    NetherRoot = 'Nether'
    'OblivionStone Simple' = 'Oblivion'
    PsychosilkRoot = 'Psychosilk'
}
$deedHeartbeatPattern = [regex]'"OtherdeedId":\s*"(?<id>[0-9]{1,6})".*?"MapName":\s*"Otherdeed_P"'
$chestPattern = [regex]'Registered MorpheusActor class BPM_OTHD_RewardChest_C\s+\(|BPM_OTHD_RewardChest\.BPM_OTHD_RewardChest_C:Check Chest Claimed Status\b'
$landingTimestamp = [regex]'^\[(?<utc>\d{4}\.\d{2}\.\d{2}-\d{2}\.\d{2}\.\d{2}):'

function Get-ResourceName([string]$name) {
    $name = $name.Replace('_', ' ')
    if ($resourceAliases.ContainsKey($name)) { return $resourceAliases[$name] }
    return $name
}

function New-LogState {
    @{
        Offset = [long]0
        Created = [DateTime]::MinValue
        Remainder = ''
        OnDeed = $false
        Landing = 0
        DeedId = ''
        ChestDetected = $false
        VisitStarted = ''
        Nodes = @{}
    }
}

function Read-HarvestLog($state, [string]$path, $visits = $null) {
    $file = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
    if (!$file) {
        $state.OnDeed = $false
        $state.DeedId = ''
        $state.ChestDetected = $false
        return
    }

    if ($state.Created -ne $file.CreationTimeUtc -or $file.Length -lt $state.Offset) {
        $state.Created = $file.CreationTimeUtc
        $state.Offset = 0
        $state.Remainder = ''
        $state.OnDeed = $false
        $state.DeedId = ''
        $state.ChestDetected = $false
        $state.Nodes.Clear()
    }
    if ($file.Length -eq $state.Offset) { return }

    # Leave room for long-running sessions while keeping an initial read bounded.
    $limit = 8MB
    if ($file.Length - $state.Offset -gt $limit) {
        $state.Offset = $file.Length - $limit
        $state.Remainder = ''
        $state.OnDeed = $false
        $state.DeedId = ''
        $state.ChestDetected = $false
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
            $state.DeedId = ''
            $state.ChestDetected = $false
            if ($state.OnDeed) {
                $state.Landing++
                $state.VisitStarted = $landingTimestamp.Match($line).Groups['utc'].Value
            }
            $state.Nodes.Clear()
            continue
        }
        if ($state.OnDeed -and $line.Contains($browseStarted)) {
            $state.OnDeed = $false
            $state.DeedId = ''
            $state.ChestDetected = $false
            $state.Nodes.Clear()
            continue
        }
        if (!$state.OnDeed) { continue }
        $chestSeen = !$state.ChestDetected -and $line.Contains('BPM_OTHD_RewardChest') -and $chestPattern.IsMatch($line)
        if ($chestSeen) {
            $state.ChestDetected = $true
        }
        $deedIdentified = $false
        if ($line.Contains('ANALYTICS EVENT - Heartbeat_player')) {
            $match = $deedHeartbeatPattern.Match($line)
            if ($match.Success -and $state.DeedId -ne $match.Groups['id'].Value) {
                $state.DeedId = $match.Groups['id'].Value
                $deedIdentified = $true
            }
        }
        if ($null -ne $visits -and ($deedIdentified -or $chestSeen) -and $state.DeedId -and $state.VisitStarted) {
            $visits[$state.VisitStarted] = @{ DeedId = $state.DeedId; ChestDetected = $state.ChestDetected }
        }
        if (!$line.Contains('LogResourceHarvestPoint:')) { continue }

        $hp = $hpPattern.Match($line)
        if ($hp.Success) {
            $node = $hp.Groups['node'].Value
            if ([int]$hp.Groups['hp'].Value -lt 0) {
                $state.Nodes.Remove($node)
            } else {
                $resource = Get-ResourceName $resourcePattern.Match($node).Groups['resource'].Value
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

function ConvertTo-DeedSectors($document, [string]$deedId) {
    $plot = @($document.attributes | Where-Object { $_.trait_type -ceq 'Plot' })
    if ($plot.Count -ne 1 -or [string]$plot[0].value -cne $deedId) {
        throw 'Deed metadata did not identify the requested plot.'
    }
    $names = @{ 'Northern Resource' = 'N'; 'Southern Resource' = 'S'; 'Eastern Resource' = 'E'; 'Western Resource' = 'W' }
    $mapped = @{}
    foreach ($trait in $document.attributes) {
        $type = [string]$trait.trait_type
        if (!$names.ContainsKey($type) -or $trait.value -isnot [string] -or !$trait.value.Trim()) { continue }
        $sector = $names[$type]
        if ($mapped.ContainsKey($sector)) { throw 'Deed metadata contains duplicate sector traits.' }
        $mapped[$sector] = Get-ResourceName $trait.value.Trim()
    }
    return $mapped
}

function Update-DeedMetadata([string]$deedId) {
    if ($metadata.Task -and $metadata.Task.IsCompleted) {
        try {
            $payload = $metadata.Task.GetAwaiter().GetResult() | ConvertFrom-Json
            $metadata.Cache[$metadata.RequestedId] = ConvertTo-DeedSectors $payload $metadata.RequestedId
        } catch {
            # A failed lookup leaves the live HUD and manual selection available.
        } finally {
            $metadata.Task = $null
            $metadata.RequestedId = ''
        }
    }
    if (!$deedId -or $metadata.Task -or $metadata.Cache.ContainsKey($deedId)) { return }
    $now = [DateTime]::UtcNow
    if ($metadata.RetryAt.ContainsKey($deedId) -and $now -lt $metadata.RetryAt[$deedId]) { return }
    $metadata.RetryAt[$deedId] = $now.AddSeconds(30)
    $metadata.RequestedId = $deedId
    $metadata.Task = $metadata.Client.GetStringAsync("https://api.otherside.xyz/lands/$deedId")
}

function Add-DeedResources($available, $hudBindings, $deedSectors, $ready) {
    if (!$deedSectors) { return }
    $matchedResources = @($hudBindings.Values)
    foreach ($sector in $deedSectors.Keys) {
        $resource = $deedSectors[$sector]
        if (!$hudBindings.ContainsKey($sector) -and $resource -notin $matchedResources -and $ready.ContainsKey($resource)) {
            $available[$sector] = $resource
        }
    }
}

function Read-ResourceIcons([string]$path, $destination) {
    if (!(Test-Path -LiteralPath $path)) { return }
    try {
        $document = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        foreach ($entry in $document.PSObject.Properties) {
            if ($entry.Value -is [string] -and $entry.Value -match '^[A-Za-z0-9+/]{576}$') {
                $destination[(Get-ResourceName $entry.Name)] = $entry.Value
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
        DeedId = $logState.DeedId
        ChestDetected = $logState.ChestDetected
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
Add-Type -AssemblyName System.Net.Http
. (Join-Path $PSScriptRoot 'chest-tracker.ps1')
Add-Type -ReferencedAssemblies System.Drawing -Path (Join-Path $PSScriptRoot 'compass-reader.cs')
Add-Type -ReferencedAssemblies System.Drawing -Path (Join-Path $PSScriptRoot 'resource-marker.cs')
Add-Type -ReferencedAssemblies System.Drawing -Path (Join-Path $PSScriptRoot 'resource-hud.cs')
$learnedIconPath = Join-Path $env:LOCALAPPDATA 'DriftHarvestCounter/resource-icons.json'
$learnedIcons = @{}
$knownIcons = @{}
Read-ResourceIcons (Join-Path $PSScriptRoot 'resource-icons.json') $knownIcons
Read-ResourceIcons $learnedIconPath $learnedIcons
foreach ($resource in $learnedIcons.Keys) { $knownIcons[$resource] = $learnedIcons[$resource] }
$metadata = @{
    Client = [Net.Http.HttpClient]::new()
    Cache = @{}
    RetryAt = @{}
    Task = $null
    RequestedId = ''
}
$metadata.Client.Timeout = [TimeSpan]::FromSeconds(6)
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

public sealed class DriftGuideRow
{
    public readonly string Title;
    public readonly string Detail;
    public readonly string Direction;
    public readonly double Bearing;
    public readonly Image Icon;

    public DriftGuideRow(string title, string detail, string direction, double bearing, Image icon)
    {
        Title = title;
        Detail = detail;
        Direction = direction;
        Bearing = bearing;
        Icon = icon;
    }

    public static double BearingFor(string sector)
    {
        int index = Array.IndexOf(new[] { "N", "E", "S", "W" }, sector);
        return index < 0 ? Double.NaN : index * 90.0;
    }

    public bool SameContent(DriftGuideRow other)
    {
        return Title == other.Title && Detail == other.Detail && Direction == other.Direction &&
            Bearing.Equals(other.Bearing) && ReferenceEquals(Icon, other.Icon);
    }
}

public sealed class DriftHarvestPanel : Control
{
    public const int ReferenceWidth = 460;
    private const int HeaderHeight = 42;
    private const int RowHeight = 42;
    private static readonly Color Surface = Color.FromArgb(25, 22, 48);
    private static readonly Color Card = Color.FromArgb(37, 32, 65);
    private static readonly Color Border = Color.FromArgb(83, 72, 122);
    private static readonly Color Ink = Color.FromArgb(246, 242, 255);
    private static readonly Color Secondary = Color.FromArgb(193, 181, 230);
    private static readonly Color Accent = Color.FromArgb(188, 203, 255);

    private static readonly Font CountFont = new Font("Segoe UI", 19, FontStyle.Bold, GraphicsUnit.Pixel);
    private static readonly Font ResourceFont = new Font("Segoe UI", 14, FontStyle.Bold, GraphicsUnit.Pixel);
    private static readonly Font CaptionFont = new Font("Segoe UI", 12, FontStyle.Regular, GraphicsUnit.Pixel);
    private static readonly Font DirectionFont = new Font("Segoe UI", 11, FontStyle.Bold, GraphicsUnit.Pixel);

    private string count = "";
    private string caption = "";
    private string chest = "";
    private double heading = Double.NaN;
    private DriftGuideRow[] rows = new DriftGuideRow[0];

    public DriftHarvestPanel()
    {
        DoubleBuffered = true;
        SetStyle(ControlStyles.ResizeRedraw, true);
        BackColor = Surface;
    }

    public int LayoutHeight {
        get { return HeaderHeight + (chest.Length == 0 ? 0 : RowHeight) + (rows.Length == 0 ? 0 : ((rows.Length + 1) / 2) * RowHeight + 6); }
    }

    public void SetContent(string newCount, string newCaption, DriftGuideRow[] newRows, double newHeading, string newChest)
    {
        bool changed = count != newCount || caption != newCaption || !heading.Equals(newHeading) ||
            rows.Length != newRows.Length || chest != newChest;
        if (!changed) {
            for (int i = 0; i < rows.Length; i++) {
                if (!rows[i].SameContent(newRows[i])) { changed = true; break; }
            }
        }
        if (!changed) return;
        count = newCount;
        caption = newCaption;
        chest = newChest;
        rows = newRows;
        heading = newHeading;
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs args)
    {
        base.OnPaint(args);
        Graphics graphics = args.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
        graphics.ScaleTransform(Width / (float)ReferenceWidth, Height / (float)LayoutHeight);

        using (GraphicsPath outline = RoundRect(new RectangleF(.5f, .5f, ReferenceWidth - 1, LayoutHeight - 1), 10))
        using (Pen border = new Pen(Border)) {
            graphics.DrawPath(border, outline);
        }
        using (SolidBrush accent = new SolidBrush(Accent)) {
            graphics.FillRectangle(accent, 12, 12, 3, 18);
        }
        DrawText(graphics, count, CountFont, Ink, new RectangleF(24, 0, 194, HeaderHeight));
        DrawText(graphics, caption, CaptionFont, Secondary, new RectangleF(218, 1, 228, HeaderHeight), StringAlignment.Far);

        int rowStart = HeaderHeight;
        if (chest.Length > 0) {
            using (GraphicsPath shape = RoundRect(new RectangleF(12, rowStart, 436, 34), 6))
            using (SolidBrush fill = new SolidBrush(Card)) graphics.FillPath(fill, shape);
            DrawText(graphics, chest, ResourceFont, Color.FromArgb(255, 216, 153), new RectangleF(24, rowStart, 412, 34));
            rowStart += RowHeight;
        }
        int columns = rows.Length > 1 ? 2 : 1;
        float rowWidth = columns == 1 ? 436f : 214f;
        for (int i = 0; i < rows.Length; i++) {
            float x = 12 + (i % columns) * (rowWidth + 8);
            float y = rowStart + (i / columns) * RowHeight;
            DrawRow(graphics, rows[i], new RectangleF(x, y, rowWidth, 36));
        }
    }

    private void DrawRow(Graphics graphics, DriftGuideRow row, RectangleF bounds)
    {
        using (GraphicsPath shape = RoundRect(bounds, 6))
        using (SolidBrush fill = new SolidBrush(Card)) graphics.FillPath(fill, shape);

        float cursor = bounds.Left + 8;
        if (!Double.IsNaN(heading) && !Double.IsNaN(row.Bearing)) {
            DrawArrow(graphics, cursor + 12, bounds.Top + 18, (float)(row.Bearing - heading));
            cursor += 30;
        }
        if (row.Icon != null) {
            graphics.DrawImage(row.Icon, new RectangleF(cursor, bounds.Top + 3, 28, 30));
            cursor += 34;
        }

        float right = bounds.Right - 8;
        if (!String.IsNullOrEmpty(row.Direction)) {
            RectangleF pill = new RectangleF(right - 49, bounds.Top + 8, 49, 20);
            using (GraphicsPath shape = RoundRect(pill, 5))
            using (SolidBrush fill = new SolidBrush(Surface)) graphics.FillPath(fill, shape);
            DrawText(graphics, row.Direction, DirectionFont, Accent, pill, StringAlignment.Center);
            right = pill.Left - 7;
        }
        float textWidth = Math.Max(1, right - cursor);
        if (String.IsNullOrEmpty(row.Detail)) {
            DrawText(graphics, row.Title, ResourceFont, Ink, new RectangleF(cursor, bounds.Top, textWidth, bounds.Height));
        } else {
            DrawText(graphics, row.Title, ResourceFont, Ink, new RectangleF(cursor, bounds.Top + 2, textWidth, 17));
            DrawText(graphics, row.Detail, CaptionFont, Secondary, new RectangleF(cursor, bounds.Top + 19, textWidth, 15));
        }
    }

    private static void DrawArrow(Graphics graphics, float x, float y, float angle)
    {
        using (Pen rim = new Pen(Border))
        using (SolidBrush fill = new SolidBrush(Accent)) {
            graphics.DrawEllipse(rim, x - 11, y - 11, 22, 22);
            GraphicsState state = graphics.Save();
            graphics.TranslateTransform(x, y);
            graphics.RotateTransform(angle);
            graphics.FillPolygon(fill, new[] {
                new PointF(0, -8), new PointF(5, 4), new PointF(0, 1), new PointF(-5, 4)
            });
            graphics.Restore(state);
        }
    }

    private static void DrawText(Graphics graphics, string text, Font font, Color color, RectangleF bounds,
                                 StringAlignment alignment = StringAlignment.Near)
    {
        using (StringFormat format = new StringFormat { Alignment = alignment, LineAlignment = StringAlignment.Center,
            Trimming = StringTrimming.EllipsisCharacter, FormatFlags = StringFormatFlags.NoWrap })
        using (SolidBrush brush = new SolidBrush(color)) graphics.DrawString(text, font, brush, bounds, format);
    }

    public static GraphicsPath RoundRect(RectangleF rectangle, float radius)
    {
        float diameter = radius * 2;
        GraphicsPath path = new GraphicsPath();
        path.AddArc(rectangle.Left, rectangle.Top, diameter, diameter, 180, 90);
        path.AddArc(rectangle.Right - diameter, rectangle.Top, diameter, diameter, 270, 90);
        path.AddArc(rectangle.Right - diameter, rectangle.Bottom - diameter, diameter, diameter, 0, 90);
        path.AddArc(rectangle.Left, rectangle.Bottom - diameter, diameter, diameter, 90, 90);
        path.CloseFigure();
        return path;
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
$overlay.Opacity = 0.96
$panel = [DriftHarvestPanel]::new()
$panel.Dock = 'Fill'
$overlay.BackColor = $panel.BackColor
$overlay.Controls.Add($panel)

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
$hudIcons = @{}

function Set-HudSectors([string]$occupied, $frame) {
    $guide.HudSignatures.Clear()
    foreach ($image in $hudIcons.Values) { $image.Dispose() }
    $hudIcons.Clear()
    foreach ($sector in $sectors.Keys) {
        if (!$occupied.Contains($sector)) { continue }
        $hudIcons[$sector] = $frame.CopyIcon($sector)
        $guide.HudSignatures[$sector] = $frame.ReadSignature($sector)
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
    DeedHudVisible = $false
    HudSectors = ''
    HudSignatures = @{}
    HudPending = $null
}
$app = [Windows.Forms.ApplicationContext]::new()
$menu = [Windows.Forms.ContextMenuStrip]::new()
$chestHandler = [Net.Http.HttpClientHandler]::new()
$chestHandler.UseCookies = $false
$chestClient = [Net.Http.HttpClient]::new($chestHandler)
$chestClient.Timeout = [TimeSpan]::FromSeconds(8)
$chestClient.DefaultRequestHeaders.Accept.ParseAdd('application/json')
$chests = New-ChestTracker (Join-Path $env:LOCALAPPDATA 'DriftHarvestCounter/chest-tracker.json')
$trackerItem = $menu.Items.Add('Open Chest Tracker')
$trackerItem.Add_Click({ Show-ChestTracker })
$openedItem = $menu.Items.Add('Mark chest on this deed opened')
$openedItem.Add_Click({
    if ($openedItem.Tag -eq $logState.DeedId -and $logState.OnDeed -and $guide.DeedHudVisible) {
        [void](Set-ChestsOpened @($logState.DeedId) $true)
    }
})
$menu.Add_Opening({
    $openedItem.Tag = $logState.DeedId
    $openedItem.Enabled = $guide.DeedHudVisible -and $logState.OnDeed -and $logState.DeedId -and
        !$chests.Opened.ContainsKey($logState.DeedId) -and
        ($logState.ChestDetected -or $chests.Detected.ContainsKey($logState.DeedId) -or $chests.Active.ContainsKey($logState.DeedId))
})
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
                if ($sender.Tag.Landing -ne $logState.Landing -or !$logState.OnDeed -or !$guide.DeedHudVisible) { return }
                $guide.Resource = $sender.Tag.Resource
                $guide.Sector = $sender.Tag.Sector
                $guide.AutoHud = $true
                Remember-HudResource $sender.Tag.Resource $sender.Tag.Sector
            })
        }
    }
    $targetMenu.Enabled = $logState.OnDeed -and $guide.DeedHudVisible -and $targetMenu.DropDownItems.Count -gt 0
})
$autoItem = $menu.Items.Add('Show all harvestable HUD sectors')
$autoItem.Add_Click({ $guide.Resource = ''; $guide.Sector = ''; $guide.AutoHud = $true })
$clearItem = $menu.Items.Add('Clear sector arrows for this deed')
$clearItem.Add_Click({ $guide.Resource = ''; $guide.Sector = ''; $guide.AutoHud = $false })
$useMetadata = [Windows.Forms.ToolStripMenuItem]$menu.Items.Add('Find missing sectors from deed metadata')
$useMetadata.CheckOnClick = $true
$useMetadata.Checked = !$HudOnly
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
        Update-ChestReports
        $visits = @{}
        Read-HarvestLog $logState $LogPath $visits
        Add-ChestVisits $visits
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

        if (!$logState.OnDeed -or $logState.Landing -ne $guide.Landing) {
            $guide.Landing = $logState.Landing
            $guide.Resource = ''
            $guide.Sector = ''
            $guide.Heading = [double]::NaN
            $guide.Marker = [Drawing.Point]::Empty
            $guide.LastSeenAt = [DateTime]::MinValue
            $guide.LastReady = ''
            $guide.AutoHud = $true
            $guide.DeedHudVisible = $false
            $guide.HudPending = $null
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
            $guide.Resource = Get-ResourceName $GuideResource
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
        if ($rect.Right -le 0 -or $rect.Bottom -le 0) {
            $markerWindow.Hide()
            $overlay.Hide()
            return
        }
        # Orbit can cover the live deed without unloading its map. The card is
        # the second signal that the player is actually looking at the deed.
        $area = [Drawing.Rectangle]::new($origin.X, $origin.Y, $rect.Right, $rect.Bottom)
        $hudFrame = $null
        if ($validBounds) {
            try { $hudFrame = [DriftResourceHud]::ReadScreen($area) } catch {}
        }
        if (!$hudFrame) {
            $guide.DeedHudVisible = $false
            $guide.HudPending = $null
            $guide.Heading = [double]::NaN
            $guide.Marker = [Drawing.Point]::Empty
            $guide.LastSeenAt = [DateTime]::MinValue
            if ($guide.HudSectors) { Set-HudSectors '' $null }
            $markerWindow.Hide()
            $overlay.Hide()
            return
        }
        $guide.DeedHudVisible = $true
        try {
            $occupied = $hudFrame.OccupiedSectors
            if ($occupied -ceq $guide.HudPending -and $occupied -cne $guide.HudSectors) {
                Set-HudSectors $occupied $hudFrame
            }
            $guide.HudPending = $occupied
        } finally {
            $hudFrame.Dispose()
        }

        $harvestable = Count-Harvestable $logState
        $now = [DateTime]::UtcNow
        $sectorSelected = $guide.Resource -ne '' -and $guide.Ready.ContainsKey($guide.Resource)
        $readyState = ($guide.Ready.Keys | Sort-Object | ForEach-Object { "$_=$($guide.Ready[$_])" }) -join '|'
        if ($readyState -cne $guide.LastReady -or !$showMarkers.Checked) {
            $guide.LastSeenAt = [DateTime]::MinValue
        }
        $guide.LastReady = $readyState
        if ($logState.Nodes.Count) {
            $countText = "$harvestable harvestable"
            $captionText = "$($logState.Nodes.Count) nodes observed"
        } else {
            $countText = 'Reading nodes...'
            $captionText = 'Waiting for the game log'
        }
        if ($showMarkers.Checked -and $harvestable -gt 0) {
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
            if ($markerWindow.Visible) { $captionText = 'Visible resource marker' }
        } else {
            $guide.Marker = [Drawing.Point]::Empty
            $markerWindow.Hide()
        }
        $available = @{}
        $hudBindings = @{}
        if ($guide.AutoHud -and !$sectorSelected -and $harvestable -gt 0) {
            $observedResources = @($logState.Nodes.Values | ForEach-Object { $_.Resource } | Where-Object { $_ } | Sort-Object -Unique)
            $hudBindings = Resolve-HudResources $guide.HudSignatures $knownIcons $observedResources
            $available = Get-AvailableHudResources $hudBindings $guide.Ready
            $unmapped = @($guide.Ready.Keys | Where-Object { $_ -notin $available.Values })
            if ($unmapped.Count -and $useMetadata.Checked) {
                Update-DeedMetadata $logState.DeedId
                if ($logState.DeedId -and $metadata.Cache.ContainsKey($logState.DeedId)) {
                    Add-DeedResources $available $hudBindings $metadata.Cache[$logState.DeedId] $guide.Ready
                }
            }
            if (!$available.Count -and !$markerWindow.Visible) {
                $captionText = if (!$useMetadata.Checked) {
                    'No direction in the deed HUD'
                } elseif (!$logState.DeedId) {
                    'Waiting for the deed ID'
                } elseif ($metadata.Task -and $metadata.RequestedId -eq $logState.DeedId) {
                    'Looking up deed sectors'
                } else {
                    'Resource direction unavailable'
                }
            }
        }
        $hudSelected = $available.Count -gt 0
        $remembered = ($now - $guide.LastSeenAt).TotalSeconds -le 8
        $heading = [double]::NaN
        if ($sectorSelected -or $hudSelected -or $markerWindow.Visible -or $remembered) {
            try {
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
        $rows = [Collections.Generic.List[DriftGuideRow]]::new()
        if ($showLastSeen) {
            $rows.Add([DriftGuideRow]::new('Last seen marker', 'Heading from last sighting', '',
                $guide.LastSeenBearing, $null))
        } elseif ($showSector) {
            $rows.Add([DriftGuideRow]::new($guide.Resource, '', $sectors[$guide.Sector],
                [DriftGuideRow]::BearingFor($guide.Sector), $null))
        } elseif (!$markerWindow.Visible -and $hudSelected) {
            foreach ($sector in $sectors.Keys) {
                if (!$available.ContainsKey($sector)) { continue }
                $icon = if ($hudBindings.ContainsKey($sector)) { $hudIcons[$sector] } else { $null }
                $rows.Add([DriftGuideRow]::new($available[$sector], '', $sectors[$sector],
                    [DriftGuideRow]::BearingFor($sector), $icon))
            }
        }
        $displayHeading = if ($headingReady) { $heading } else { [double]::NaN }
        $chestText = Get-ChestLandingText $logState
        $panel.SetContent($countText, $captionText, $rows.ToArray(), $displayHeading, $chestText)

        $card = [DriftResourceHud]::DeedCardBounds([Drawing.Size]::new($rect.Right, $rect.Bottom))
        $scale = $card.Width / [double][DriftHarvestPanel]::ReferenceWidth
        $height = [Math]::Max(1, [int][Math]::Round($panel.LayoutHeight * $scale))
        $gap = [int][Math]::Round(10 * $scale)
        $bounds = [Drawing.Rectangle]::new($origin.X + $card.X, $origin.Y + $card.Y - $gap - $height,
            [Math]::Max(1, $card.Width), $height)
        if ($overlay.Bounds -ne $bounds) {
            $resized = $overlay.Size -ne $bounds.Size
            $overlay.Bounds = $bounds
            if ($resized -or !$overlay.Region) {
                $radius = [single][Math]::Max(1, 10 * $scale)
                $outline = [DriftHarvestPanel]::RoundRect(
                    [Drawing.RectangleF]::new(0, 0, $bounds.Width, $bounds.Height), $radius)
                try {
                    $oldRegion = $overlay.Region
                    $overlay.Region = [Drawing.Region]::new($outline)
                    if ($oldRegion) { $oldRegion.Dispose() }
                } finally {
                    $outline.Dispose()
                }
            }
        }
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
    $metadata.Client.Dispose()
    $chestClient.Dispose()
    $instance.ReleaseMutex()
    $instance.Dispose()
}
