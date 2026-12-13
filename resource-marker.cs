using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public static class DriftResourceMarker
{
    private sealed class Candidate
    {
        public int X;
        public int Y;
        public int Score;
    }

    private static readonly double[] Radii = { 4.5, 5, 5.5, 6, 6.5 };
    private static readonly Point[][] Rings = BuildRings();
    private static readonly Point[] Interior = {
        Point.Empty, new Point(0, 2), new Point(0, -2), new Point(2, 0), new Point(-2, 0),
        new Point(2, 2), new Point(2, -2), new Point(-2, 2), new Point(-2, -2)
    };

    public static Point ReadScreen(Rectangle game)
    {
        Rectangle region = SearchRegion(game.Size);
        using (Bitmap crop = new Bitmap(region.Width, region.Height, PixelFormat.Format32bppArgb)) {
            using (Graphics graphics = Graphics.FromImage(crop))
                graphics.CopyFromScreen(game.X + region.X, game.Y + region.Y, 0, 0, region.Size);
            return ReadCrop(crop, region, game.Height);
        }
    }

    public static Point ReadImage(Bitmap frame)
    {
        Rectangle region = SearchRegion(frame.Size);
        using (Bitmap crop = frame.Clone(region, PixelFormat.Format32bppArgb))
            return ReadCrop(crop, region, frame.Height);
    }

    private static Rectangle SearchRegion(Size viewport)
    {
        return Rectangle.FromLTRB((int)(viewport.Width * .10), (int)(viewport.Height * .16),
            (int)(viewport.Width * .90), (int)(viewport.Height * .82));
    }

    private static Point ReadCrop(Bitmap source, Rectangle region, int gameHeight)
    {
        double scale = 1060.0 / gameHeight;
        int width = (int)Math.Round(source.Width * scale);
        int height = (int)Math.Round(source.Height * scale);
        using (Bitmap crop = new Bitmap(width, height, PixelFormat.Format32bppArgb)) {
            using (Graphics graphics = Graphics.FromImage(crop)) {
                graphics.InterpolationMode = InterpolationMode.Bilinear;
                graphics.DrawImage(source, new Rectangle(0, 0, width, height),
                    new Rectangle(0, 0, source.Width, source.Height), GraphicsUnit.Pixel);
            }
            byte[] pixels;
            BitmapData data = crop.LockBits(new Rectangle(0, 0, width, height), ImageLockMode.ReadOnly, crop.PixelFormat);
            try {
                pixels = new byte[data.Stride * height];
                Marshal.Copy(data.Scan0, pixels, 0, pixels.Length);
            } finally {
                crop.UnlockBits(data);
            }
            byte[] mask = new byte[width * height];
            for (int i = 0; i < mask.Length; i++) {
                int k = i * 4;
                int lo = Math.Min(pixels[k], Math.Min(pixels[k + 1], pixels[k + 2]));
                int hi = Math.Max(pixels[k], Math.Max(pixels[k + 1], pixels[k + 2]));
                if (lo > 177 && hi - lo < 60) mask[i] = 1;
            }
            Candidate marker = MatchRing(mask, width, height);
            if (marker == null) return Point.Empty;
            return new Point(region.X + (int)Math.Round(marker.X / scale),
                region.Y + (int)Math.Round(marker.Y / scale));
        }
    }

    private static Candidate MatchRing(byte[] mask, int width, int height)
    {
        List<Candidate> found = new List<Candidate>();
        for (int y = 8; y < height - 8; y++) {
            for (int x = 8; x < width - 8; x++) {
                int center = y * width + x;
                if (mask[center] != 0) continue;
                int cross = 0;
                // Reject candidates without bright edges on at least three sides.
                if ((mask[center + 4] | mask[center + 5] | mask[center + 6] | mask[center + 7]) != 0) cross++;
                if ((mask[center - 4] | mask[center - 5] | mask[center - 6] | mask[center - 7]) != 0) cross++;
                if ((mask[center + 4 * width] | mask[center + 5 * width] | mask[center + 6 * width] | mask[center + 7 * width]) != 0) cross++;
                if ((mask[center - 4 * width] | mask[center - 5 * width] | mask[center - 6 * width] | mask[center - 7 * width]) != 0) cross++;
                if (cross < 3) continue;
                int inside = 0;
                foreach (Point p in Interior) inside += mask[center + p.Y * width + p.X];
                if (inside > 1) continue;
                int best = 0;
                foreach (Point[] ring in Rings) {
                    int score = 0;
                    foreach (Point p in ring) score += mask[center + p.Y * width + p.X];
                    best = Math.Max(score, best);
                }
                if (best < 19) continue;
                Candidate existing = found.Find(p => (p.X - x) * (p.X - x) + (p.Y - y) * (p.Y - y) <= 100);
                if (existing != null && existing.Score >= best) continue;
                if (existing == null) { existing = new Candidate(); found.Add(existing); }
                existing.X = x;
                existing.Y = y;
                existing.Score = best;
            }
        }
        // A white circle is a visual candidate. Avoid choosing among ambiguous matches.
        return found.Count == 1 ? found[0] : null;
    }

    private static Point[][] BuildRings()
    {
        Point[][] rings = new Point[Radii.Length][];
        for (int r = 0; r < Radii.Length; r++) {
            rings[r] = new Point[24];
            for (int i = 0; i < rings[r].Length; i++) {
                double angle = i * Math.PI / 12;
                rings[r][i] = new Point((int)Math.Round(Radii[r] * Math.Cos(angle)),
                    (int)Math.Round(Radii[r] * Math.Sin(angle)));
            }
        }
        return rings;
    }
}
