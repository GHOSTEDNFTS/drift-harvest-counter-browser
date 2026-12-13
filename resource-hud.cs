using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;

public sealed class DriftResourceHud : IDisposable
{
    private const int CardWidth = 480;
    private const int CardHeight = 129;
    private static readonly string[] Sectors = { "N", "S", "E", "W" };
    private readonly Bitmap card;
    public string OccupiedSectors { get; private set; }

    private DriftResourceHud(Bitmap card, string occupiedSectors)
    {
        this.card = card;
        OccupiedSectors = occupiedSectors;
    }

    public static DriftResourceHud ReadScreen(Rectangle game)
    {
        Rectangle bounds = CardBounds(game.Size);
        if (bounds.Width < 120) return null;
        using (Bitmap crop = new Bitmap(bounds.Width, bounds.Height)) {
            using (Graphics graphics = Graphics.FromImage(crop)) {
                graphics.CopyFromScreen(game.X + bounds.X, game.Y + bounds.Y, 0, 0, bounds.Size);
            }
            return ReadCrop(crop, new Rectangle(Point.Empty, crop.Size));
        }
    }

    public static DriftResourceHud ReadImage(Bitmap image)
    {
        return ReadCrop(image, CardBounds(image.Size));
    }

    private static Rectangle CardBounds(Size viewport)
    {
        return HudBounds(viewport, 725, 210, CardWidth, CardHeight);
    }

    public static Rectangle DeedCardBounds(Size viewport)
    {
        // The resource scan includes a margin around the visible deed card.
        return HudBounds(viewport, 714, 204, 460, 95);
    }

    private static Rectangle HudBounds(Size viewport, int fromRight, int fromBottom, int width, int height)
    {
        double scale = Math.Min(viewport.Height / 1080.0, viewport.Width / 1920.0);
        return new Rectangle(viewport.Width - (int)Math.Round(fromRight * scale),
                             viewport.Height - (int)Math.Round(fromBottom * scale),
                             (int)Math.Round(width * scale), (int)Math.Round(height * scale));
    }

    private static DriftResourceHud ReadCrop(Bitmap image, Rectangle bounds)
    {
        if (bounds.Width < 120) return null;
        Bitmap card = new Bitmap(CardWidth, CardHeight, PixelFormat.Format32bppArgb);
        try {
            using (Graphics graphics = Graphics.FromImage(card)) {
                graphics.InterpolationMode = InterpolationMode.Bilinear;
                graphics.DrawImage(image, new Rectangle(0, 0, CardWidth, CardHeight), bounds, GraphicsUnit.Pixel);
            }
            string occupied = "";
            for (int index = 0; index < Sectors.Length; index++) {
                int center = SlotCenter(index);
                if (!IsCardBackground(card.GetPixel(center + 2, 47)) ||
                    !IsCardBackground(card.GetPixel(center - 10, 114)) ||
                    !IsCardBackground(card.GetPixel(center + 10, 114)) ||
                    !HasBadgeLetter(card, center)) return null;
                if (HasResourceBar(card, center)) occupied += Sectors[index];
            }
            DriftResourceHud result = new DriftResourceHud(card, occupied);
            card = null;
            return result;
        } finally {
            if (card != null) card.Dispose();
        }
    }

    private static int SlotCenter(int index)
    {
        return 70 + 114 * index;
    }

    private static bool IsCardBackground(Color color)
    {
        return color.R <= 70 && color.G <= 60 && color.B <= 100 &&
            color.B >= color.R + 5 && color.B >= color.G + 5;
    }

    private static bool HasBadgeLetter(Bitmap card, int center)
    {
        int light = 0;
        for (int y = 108; y <= 120; y++) {
            for (int x = center - 6; x <= center + 6; x++) {
                Color pixel = card.GetPixel(x, y);
                if (Math.Min(pixel.R, Math.Min(pixel.G, pixel.B)) >= 135) light++;
            }
        }
        return light >= 6;
    }

    private static bool HasResourceBar(Bitmap card, int center)
    {
        // Sample the solid fill between the icon and the pack amount.
        int filled = 0;
        for (int y = 67; y <= 79; y += 4) {
            for (int x = center - 5; x <= center + 13; x += 3) {
                Color pixel = card.GetPixel(x, y);
                if (Math.Max(pixel.R, Math.Max(pixel.G, pixel.B)) >= 105) filled++;
            }
        }
        return filled >= 24;
    }

    public Bitmap CopyIcon(string sector)
    {
        int center = SlotCenter(Array.IndexOf(Sectors, sector));
        return card.Clone(new Rectangle(center - 49, 54, 40, 43), PixelFormat.Format32bppArgb);
    }

    public string ReadSignature(string sector)
    {
        using (Bitmap icon = CopyIcon(sector))
        using (Bitmap sample = new Bitmap(12, 12))
        {
            using (Graphics graphics = Graphics.FromImage(sample)) {
                graphics.InterpolationMode = InterpolationMode.HighQualityBilinear;
                graphics.DrawImage(icon, 0, 0, sample.Width, sample.Height);
            }
            byte[] colors = new byte[12 * 12 * 3];
            for (int y = 0; y < 12; y++) {
                for (int x = 0; x < 12; x++) {
                    Color pixel = sample.GetPixel(x, y);
                    int index = (12 * y + x) * 3;
                    colors[index] = pixel.R;
                    colors[index + 1] = pixel.G;
                    colors[index + 2] = pixel.B;
                }
            }
            return Convert.ToBase64String(colors);
        }
    }

    public static double SignatureDistance(string left, string right)
    {
        try {
            byte[] first = Convert.FromBase64String(left);
            byte[] second = Convert.FromBase64String(right);
            if (first.Length != 432 || second.Length != first.Length) return Double.PositiveInfinity;
            int difference = 0;
            for (int i = 0; i < first.Length; i++) difference += Math.Abs(first[i] - second[i]);
            return (double)difference / first.Length;
        } catch (FormatException) {
            return Double.PositiveInfinity;
        }
    }

    public void Dispose()
    {
        card.Dispose();
    }
}
