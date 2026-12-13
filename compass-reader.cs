using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public static class DriftCompassReader
{
    private const int BandWidth = 900;
    private const int BandHeight = 44;
    private const int BandTop = 26;

    private static readonly string[][] Glyphs = {
        new[] { "##....#.", "####..##", "#.###.##", "#..#####", "#...###.", "#....##.", "#.....##", "#.....##" },
        new[] { "#######.", "#######.", "#.......", "#######.", ".######.", "#.......", "##......", "########" },
        new[] { "#######.", "#######.", "#.......", "#####...", "#######.", "......##", "......##", "#######." },
        new[] { "#.......##", "#.......##", "#.......##", "#..####.##", "#..####.##", "#..#.##.##", "####.##.##", "####..####" },
    };

    private static readonly int[][] Directions = {
        new[] { 0 }, new[] { 0, 1 }, new[] { 1 }, new[] { 2, 1 },
        new[] { 2 }, new[] { 2, 3 }, new[] { 3 }, new[] { 0, 3 },
    };
    private static readonly List<Template> Templates = BuildTemplates();

    private sealed class Template
    {
        public int Direction;
        public int Width;
        public int Height;
        public int[] Ink;
        public int[] Empty;
    }

    private sealed class Mark
    {
        public double X;
        public double Y;
        public int Direction;
        public double Score;
    }

    // The compass is centered at the top of the game client. Read only that band.
    public static double ReadScreen(Rectangle game)
    {
        if (game.Width < 640 || game.Height < 480) return Double.NaN;
        Rectangle bounds = BandBounds(game.Size);
        bounds.Offset(game.Location);
        using (Bitmap capture = new Bitmap(bounds.Width, bounds.Height))
        using (Graphics graphics = Graphics.FromImage(capture)) {
            graphics.CopyFromScreen(bounds.Location, Point.Empty, bounds.Size);
            return ReadBand(capture, new Rectangle(Point.Empty, capture.Size));
        }
    }

    public static double ReadImage(Bitmap frame)
    {
        return ReadBand(frame, BandBounds(frame.Size));
    }

    private static Rectangle BandBounds(Size size)
    {
        double scale = Math.Min(size.Height / 1080.0, size.Width / 1600.0);
        int width = (int)Math.Round(BandWidth * scale);
        return new Rectangle((size.Width - width) / 2, (int)Math.Round(BandTop * scale),
                             width, (int)Math.Round(BandHeight * scale));
    }

    private static double ReadBand(Bitmap image, Rectangle bounds)
    {
        using (Bitmap band = new Bitmap(BandWidth, BandHeight, PixelFormat.Format32bppArgb)) {
            using (Graphics graphics = Graphics.FromImage(band)) {
                graphics.InterpolationMode = InterpolationMode.Bilinear;
                graphics.DrawImage(image, new Rectangle(0, 0, BandWidth, BandHeight), bounds, GraphicsUnit.Pixel);
            }
            byte[] pixels;
            BitmapData data = band.LockBits(new Rectangle(0, 0, BandWidth, BandHeight), ImageLockMode.ReadOnly, band.PixelFormat);
            try {
                pixels = new byte[data.Stride * BandHeight];
                Marshal.Copy(data.Scan0, pixels, 0, pixels.Length);
            } finally {
                band.UnlockBits(data);
            }

            List<Mark> marks = new List<Mark>();
            foreach (int cutoff in new[] { 82, 115, 155 }) {
                byte[] mask = new byte[BandWidth * BandHeight];
                for (int i = 0; i < mask.Length; i++) {
                    int at = i * 4;
                    int low = Math.Min(pixels[at], Math.Min(pixels[at + 1], pixels[at + 2]));
                    int high = Math.Max(pixels[at], Math.Max(pixels[at + 1], pixels[at + 2]));
                    if (low >= cutoff && high - low <= 67) mask[i] = 1;
                }
                FindMarks(mask, marks);
            }
            double best = 0;
            double heading = Double.NaN;
            foreach (Mark left in marks) {
                foreach (Mark right in marks) {
                    double spacing = right.X - left.X;
                    if (spacing < 278 || spacing > 364 || Math.Abs(left.Y - right.Y) > 6 ||
                        (left.Direction + 1) % 8 != right.Direction) continue;
                    double score = left.Score + right.Score - Math.Abs(spacing - 320) / 350.0;
                    if (score <= best) continue;
                    best = score;
                    heading = (left.Direction * 45 + (BandWidth / 2.0 - left.X) * 45 / spacing + 360) % 360;
                }
            }
            if (best >= 1.52) return heading;

            // A label can fade or be covered by a waypoint. Require the
            // compass tick grid to support the position of a lone label.
            Mark anchor = null;
            double anchorScore = 0;
            foreach (Mark mark in marks) {
                double offset = Math.Abs(mark.X - BandWidth / 2.0);
                if (offset > 235 || mark.Score < .78 || !HasTickGrid(pixels, mark.X)) continue;
                double score = mark.Score - offset / 2100.0;
                if (score <= anchorScore) continue;
                anchor = mark;
                anchorScore = score;
            }
            if (anchor == null) return ReadContrastHeading(pixels);
            foreach (Mark other in marks) {
                if (other.Direction == anchor.Direction || other.Score < anchor.Score - .10) continue;
                double separation = Math.Abs(other.X - anchor.X);
                if (separation < 16) return ReadContrastHeading(pixels);
                if (separation < 250 && HasTickGrid(pixels, other.X)) return ReadContrastHeading(pixels);
            }
            return (anchor.Direction * 45 + (BandWidth / 2.0 - anchor.X) * 45 / 320 + 360) % 360;
        }
    }

    private static double ReadContrastHeading(byte[] pixels)
    {
        int[] brightness = new int[BandWidth * BandHeight];
        for (int i = 0; i < brightness.Length; i++) {
            int at = i * 4;
            brightness[i] = Math.Min(pixels[at], Math.Min(pixels[at + 1], pixels[at + 2]));
        }

        // Against a bright sky, the letters can blend into the scene by color.
        // Match their local contrast and require the entire intervening tick grid.
        List<Mark> marks = new List<Mark>();
        foreach (int cutoff in new[] { 9, 15 }) {
            byte[] mask = new byte[brightness.Length];
            for (int y = 3; y < 33; y++) {
                for (int x = 3; x < BandWidth - 3; x++) {
                    int at = y * BandWidth + x;
                    int horizontal = brightness[at - 3] + brightness[at + 3];
                    int vertical = brightness[at - 3 * BandWidth] + brightness[at + 3 * BandWidth];
                    if (2 * brightness[at] - Math.Min(horizontal, vertical) >= 2 * cutoff) mask[at] = 1;
                }
            }
            FindMarks(mask, marks);
        }

        double best = 0;
        double heading = Double.NaN;
        foreach (Mark left in marks) {
            foreach (Mark right in marks) {
                double spacing = right.X - left.X;
                if (spacing < 310 || spacing > 332 || Math.Abs(left.Y - right.Y) > 4 ||
                    (left.Direction + 1) % 8 != right.Direction) continue;
                if (!HasContrastTick(brightness, left.X) || !HasContrastTick(brightness, right.X) ||
                    !HasContrastTick(brightness, left.X + spacing / 3) ||
                    !HasContrastTick(brightness, right.X - spacing / 3)) continue;
                double score = left.Score + right.Score;
                if (score <= best) continue;
                best = score;
                heading = (left.Direction * 45 + (BandWidth / 2.0 - left.X) * 45 / spacing + 360) % 360;
            }
        }
        return best >= 1.57 ? heading : Double.NaN;
    }

    private static bool HasContrastTick(int[] brightness, double center)
    {
        int tickX = (int)Math.Round(center);
        if (tickX < 10 || tickX >= BandWidth - 10) return false;
        for (int x = tickX - 5; x <= tickX + 5; x++) {
            int run = 0;
            for (int y = 29; y <= 38; y++) {
                int at = y * BandWidth + x;
                int background = Math.Max(brightness[at - 4], brightness[at + 4]);
                run = brightness[at] - background >= 9 ? run + 1 : 0;
                if (run >= 3) return true;
            }
        }
        return false;
    }

    private static bool HasTickGrid(byte[] pixels, double labelX)
    {
        int tickX = (int)Math.Round(labelX);
        if (!HasVerticalTick(pixels, tickX)) return false;
        int neighbors = 0;
        foreach (int multiple in new[] { -2, -1, 1, 2 }) {
            if (HasVerticalTick(pixels, tickX + (int)Math.Round(multiple * 320.0 / 3))) neighbors++;
        }
        return neighbors >= 2;
    }

    private static bool HasVerticalTick(byte[] pixels, int center)
    {
        if (center < 9 || center >= BandWidth - 9) return false;
        for (int x = center - 4; x <= center + 4; x++) {
            int longest = 0, run = 0;
            for (int y = 29; y <= 39; y++) {
                int p = (y * BandWidth + x) * 4;
                int low = Math.Min(pixels[p], Math.Min(pixels[p + 1], pixels[p + 2]));
                int high = Math.Max(pixels[p], Math.Max(pixels[p + 1], pixels[p + 2]));
                int left = Math.Min(pixels[p - 16], Math.Min(pixels[p - 15], pixels[p - 14]));
                int right = Math.Min(pixels[p + 16], Math.Min(pixels[p + 17], pixels[p + 18]));
                if (low >= 93 && high - low <= 90 && low - Math.Max(left, right) >= 18) {
                    longest = Math.Max(longest, ++run);
                } else {
                    run = 0;
                }
            }
            if (longest >= 3) return true;
        }
        return false;
    }

    private static void FindMarks(byte[] mask, List<Mark> marks)
    {
        foreach (Template template in Templates) {
            for (int y = 1; y < 22; y++) {
                for (int x = 3; x < BandWidth - template.Width - 3; x++) {
                    int origin = y * BandWidth + x;
                    if (mask[origin + template.Ink[0]] == 0) continue;
                    int on = 0, off = 0;
                    foreach (int pixel in template.Ink) on += mask[origin + pixel];
                    if (on < template.Ink.Length * .74) continue;
                    foreach (int pixel in template.Empty) off += mask[origin + pixel];
                    double score = (double)on / template.Ink.Length - .44 * off / template.Empty.Length;
                    if (score < .73) continue;
                    double center = x + template.Width / 2.0;
                    double middle = y + template.Height / 2.0;
                    Mark mark = marks.Find(existing => existing.Direction == template.Direction &&
                        Math.Abs(existing.X - center) <= 8 && Math.Abs(existing.Y - middle) <= 6);
                    if (mark != null && mark.Score >= score) continue;
                    if (mark == null) { mark = new Mark(); marks.Add(mark); }
                    mark.Direction = template.Direction;
                    mark.X = center;
                    mark.Y = middle;
                    mark.Score = score;
                }
            }
        }
    }

    private static List<Template> BuildTemplates()
    {
        List<Template> result = new List<Template>();
        for (int direction = 0; direction < Directions.Length; direction++) {
            foreach (int height in new[] { 8, 9, 10, 11, 12 }) {
                int[] glyphs = Directions[direction];
                int[] widths = Array.ConvertAll(glyphs, index =>
                    (int)Math.Round(Glyphs[index][0].Length * height * (glyphs.Length == 1 ? .14 : .12)));
                int width = widths[0] + (glyphs.Length == 2 ? widths[1] + 2 : 0);
                string[] rows = new string[height];
                for (int y = 0; y < height; y++) {
                    string row = "";
                    for (int i = 0; i < glyphs.Length; i++) {
                        if (i > 0) row += "..";
                        string source = Glyphs[glyphs[i]][y * 8 / height];
                        for (int x = 0; x < widths[i]; x++) row += source[x * source.Length / widths[i]];
                    }
                    rows[y] = row;
                }
                AddTemplate(result, direction, rows);
            }
        }
        // Native HUD glyphs from the 1080p compass strip, including the
        // different letter shapes and spacing used for diagonal labels.
        AddTemplate(result, 0, new[] { "####.....##", "#####....##", "##..##...##", "##...##..##",
            "##....##..#", "##.....##..", "##......##.", "##.......##", "##.......##", "##.......##", "##.......##" });
        AddTemplate(result, 1, new[] { "###.....#..#########", "####....#..##.......", "##.##...#..##.......",
            "##..##..#..###......", "##...##.....########", "##....##...#........", "##.....##..#........",
            "##......#..#########", "##......#..#########" });
        AddTemplate(result, 2, new[] { "###########", "###########", "##.........", "###........", ".###.......",
            "..#########", "...........", "##.........", "##.........", "###########", ".##########" });
        AddTemplate(result, 3, new[] { "#########..#########", "##.........##.......", "#..........##.......",
            "##.........##.......", "#########...########", ".......##..#........", ".......##..#........",
            ".......##..##....###", "#########..#########" });
        AddTemplate(result, 4, new[] { "###########", "###########", "##.........", "##.........",
            "######.....", "###########", "......#####", ".........##", ".........##",
            "###########", "###########" });
        AddTemplate(result, 5, new[] { ".########............##.", "##.........##........##.",
            "##.........##........##.", ".##........#....##...##.", "..###.#.......#####..#..",
            "......###......#..#..#..", ".......###.##.##..##..#.", ".......##...###...#####.",
            "#########..#####..####.." });
        AddTemplate(result, 6, new[] { "##...........#", "##...........#", "##...........#", "##...........#",
            "##...#####...#", "##..######...#", "##..##...#...#", "##..##...#...#", "##..##...#...#",
            "######...#####", ".#####...#####" });
        AddTemplate(result, 7, new[] { "###.....#..##........##", "####....#..##........##", "##.##...#..##........##",
            "##..##..#..##..####..##", "##...##....##.#####..##", "##....##...##.##..#..##",
            "##.....##..##.##..#..##", "##......#..#####..#####", "##......#..#####..####." });
        return result;
    }

    private static void AddTemplate(List<Template> result, int direction, string[] rows)
    {
        List<int> ink = new List<int>();
        List<int> empty = new List<int>();
        int width = rows[0].Length;
        for (int y = 0; y < rows.Length; y++) {
            for (int x = -2; x < width + 2; x++) {
                if (x >= 0 && x < width && rows[y][x] == '#') ink.Add(y * BandWidth + x);
                else empty.Add(y * BandWidth + x);
            }
        }
        result.Add(new Template { Direction = direction, Width = width, Height = rows.Length,
                                  Ink = ink.ToArray(), Empty = empty.ToArray() });
    }
}
