param(
    [string]$PhotoPath = "C:\Users\Naveenkumar\.gemini\antigravity\brain\f50ae08c-827b-4ea8-b903-db40bbfe06f2\.user_uploaded\media_1796042488496_811e9672.jpg",
    [string]$OutDir = "C:\Users\Naveenkumar\.gemini\antigravity\scratch\NAVEENKUMAR-27",
    [string]$PreviewDir = "C:\Users\Naveenkumar\.gemini\antigravity\brain\f50ae08c-827b-4ea8-b903-db40bbfe06f2"
)

$ErrorActionPreference = "Stop"

$csharp = @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security;
using System.Text;

public class BannerGenerator
{
    const int W = 300;
    const int H = 340;
    const int INTRO_GROUPS = 60;
    const int DRIFT_BANDS = 94;
    const int TRAVELLER_COUNT = 900;

    struct Pt { public double X, Y; public Pt(double x, double y) { X = x; Y = y; } }

    public static void Run(string photoPath, string outDir, string previewDir)
    {
        Bitmap cropped = CropAndResize(photoPath, 95, 75, 200, 227, W, H);
        bool[,] fgMask = SegmentForeground(cropped);

        // Extract luminance [0..255]
        double[,] grayRaw = ToGrayscale(cropped);
        double[,] grayProc = AutoContrast(grayRaw, 1.0);
        grayProc = UnsharpMask(grayProc, 3, 1.40); // radius=3, percent=140
        grayProc = ApplyContrast(grayProc, 1.30);  // 1.3x only

        // Dark mode: lift deep shadows subtly on hair/suit inside mask so ~17k dots delineate hair/shoulders cleanly
        double[,] grayDark = (double[,])grayProc.Clone();
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                if (fgMask[y, x])
                    grayDark[y, x] = 255.0 * Math.Pow(Math.Max(0, Math.Min(1.0, grayDark[y, x] / 255.0)), 0.72);

        // Light mode: gently lift outdoor palm background outside subject mask so portrait pops cleanly (~18-22k dots, ~950KB)
        double[,] grayLight = (double[,])grayProc.Clone();
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                if (!fgMask[y, x])
                    grayLight[y, x] = 244.0 + 0.04 * grayLight[y, x];
                else
                    grayLight[y, x] = Math.Min(255.0, 255.0 * Math.Pow(Math.Max(0, Math.Min(1.0, grayLight[y, x] / 255.0)), 0.88) + 18.0);

        // Dark mode: dots draw lit subject on dark panel; mask background out + hard-clear bleed
        bool[,] darkDots = FloydSteinbergSerpentine(grayDark, fgMask, true);
        // Light mode: keep soft background; dots draw dark parts of the photo
        bool[,] lightDots = FloydSteinbergSerpentine(grayLight, null, false);

        // Save verification previews
        SaveDotsPreview(darkDots, Color.FromArgb(10, 16, 31), Color.FromArgb(167, 139, 250), Path.Combine(previewDir, "preview_dark_dots.png"));
        SaveDotsPreview(lightDots, Color.FromArgb(248, 250, 252), Color.FromArgb(124, 58, 237), Path.Combine(previewDir, "preview_light_dots.png"));
        SaveMaskPreview(cropped, fgMask, Path.Combine(previewDir, "preview_mask.png"));

        // Build 3 logos on 300x340 grid and sample 900 dots each
        bool[,] logo1Mask = RenderAngularLogo();
        bool[,] logo2Mask = RenderReactLogo();
        bool[,] logo3Mask = RenderNodeLogo();

        SaveDotsPreview(logo1Mask, Color.FromArgb(10, 16, 31), Color.FromArgb(34, 211, 238), Path.Combine(previewDir, "preview_logo1_angular.png"));
        SaveDotsPreview(logo2Mask, Color.FromArgb(10, 16, 31), Color.FromArgb(34, 211, 238), Path.Combine(previewDir, "preview_logo2_react.png"));
        SaveDotsPreview(logo3Mask, Color.FromArgb(10, 16, 31), Color.FromArgb(16, 185, 129), Path.Combine(previewDir, "preview_logo3_node.png"));

        Random rng = new Random(42);
        List<Pt> logo1Pts = SamplePoints(logo1Mask, TRAVELLER_COUNT, rng);
        List<Pt> logo2Pts = SamplePoints(logo2Mask, TRAVELLER_COUNT, rng);
        List<Pt> logo3Pts = SamplePoints(logo3Mask, TRAVELLER_COUNT, rng);

        // Optimal transport matching (greedy nearest + 2-opt swaps)
        logo2Pts = MatchOptimalTransport(logo1Pts, logo2Pts);
        logo3Pts = MatchOptimalTransport(logo2Pts, logo3Pts);

        Pt logo1Centroid = ComputeCentroid(logo1Pts);

        // Build SVG files
        BuildSvg(darkDots, logo1Pts, logo2Pts, logo3Pts, logo1Centroid, true, Path.Combine(outDir, "dark.svg"));
        BuildSvg(lightDots, logo1Pts, logo2Pts, logo3Pts, logo1Centroid, false, Path.Combine(outDir, "light.svg"));
    }

    static Bitmap CropAndResize(string path, int x, int y, int cw, int ch, int tw, int th)
    {
        using (Bitmap src = (Bitmap)Image.FromFile(path))
        {
            Bitmap dst = new Bitmap(tw, th, PixelFormat.Format24bppRgb);
            using (Graphics g = Graphics.FromImage(dst))
            {
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                g.DrawImage(src, new Rectangle(0, 0, tw, th), new Rectangle(x, y, cw, ch), GraphicsUnit.Pixel);
            }
            return dst;
        }
    }

    // Multi-cue segmentation for outdoor portrait: combines border flood-fill, green/foliage rejection,
    // skin/hair/suit priors, morphological closing, hole-filling, and largest connected component.
    static bool[,] SegmentForeground(Bitmap bmp)
    {
        bool[,] fg = new bool[H, W];
        Color[,] px = new Color[H, W];
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                px[y, x] = bmp.GetPixel(x, y);

        // 1. Initial background seeds: bright wall near lower-left/right edges & obvious green foliage
        bool[,] bg = new bool[H, W];
        Queue<int> q = new Queue<int>();

        // Seed border pixels (top row, left/right edges above shoulder/arm)
        for (int x = 0; x < W; x++)
        {
            bg[0, x] = true; q.Enqueue(x);
        }
        for (int y = 1; y < H; y++)
        {
            // Left and right sides (keep bottom-center torso untouched)
            if (y < 290)
            {
                bg[y, 0] = true; q.Enqueue(y * W);
                bg[y, W - 1] = true; q.Enqueue(y * W + (W - 1));
            }
        }

        // Flood fill background along color-similar pixels + foliage/wall cues while protecting central head/torso core
        int[] dx = { 1, -1, 0, 0 };
        int[] dy = { 0, 0, 1, -1 };

        while (q.Count > 0)
        {
            int idx = q.Dequeue();
            int cy = idx / W, cx = idx % W;
            Color c0 = px[cy, cx];

            for (int d = 0; d < 4; d++)
            {
                int nx = cx + dx[d], ny = cy + dy[d];
                if (nx < 0 || nx >= W || ny < 0 || ny >= H || bg[ny, nx]) continue;

                // Protect inner face, neck & shirt core
                double fx = (nx - 148.0) / 42.0;
                double fy = (ny - 102.0) / 56.0;
                if (fx * fx + fy * fy < 0.78) continue; // core face + hair

                if (ny > 135 && ny <= 175 && nx > 120 && nx < 185) continue; // neck + collar
                if (ny > 155 && nx > 110 && nx < 200) continue; // core shirt/tie/chest

                Color c1 = px[ny, nx];
                double dist = Math.Sqrt((c0.R - c1.R) * (c0.R - c1.R) + (c0.G - c1.G) * (c0.G - c1.G) + (c0.B - c1.B) * (c0.B - c1.B));

                bool isGreenFoliage = (c1.G >= c1.R + 1 && c1.G > c1.B + 8 && ny < 260);
                bool isBrightWall = (c1.R > 185 && c1.G > 185 && c1.B > 185 && (nx < 75 || nx > 242));
                bool isBrownTrunk = (c1.R > c1.G + 8 && c1.G > c1.B + 12 && nx > 238 && ny < 245);
                bool isRailingOrFence = (ny > 205 && ny < 268 && (nx < 62 || nx > 252));

                // Cool dark suit protection: suit has B >= R - 5 and is inside shoulder silhouette
                double shoulderWidth = 72.0 + Math.Max(0, ny - 140) * 0.58;
                bool insideShoulderCone = (ny >= 140 && Math.Abs(nx - 156) < shoulderWidth);
                bool looksLikeSuit = (insideShoulderCone && c1.B >= c1.R - 6 && c1.R < 135 && c1.G < 135);

                if (looksLikeSuit) continue;

                // Hair silhouette protection around head ellipse
                double hx = (nx - 147.0) / 54.0;
                double hy = (ny - 88.0) / 62.0;
                bool insideHeadZone = (hx * hx + hy * hy < 1.0);
                bool veryDarkHair = (insideHeadZone && c1.R < 42 && c1.G < 42 && c1.B < 46 && Math.Abs(c1.G - c1.R) <= 5);
                if (veryDarkHair) continue;

                if (isGreenFoliage || isBrightWall || isBrownTrunk || isRailingOrFence || (dist < 18.0 && !insideHeadZone))
                {
                    bg[ny, nx] = true;
                    q.Enqueue(ny * W + nx);
                }
            }
        }

        for (int y = 0; y < H; y++)
        {
            for (int x = 0; x < W; x++)
            {
                Color c = px[y, x];
                // Remove bright white wall everywhere outside the central shirt collar/V-neck (x=120..195, y=135..255)
                bool isCentralShirt = (y >= 135 && y <= 255 && x >= 120 && x <= 195);
                bool brightOuterWall = (!isCentralShirt && y > 220 && c.R > 165 && c.G > 165 && c.B > 165);
                bool outerFoliage = ((x < 75 || x > 228) && y < 235 && (c.G > c.B + 10));
                fg[y, x] = !bg[y, x] && !brightOuterWall && !outerFoliage;
            }
        }

        // Binary closing (dilate 3, erode 3)
        fg = Dilate(fg, 3);
        fg = Erode(fg, 3);
        // Fill interior holes, then re-exclude enclosed under-arm gaps & outside shoulder/sleeve silhouette
        fg = FillHoles(fg);
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
            {
                Color c = px[y, x];
                if (y >= 150)
                {
                    double leftEdge = 90.0 - (y - 150) * 0.33;
                    double rightEdge = 232.0 + (y - 150) * 0.45;
                    if (x < leftEdge - 6 || x > rightEdge + 10) fg[y, x] = false;
                }
                if (y > 220 && !(y <= 255 && x >= 120 && x <= 195) && (x < 100 || x > 215))
                {
                    if ((c.R > 150 && c.G > 150 && c.B > 150) || (c.R > c.B + 20 && c.R > 95))
                        fg[y, x] = false;
                }
            }
        // Keep largest component
        fg = KeepLargestComponent(fg);
        // Slight soften edge erode 1 to avoid halo
        fg = Erode(fg, 1);

        return fg;
    }

    static bool[,] Dilate(bool[,] m, int r)
    {
        bool[,] res = new bool[H, W];
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
            {
                if (!m[y, x]) continue;
                for (int dy = -r; dy <= r; dy++)
                    for (int dx = -r; dx <= r; dx++)
                        if (dx * dx + dy * dy <= r * r)
                        {
                            int ny = y + dy, nx = x + dx;
                            if (nx >= 0 && nx < W && ny >= 0 && ny < H) res[ny, nx] = true;
                        }
            }
        return res;
    }

    static bool[,] Erode(bool[,] m, int r)
    {
        bool[,] res = new bool[H, W];
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
            {
                bool ok = true;
                for (int dy = -r; dy <= r && ok; dy++)
                    for (int dx = -r; dx <= r && ok; dx++)
                        if (dx * dx + dy * dy <= r * r)
                        {
                            int ny = y + dy, nx = x + dx;
                            if (nx < 0 || nx >= W || ny < 0 || ny >= H || !m[ny, nx]) ok = false;
                        }
                res[y, x] = ok;
            }
        return res;
    }

    static bool[,] FillHoles(bool[,] m)
    {
        bool[,] vis = new bool[H, W];
        Queue<int> q = new Queue<int>();
        for (int x = 0; x < W; x++)
        {
            if (!m[0, x]) { vis[0, x] = true; q.Enqueue(x); }
            if (!m[H - 1, x] && !vis[H - 1, x]) { vis[H - 1, x] = true; q.Enqueue((H - 1) * W + x); }
        }
        for (int y = 0; y < H; y++)
        {
            if (!m[y, 0] && !vis[y, 0]) { vis[y, 0] = true; q.Enqueue(y * W); }
            if (!m[y, W - 1] && !vis[y, W - 1]) { vis[y, W - 1] = true; q.Enqueue(y * W + W - 1); }
        }
        int[] dx = { 1, -1, 0, 0 }, dy = { 0, 0, 1, -1 };
        while (q.Count > 0)
        {
            int idx = q.Dequeue();
            int y = idx / W, x = idx % W;
            for (int d = 0; d < 4; d++)
            {
                int nx = x + dx[d], ny = y + dy[d];
                if (nx >= 0 && nx < W && ny >= 0 && ny < H && !m[ny, nx] && !vis[ny, nx])
                {
                    vis[ny, nx] = true;
                    q.Enqueue(ny * W + nx);
                }
            }
        }
        bool[,] res = new bool[H, W];
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                res[y, x] = !vis[y, x];
        return res;
    }

    static bool[,] KeepLargestComponent(bool[,] m)
    {
        int[,] comp = new int[H, W];
        int bestId = 0, bestCount = 0, curId = 0;
        int[] dx = { 1, -1, 0, 0 }, dy = { 0, 0, 1, -1 };
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
            {
                if (!m[y, x] || comp[y, x] != 0) continue;
                curId++;
                int count = 0;
                Queue<int> q = new Queue<int>();
                comp[y, x] = curId;
                q.Enqueue(y * W + x);
                while (q.Count > 0)
                {
                    int idx = q.Dequeue();
                    count++;
                    int cy = idx / W, cx = idx % W;
                    for (int d = 0; d < 4; d++)
                    {
                        int nx = cx + dx[d], ny = cy + dy[d];
                        if (nx >= 0 && nx < W && ny >= 0 && ny < H && m[ny, nx] && comp[ny, nx] == 0)
                        {
                            comp[ny, nx] = curId;
                            q.Enqueue(ny * W + nx);
                        }
                    }
                }
                if (count > bestCount) { bestCount = count; bestId = curId; }
            }
        bool[,] res = new bool[H, W];
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                res[y, x] = (comp[y, x] == bestId);
        return res;
    }

    static double[,] ToGrayscale(Bitmap bmp)
    {
        double[,] g = new double[H, W];
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
            {
                Color c = bmp.GetPixel(x, y);
                g[y, x] = 0.299 * c.R + 0.587 * c.G + 0.114 * c.B;
            }
        return g;
    }

    static double[,] AutoContrast(double[,] img, double cutoffPercent)
    {
        int[] hist = new int[256];
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                hist[Math.Max(0, Math.Min(255, (int)Math.Round(img[y, x])))]++;

        int total = W * H;
        int cut = (int)(total * cutoffPercent / 100.0);
        int lo = 0, acc = 0;
        for (int i = 0; i < 256; i++) { acc += hist[i]; if (acc > cut) { lo = i; break; } }
        int hi = 255; acc = 0;
        for (int i = 255; i >= 0; i--) { acc += hist[i]; if (acc > cut) { hi = i; break; } }
        if (hi <= lo) return (double[,])img.Clone();

        double[,] outImg = new double[H, W];
        double scale = 255.0 / (hi - lo);
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                outImg[y, x] = Math.Max(0, Math.Min(255, (img[y, x] - lo) * scale));
        return outImg;
    }

    static double[,] UnsharpMask(double[,] img, double radius, double amount)
    {
        // Separable Gaussian blur
        int rad = (int)Math.Ceiling(radius * 2.5);
        double[] kernel = new double[2 * rad + 1];
        double sigma = radius;
        double sum = 0;
        for (int i = -rad; i <= rad; i++)
        {
            double val = Math.Exp(-(i * i) / (2 * sigma * sigma));
            kernel[i + rad] = val;
            sum += val;
        }
        for (int i = 0; i < kernel.Length; i++) kernel[i] /= sum;

        double[,] tmp = new double[H, W];
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
            {
                double v = 0;
                for (int k = -rad; k <= rad; k++)
                {
                    int sx = Math.Max(0, Math.Min(W - 1, x + k));
                    v += img[y, sx] * kernel[k + rad];
                }
                tmp[y, x] = v;
            }

        double[,] outImg = new double[H, W];
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
            {
                double blur = 0;
                for (int k = -rad; k <= rad; k++)
                {
                    int sy = Math.Max(0, Math.Min(H - 1, y + k));
                    blur += tmp[sy, x] * kernel[k + rad];
                }
                double sharp = img[y, x] + amount * (img[y, x] - blur);
                outImg[y, x] = Math.Max(0, Math.Min(255, sharp));
            }
        return outImg;
    }

    static double[,] ApplyContrast(double[,] img, double factor)
    {
        double mean = 0;
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                mean += img[y, x];
        mean /= (W * H);

        double[,] outImg = new double[H, W];
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                outImg[y, x] = Math.Max(0, Math.Min(255, (img[y, x] - mean) * factor + mean));
        return outImg;
    }

    static bool[,] FloydSteinbergSerpentine(double[,] img, bool[,] mask, bool isDarkMode)
    {
        double[,] buf = new double[H, W];
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                buf[y, x] = img[y, x];

        bool[,] dots = new bool[H, W];
        for (int y = 0; y < H; y++)
        {
            bool lr = (y % 2 == 0);
            for (int step = 0; step < W; step++)
            {
                int x = lr ? step : (W - 1 - step);
                if (mask != null && !mask[y, x])
                {
                    // Hard-clear error-diffusion bleed at the mask edge
                    buf[y, x] = 0;
                    dots[y, x] = false;
                    continue;
                }

                double oldVal = Math.Max(0, Math.Min(255, buf[y, x]));
                double newVal = oldVal >= 127.5 ? 255.0 : 0.0;
                double err = oldVal - newVal;

                // Dark mode: dots draw lit subject (white); Light mode: dots draw dark parts (black)
                dots[y, x] = isDarkMode ? (newVal > 127.5) : (newVal < 127.5);

                int dir = lr ? 1 : -1;
                if (x + dir >= 0 && x + dir < W && (mask == null || mask[y, x + dir]))
                    buf[y, x + dir] += err * 7.0 / 16.0;
                if (y + 1 < H)
                {
                    if (x - dir >= 0 && x - dir < W && (mask == null || mask[y + 1, x - dir]))
                        buf[y + 1, x - dir] += err * 3.0 / 16.0;
                    if (mask == null || mask[y + 1, x])
                        buf[y + 1, x] += err * 5.0 / 16.0;
                    if (x + dir >= 0 && x + dir < W && (mask == null || mask[y + 1, x + dir]))
                        buf[y + 1, x + dir] += err * 1.0 / 16.0;
                }
            }
        }
        return dots;
    }

    static bool[,] RenderAngularLogo()
    {
        using (Bitmap bmp = new Bitmap(W, H))
        using (Graphics g = Graphics.FromImage(bmp))
        {
            g.Clear(Color.Black);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            // Outer shield
            PointF[] outer = {
                new PointF(150, 42), new PointF(255, 80), new PointF(239, 224),
                new PointF(150, 282), new PointF(61, 224), new PointF(45, 80)
            };
            // Inner shield cutout
            PointF[] inner = {
                new PointF(150, 62), new PointF(235, 92), new PointF(222, 212),
                new PointF(150, 260), new PointF(78, 212), new PointF(65, 92)
            };
            using (GraphicsPath gp = new GraphicsPath())
            {
                gp.FillMode = FillMode.Alternate;
                gp.AddPolygon(outer);
                gp.AddPolygon(inner);
                g.FillPath(Brushes.White, gp);
            }
            // Iconic Angular 'A'
            PointF[] aOuter = {
                new PointF(150, 82), new PointF(214, 218), new PointF(190, 218),
                new PointF(177, 186), new PointF(123, 186), new PointF(110, 218),
                new PointF(86, 218)
            };
            PointF[] aHole = {
                new PointF(150, 122), new PointF(168, 166), new PointF(132, 166)
            };
            using (GraphicsPath ap = new GraphicsPath())
            {
                ap.FillMode = FillMode.Alternate;
                ap.AddPolygon(aOuter);
                ap.AddPolygon(aHole);
                g.FillPath(Brushes.White, ap);
            }
            return BitmapToMask(bmp);
        }
    }

    static bool[,] RenderReactLogo()
    {
        using (Bitmap bmp = new Bitmap(W, H))
        using (Graphics g = Graphics.FromImage(bmp))
        {
            g.Clear(Color.Black);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (Pen p = new Pen(Color.White, 11f))
            {
                float cx = 150f, cy = 165f;
                g.FillEllipse(Brushes.White, cx - 18f, cy - 18f, 36f, 36f);
                foreach (float angle in new float[] { 0f, 60f, 120f })
                {
                    GraphicsState st = g.Save();
                    g.TranslateTransform(cx, cy);
                    g.RotateTransform(angle);
                    g.DrawEllipse(p, -108f, -41f, 216f, 82f);
                    g.Restore(st);
                }
            }
            return BitmapToMask(bmp);
        }
    }

    static bool[,] RenderNodeLogo()
    {
        using (Bitmap bmp = new Bitmap(W, H))
        using (Graphics g = Graphics.FromImage(bmp))
        {
            g.Clear(Color.Black);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            float cx = 150f, cy = 165f, rOuter = 108f, rInner = 82f;
            PointF[] outer = new PointF[6];
            PointF[] inner = new PointF[6];
            for (int i = 0; i < 6; i++)
            {
                double a = (Math.PI / 180.0) * (60 * i - 90);
                outer[i] = new PointF(cx + (float)(rOuter * Math.Cos(a)), cy + (float)(rOuter * Math.Sin(a)));
                inner[i] = new PointF(cx + (float)(rInner * Math.Cos(a)), cy + (float)(rInner * Math.Sin(a)));
            }
            using (GraphicsPath hp = new GraphicsPath())
            {
                hp.FillMode = FillMode.Alternate;
                hp.AddPolygon(outer);
                hp.AddPolygon(inner);
                g.FillPath(Brushes.White, hp);
            }
            // Bold geometric 'N' inside Node hexagon with clean breathing room
            using (Pen np = new Pen(Color.White, 14f))
            {
                np.StartCap = LineCap.Square;
                np.EndCap = LineCap.Square;
                np.LineJoin = LineJoin.Miter;
                g.DrawLines(np, new PointF[] {
                    new PointF(124f, 198f), new PointF(124f, 132f),
                    new PointF(176f, 198f), new PointF(176f, 132f)
                });
            }
            return BitmapToMask(bmp);
        }
    }

    static bool[,] BitmapToMask(Bitmap bmp)
    {
        bool[,] m = new bool[H, W];
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                m[y, x] = bmp.GetPixel(x, y).R > 128;
        return m;
    }

    static List<Pt> SamplePoints(bool[,] mask, int count, Random rng)
    {
        List<Pt> all = new List<Pt>();
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                if (mask[y, x]) all.Add(new Pt(x + 0.5, y + 0.5));

        // Shuffle and pick count evenly via stratified stride
        List<Pt> shuffled = all.OrderBy(_ => rng.Next()).ToList();
        List<Pt> res = new List<Pt>(count);
        for (int i = 0; i < count; i++)
        {
            Pt p = shuffled[i % shuffled.Count];
            res.Add(new Pt(p.X + (rng.NextDouble() - 0.5) * 0.4, p.Y + (rng.NextDouble() - 0.5) * 0.4));
        }
        return res;
    }

    static List<Pt> MatchOptimalTransport(List<Pt> src, List<Pt> dst)
    {
        int n = src.Count;
        // Initial greedy nearest-neighbor assignment
        bool[] used = new bool[n];
        Pt[] matched = new Pt[n];
        for (int i = 0; i < n; i++)
        {
            int bestJ = -1;
            double bestD = double.MaxValue;
            for (int j = 0; j < n; j++)
            {
                if (used[j]) continue;
                double dx = src[i].X - dst[j].X, dy = src[i].Y - dst[j].Y;
                double d = dx * dx + dy * dy;
                if (d < bestD) { bestD = d; bestJ = j; }
            }
            used[bestJ] = true;
            matched[i] = dst[bestJ];
        }
        // 2-opt refinement passes to eliminate crossing paths and approach true optimal transport
        for (int pass = 0; pass < 4; pass++)
        {
            bool improved = false;
            for (int i = 0; i < n; i++)
            {
                for (int j = i + 1; j < n; j++)
                {
                    double dBefore = DistSq(src[i], matched[i]) + DistSq(src[j], matched[j]);
                    double dAfter = DistSq(src[i], matched[j]) + DistSq(src[j], matched[i]);
                    if (dAfter + 1e-6 < dBefore)
                    {
                        Pt tmp = matched[i]; matched[i] = matched[j]; matched[j] = tmp;
                        improved = true;
                    }
                }
            }
            if (!improved) break;
        }
        return matched.ToList();
    }

    static double DistSq(Pt a, Pt b) { double dx = a.X - b.X, dy = a.Y - b.Y; return dx * dx + dy * dy; }

    static Pt ComputeCentroid(List<Pt> pts)
    {
        double sx = 0, sy = 0;
        foreach (var p in pts) { sx += p.X; sy += p.Y; }
        return new Pt(sx / pts.Count, sy / pts.Count);
    }

    static void SaveDotsPreview(bool[,] dots, Color bg, Color fg, string path)
    {
        using (Bitmap b = new Bitmap(W, H))
        {
            for (int y = 0; y < H; y++)
                for (int x = 0; x < W; x++)
                    b.SetPixel(x, y, dots[y, x] ? fg : bg);
            b.Save(path, ImageFormat.Png);
        }
    }

    static void SaveMaskPreview(Bitmap cropped, bool[,] mask, string path)
    {
        using (Bitmap b = new Bitmap(W, H))
        {
            for (int y = 0; y < H; y++)
                for (int x = 0; x < W; x++)
                {
                    Color c = cropped.GetPixel(x, y);
                    b.SetPixel(x, y, mask[y, x] ? c : Color.FromArgb(40, c.R / 4, c.G / 4, c.B / 4 + 30));
                }
            b.Save(path, ImageFormat.Png);
        }
    }

    static double NextGaussian(Random rng, double sigma)
    {
        double u1 = 1.0 - rng.NextDouble();
        double u2 = 1.0 - rng.NextDouble();
        return sigma * Math.Sqrt(-2.0 * Math.Log(u1)) * Math.Sin(2.0 * Math.PI * u2);
    }

    static string F(double v) { return v.ToString("0.##", CultureInfo.InvariantCulture); }

    static void BuildSvg(bool[,] dots, List<Pt> l1, List<Pt> l2, List<Pt> l3, Pt l1Centroid, bool isDark, string outPath)
    {
        // Collect all dots
        List<int[]> dotList = new List<int[]>();
        for (int y = 0; y < H; y++)
            for (int x = 0; x < W; x++)
                if (dots[y, x]) dotList.Add(new int[] { x, y });

        Random rng = new Random(isDark ? 101 : 202);

        // 1. Intro: 60 interleaved random groups scattered across the whole portrait
        int[] introAssign = new int[dotList.Count];
        for (int i = 0; i < dotList.Count; i++) introAssign[i] = rng.Next(INTRO_GROUPS);

        // Verify evenness metric across 4x4 spatial cells per group (std / expected)
        double evennessSum = 0;
        for (int g = 0; g < INTRO_GROUPS; g++)
        {
            int[] counts = new int[16];
            int tot = 0;
            for (int i = 0; i < dotList.Count; i++)
            {
                if (introAssign[i] != g) continue;
                int cx = Math.Min(3, dotList[i][0] * 4 / W);
                int cy = Math.Min(3, dotList[i][1] * 4 / H);
                counts[cy * 4 + cx]++;
                tot++;
            }
            double mean = tot / 16.0;
            if (mean > 0)
            {
                double var = 0;
                foreach (int c in counts) var += (c - mean) * (c - mean);
                evennessSum += Math.Sqrt(var / 16.0) / Math.Max(1.0, tot);
            }
        }
        double evennessMetric = evennessSum / INTRO_GROUPS;

        // 2. Drift bands: 94 bands sorted by radial/directional score + per-dot noise (sigma=7.5)
        double[] scores = new double[dotList.Count];
        int[] order = new int[dotList.Count];
        for (int i = 0; i < dotList.Count; i++)
        {
            double x = dotList[i][0] + NextGaussian(rng, 7.5);
            double y = dotList[i][1] + NextGaussian(rng, 7.5);
            // Distance toward logo1 centroid + slight x/y projection
            double dx = l1Centroid.X - x, dy = l1Centroid.Y - y;
            scores[i] = Math.Sqrt(dx * dx + dy * dy) + 0.35 * x;
            order[i] = i;
        }
        Array.Sort(order, (a, b) => scores[a].CompareTo(scores[b]));
        int[] bandAssign = new int[dotList.Count];
        for (int k = 0; k < order.Length; k++)
            bandAssign[order[k]] = Math.Min(DRIFT_BANDS - 1, k * DRIFT_BANDS / order.Length);

        // Straight-boundary metric: fraction of neighboring pixels that share band vs cross boundary cleanly
        int[,] bandGrid = new int[H, W];
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) bandGrid[y, x] = -1;
        for (int i = 0; i < dotList.Count; i++) bandGrid[dotList[i][1], dotList[i][0]] = bandAssign[i];
        int straightRuns = 0, totalPairs = 0;
        for (int y = 1; y < H - 1; y++)
            for (int x = 1; x < W - 1; x++)
                if (bandGrid[y, x] >= 0 && bandGrid[y, x + 1] >= 0 && bandGrid[y + 1, x] >= 0)
                {
                    totalPairs++;
                    if (bandGrid[y, x] != bandGrid[y, x + 1] && bandGrid[y + 1, x] != bandGrid[y + 1, x + 1] && bandGrid[y, x] == bandGrid[y + 1, x])
                        straightRuns++;
                }
        double straightBoundaryMetric = totalPairs > 0 ? (double)straightRuns / totalPairs : 0.0;

        Console.WriteLine(string.Format(CultureInfo.InvariantCulture,
            "[{0}] dots={1} ({2:F1}% ink), intro_evenness={3:F4}, straight_boundary={4:F4}",
            isDark ? "dark" : "light", dotList.Count, 100.0 * dotList.Count / (W * H), evennessMetric, straightBoundaryMetric));

        // Colors
        string bgMain = isDark ? "#0A101F" : "#F8FAFC";
        string bgPanel = isDark ? "#0D1528" : "#FFFFFF";
        string borderCol = isDark ? "#1E293B" : "#CBD5E1";
        string portraitCol = isDark ? "#A78BFA" : "#7C3AED";
        string uiCol = isDark ? "#22D3EE" : "#0891B2";
        string accentCol = "#10B981";
        string labelCol = isDark ? "#94A3B8" : "#475569";
        string valCol = isDark ? "#F8FAFC" : "#0F172A";
        string dotLeaderCol = isDark ? "#334155" : "#CBD5E1";
        string titleCol = isDark ? "#94A3B8" : "#64748B";
        string pillBg = isDark ? "#13213C" : "#E0F2FE";

        StringBuilder sb = new StringBuilder(1024 * 1024);
        sb.AppendLine("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1180 610\" width=\"1180\" height=\"610\">");

        // Outer terminal window
        sb.AppendFormat("<rect x=\"0\" y=\"0\" width=\"1180\" height=\"610\" rx=\"14\" fill=\"{0}\" stroke=\"{1}\" stroke-width=\"1.5\"/>\n", bgMain, borderCol);
        // Terminal title bar
        sb.AppendFormat("<rect x=\"0\" y=\"0\" width=\"1180\" height=\"42\" rx=\"14\" fill=\"{0}\"/>\n", bgPanel);
        sb.AppendFormat("<rect x=\"0\" y=\"28\" width=\"1180\" height=\"14\" fill=\"{0}\"/>\n", bgPanel);
        sb.AppendFormat("<line x1=\"0\" y1=\"42\" x2=\"1180\" y2=\"42\" stroke=\"{0}\" stroke-width=\"1\"/>\n", borderCol);
        // Traffic lights
        sb.AppendLine("<circle cx=\"24\" cy=\"21\" r=\"6\" fill=\"#EF4444\"/>");
        sb.AppendLine("<circle cx=\"44\" cy=\"21\" r=\"6\" fill=\"#F59E0B\"/>");
        sb.AppendLine("<circle cx=\"64\" cy=\"21\" r=\"6\" fill=\"#10B981\"/>");
        // Terminal title
        sb.AppendFormat("<text x=\"590\" y=\"26\" text-anchor=\"middle\" font-family=\"'JetBrains Mono','Fira Code','Cascadia Mono',Consolas,monospace\" font-size=\"13\" fill=\"{0}\">profile.sh --live</text>\n", titleCol);

        // Left frame (~38% -> x=24..448, y=62..586)
        sb.AppendFormat("<rect x=\"24\" y=\"62\" width=\"424\" height=\"524\" rx=\"10\" fill=\"{0}\" stroke=\"{1}\" stroke-width=\"1\"/>\n", bgPanel, borderCol);
        sb.AppendFormat("<text x=\"42\" y=\"88\" font-family=\"'JetBrains Mono','Fira Code',Consolas,monospace\" font-size=\"13\" font-weight=\"700\" fill=\"{0}\">VISUAL.MAP</text>\n", uiCol);
        sb.AppendFormat("<text x=\"430\" y=\"88\" text-anchor=\"end\" font-family=\"'JetBrains Mono','Fira Code',Consolas,monospace\" font-size=\"11\" fill=\"{0}\">300x340 // 1-BIT</text>\n", labelCol);
        sb.AppendFormat("<line x1=\"24\" y1=\"100\" x2=\"448\" y2=\"100\" stroke=\"{0}\" stroke-width=\"1\"/>\n", borderCol);

        // Portrait viewport: center 300x340 inside x=24..448, y=100..586 (424x486) -> scale 1.32 -> 396x448.8
        // ox = 24 + (424 - 396)/2 = 38, oy = 100 + (486 - 448.8)/2 = 118.6
        sb.AppendLine("<g transform=\"translate(38, 118.6) scale(1.32)\">");

        // Layer 1A: Intro shimmer (~60 interleaved random groups fade in over ~2s, hold till 3.2s, then turn off)
        sb.AppendLine("  <g id=\"portrait-intro\">");
        sb.AppendLine("    <animate attributeName=\"opacity\" values=\"1;1;0\" keyTimes=\"0;0.99;1\" dur=\"3.21s\" fill=\"freeze\"/>");
        for (int g = 0; g < INTRO_GROUPS; g++)
        {
            string dPath = BuildRunsPath(dots, dotList, introAssign, g);
            if (dPath.Length == 0) continue;
            double delay = 0.15 + (1.85 * g) / (INTRO_GROUPS - 1);
            sb.AppendFormat("    <path d=\"{0}\" fill=\"{1}\" shape-rendering=\"crispEdges\" opacity=\"0\">", dPath, portraitCol);
            sb.AppendFormat("<animate attributeName=\"opacity\" values=\"0;1\" begin=\"{0}s\" dur=\"0.65s\" fill=\"freeze\"/></path>\n", F(delay));
        }
        sb.AppendLine("  </g>");

        // Layer 1B: Loop portrait (~94 drift bands, hidden until 3.2s, then 14.2s loop)
        sb.AppendLine("  <g id=\"portrait-loop\" opacity=\"0\">");
        sb.AppendLine("    <animate attributeName=\"opacity\" values=\"0;1\" begin=\"3.2s\" dur=\"0.01s\" fill=\"freeze\"/>");
        for (int b = 0; b < DRIFT_BANDS; b++)
        {
            string dPath = BuildRunsPath(dots, dotList, bandAssign, b);
            if (dPath.Length == 0) continue;
            // Compute centroid of this band
            double bx = 0, by = 0; int bc = 0;
            for (int i = 0; i < dotList.Count; i++)
                if (bandAssign[i] == b) { bx += dotList[i][0]; by += dotList[i][1]; bc++; }
            bx /= Math.Max(1, bc); by /= Math.Max(1, bc);
            double tx = 0.42 * (l1Centroid.X - bx);
            double ty = 0.42 * (l1Centroid.Y - by);

            sb.AppendFormat("    <path d=\"{0}\" fill=\"{1}\" shape-rendering=\"crispEdges\">", dPath, portraitCol);
            sb.Append("<animate attributeName=\"opacity\" values=\"1;1;0;0;1\" keyTimes=\"0;0.2113;0.3028;0.9085;1\" begin=\"3.2s\" dur=\"14.2s\" repeatCount=\"indefinite\"/>");
            sb.AppendFormat("<animateTransform attributeName=\"transform\" type=\"translate\" values=\"0 0;0 0;{0} {1};{0} {1};0 0\" keyTimes=\"0;0.2113;0.3028;0.9085;1\" begin=\"3.2s\" dur=\"14.2s\" repeatCount=\"indefinite\"/>", F(tx), F(ty));
            sb.AppendLine("</path>");
        }
        sb.AppendLine("  </g>");

        // Layer 2: Travellers (~900 dots morphing between Angular -> React -> Node)
        sb.AppendLine("  <g id=\"travellers\" opacity=\"0\">");
        sb.AppendLine("    <animate attributeName=\"opacity\" values=\"0;0;1;1;1;1;1;1;0\" keyTimes=\"0;0.2113;0.3028;0.4437;0.5352;0.6761;0.7676;0.9085;1\" begin=\"3.2s\" dur=\"14.2s\" repeatCount=\"indefinite\"/>");
        for (int i = 0; i < l1.Count; i++)
        {
            Pt p1 = l1[i], p2 = l2[i], p3 = l3[i];
            string tVals = string.Format(CultureInfo.InvariantCulture,
                "{0} {1};{0} {1};{2} {3};{2} {3};{4} {5};{4} {5};{0} {1}",
                F(p1.X), F(p1.Y), F(p2.X), F(p2.Y), F(p3.X), F(p3.Y));
            string col = (i % 5 == 0) ? accentCol : uiCol;
            sb.AppendFormat("    <rect x=\"-1.1\" y=\"-1.1\" width=\"2.2\" height=\"2.2\" fill=\"{0}\" shape-rendering=\"crispEdges\">", col);
            sb.AppendFormat("<animateTransform attributeName=\"transform\" type=\"translate\" values=\"{0}\" keyTimes=\"0;0.4437;0.5352;0.6761;0.7676;0.9085;1\" begin=\"3.2s\" dur=\"14.2s\" repeatCount=\"indefinite\"/></rect>\n", tVals);
        }
        sb.AppendLine("  </g>");

        sb.AppendLine("</g>");

        // Right frame: SYSTEM.INFO (x=468..1156, y=62..586 -> width 688, height 524)
        sb.AppendFormat("<rect x=\"468\" y=\"62\" width=\"688\" height=\"524\" rx=\"10\" fill=\"{0}\" stroke=\"{1}\" stroke-width=\"1\"/>\n", bgPanel, borderCol);
        sb.AppendFormat("<text x=\"490\" y=\"88\" font-family=\"'JetBrains Mono','Fira Code',Consolas,monospace\" font-size=\"13\" font-weight=\"700\" fill=\"{0}\">SYSTEM.INFO</text>\n", uiCol);

        // Coloured pill with handle
        sb.AppendFormat("<rect x=\"752\" y=\"70\" width=\"176\" height=\"24\" rx=\"12\" fill=\"{0}\" stroke=\"{1}\" stroke-width=\"1\"/>\n", pillBg, uiCol);
        sb.AppendFormat("<text x=\"840\" y=\"87\" text-anchor=\"middle\" font-family=\"'JetBrains Mono','Fira Code',Consolas,monospace\" font-size=\"14\" font-weight=\"700\" fill=\"{0}\">@NAVEENKUMAR-27</text>\n", uiCol);

        // Pulsing red LIVE badge
        sb.AppendLine("<rect x=\"1062\" y=\"71\" width=\"72\" height=\"22\" rx=\"11\" fill=\"#EF4444\" fill-opacity=\"0.16\" stroke=\"#EF4444\" stroke-width=\"1\"/>");
        sb.AppendLine("<circle cx=\"1077\" cy=\"82\" r=\"4\" fill=\"#EF4444\"><animate attributeName=\"opacity\" values=\"1;0.25;1\" dur=\"1.4s\" repeatCount=\"indefinite\"/></circle>");
        sb.AppendLine("<text x=\"1088\" y=\"86\" font-family=\"'JetBrains Mono','Fira Code',Consolas,monospace\" font-size=\"12\" font-weight=\"700\" fill=\"#EF4444\">LIVE</text>");

        sb.AppendFormat("<line x1=\"468\" y1=\"100\" x2=\"1156\" y2=\"100\" stroke=\"{0}\" stroke-width=\"1\"/>\n", borderCol);

        // Info rows (font-size 14, spacing 23px, textLength + lengthAdjust="spacingAndGlyphs", computed dotted leaders)
        var sections = new List<Tuple<string, List<Tuple<string, string>>>>
        {
            Tuple.Create("PROFILE", new List<Tuple<string, string>> {
                Tuple.Create("Subject", "Naveen Kumar"),
                Tuple.Create("Role", "Full Stack Developer"),
                Tuple.Create("Origin", "Coimbatore, India"),
                Tuple.Create("Status", "Building + Learning + Shipping"),
                Tuple.Create("ToolChain", "VS Code, Git, Docker, Postman")
            }),
            Tuple.Create("CORE.STACK", new List<Tuple<string, string>> {
                Tuple.Create("Core.Lang", "TypeScript, JavaScript, Python"),
                Tuple.Create("Core.Frontend", "React.js, Next.js, Angular, Redux"),
                Tuple.Create("Core.Backend", "Node.js, NestJS, Express.js, GraphQL"),
                Tuple.Create("Core.Database", "PostgreSQL, MongoDB, MySQL, Redis"),
                Tuple.Create("Core.Infra", "Apache Kafka, Docker, CI/CD, Keycloak")
            }),
            Tuple.Create("ENDPOINTS", new List<Tuple<string, string>> {
                Tuple.Create("Grid.Mail", "nk2742001naveen@gmail.com"),
                Tuple.Create("Grid.Portfolio", "coming soon"),
                Tuple.Create("Grid.LinkedIn", "in/naveenkumarnavee"),
                Tuple.Create("Grid.GitHub", "github.com/NAVEENKUMAR-27")
            })
        };

        int curY = 128;
        const double ROW_LEFT = 492;
        const double ROW_RIGHT = 1132;
        const double CHAR_W = 8.4; // monospace width at font-size 14
        const int TOTAL_CHARS = 76; // 640 / 8.4 ~ 76.2

        foreach (var sec in sections)
        {
            sb.AppendFormat("<text x=\"{0}\" y=\"{1}\" font-family=\"'JetBrains Mono','Fira Code',Consolas,monospace\" font-size=\"11\" font-weight=\"700\" letter-spacing=\"1.5\" fill=\"{2}\">// {3}</text>\n",
                ROW_LEFT, curY, accentCol, sec.Item1);
            curY += 23;
            foreach (var row in sec.Item2)
            {
                string key = row.Item1;
                string val = row.Item2;
                int dotCount = Math.Max(3, TOTAL_CHARS - key.Length - val.Length - 2);
                string dotsStr = new string('.', dotCount);

                double keyLen = key.Length * CHAR_W;
                double valLen = val.Length * CHAR_W;
                double valX = ROW_RIGHT - valLen;
                double dotsX = ROW_LEFT + keyLen + CHAR_W;
                double dotsLen = Math.Max(16, valX - dotsX - CHAR_W);

                sb.AppendFormat("<text x=\"{0}\" y=\"{1}\" textLength=\"{2}\" lengthAdjust=\"spacingAndGlyphs\" font-family=\"'JetBrains Mono','Fira Code',Consolas,monospace\" font-size=\"14\" fill=\"{3}\">{4}</text>\n",
                    F(ROW_LEFT), curY, F(keyLen), labelCol, SecurityElement.Escape(key));
                sb.AppendFormat("<text x=\"{0}\" y=\"{1}\" textLength=\"{2}\" lengthAdjust=\"spacingAndGlyphs\" font-family=\"'JetBrains Mono','Fira Code',Consolas,monospace\" font-size=\"14\" fill=\"{3}\">{4}</text>\n",
                    F(dotsX), curY, F(dotsLen), dotLeaderCol, dotsStr);
                sb.AppendFormat("<text x=\"{0}\" y=\"{1}\" textLength=\"{2}\" lengthAdjust=\"spacingAndGlyphs\" font-family=\"'JetBrains Mono','Fira Code',Consolas,monospace\" font-size=\"14\" font-weight=\"600\" fill=\"{3}\">{4}</text>\n",
                    F(valX), curY, F(valLen), valCol, SecurityElement.Escape(val));
                curY += 23;
            }
            curY += 12;
        }

        // Bottom telemetry bar inside SYSTEM.INFO
        sb.AppendFormat("<line x1=\"492\" y1=\"544\" x2=\"1132\" y2=\"544\" stroke=\"{0}\" stroke-width=\"1\"/>\n", borderCol);
        sb.AppendFormat("<text x=\"492\" y=\"566\" font-family=\"'JetBrains Mono','Fira Code',Consolas,monospace\" font-size=\"12\" fill=\"{0}\">MORPH.SEQ: ANGULAR &gt; REACT &gt; NODE.JS  //  MATCH: OPTIMAL.TRANSPORT</text>\n", labelCol);
        sb.AppendFormat("<text x=\"1132\" y=\"566\" text-anchor=\"end\" font-family=\"'JetBrains Mono','Fira Code',Consolas,monospace\" font-size=\"12\" fill=\"{0}\">SYNC: OK</text>\n", accentCol);

        sb.AppendLine("</svg>");
        File.WriteAllText(outPath, sb.ToString(), new UTF8Encoding(false));
        Console.WriteLine(string.Format(CultureInfo.InvariantCulture, "Wrote {0} ({1:F1} KB)", outPath, new FileInfo(outPath).Length / 1024.0));
    }

    static string BuildRunsPath(bool[,] dots, List<int[]> dotList, int[] assign, int targetGroup)
    {
        // Build sparse lookup for this group to generate horizontal <path> runs
        bool[,] gMask = new bool[H, W];
        bool any = false;
        for (int i = 0; i < dotList.Count; i++)
        {
            if (assign[i] == targetGroup)
            {
                gMask[dotList[i][1], dotList[i][0]] = true;
                any = true;
            }
        }
        if (!any) return "";

        StringBuilder d = new StringBuilder();
        for (int y = 0; y < H; y++)
        {
            int x = 0;
            while (x < W)
            {
                if (!gMask[y, x]) { x++; continue; }
                int start = x;
                while (x < W && gMask[y, x]) x++;
                int len = x - start;
                d.AppendFormat("M{0} {1}h{2}v1h-{2}z", start, y, len);
            }
        }
        return d.ToString();
    }
}
'@

Add-Type -TypeDefinition $csharp -ReferencedAssemblies System.Drawing
[BannerGenerator]::Run($PhotoPath, $OutDir, $PreviewDir)
