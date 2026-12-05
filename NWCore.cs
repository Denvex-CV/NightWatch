// ==================================================================
// NightWatch UI library.
//
// This file is compiled once into %LOCALAPPDATA%\NightWatch\NW.Core.<hash>.dll
// and loaded from there on every later run, so the C# compiler is only ever
// invoked when the source actually changes.
//
// The whole user interface lives here - the custom-drawn controls AND the
// layout that assembles them into the dialogs. It used to live in
// StudyBreak.ps1 instead, which meant PowerShell had to build every control
// and every table cell at run time: about 420ms per dialog, against about
// 40ms for the same layout written in C#. StudyBreak.ps1 is now a thin
// launcher that loads this library, handles the break state and shows the
// dialogs.
//
// Compiled with: Add-Type -ReferencedAssemblies System.Drawing,
// System.Windows.Forms -OutputAssembly NW.Core.dll -OutputType Library
// ==================================================================

using System;
using System.IO;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Globalization;
using System.Text;
using System.Windows.Forms;
using System.Runtime.InteropServices;

namespace NW
{
    /// <summary>
    /// The boot-session fingerprint: how long the machine has been up.
    ///
    /// Environment.TickCount is a signed 32-bit int that wraps every 24.8
    /// days, and widening the wrapped value to long leaves it NEGATIVE -
    /// which makes every "is this break still from the current boot
    /// session?" comparison fail the wrong way, so a running break gets
    /// thrown away and the machine shuts down the user sitting on it.
    /// GetTickCount64 is the same clock in 64 bits.
    ///
    /// IdleMistakeDetector.ps1 and StudyBreak.ps1 use the same P/Invoke,
    /// so the dialog, the sentinel and this library always agree on the
    /// fingerprint.
    /// </summary>
    public static class Uptime
    {
        [DllImport("kernel32.dll")]
        private static extern ulong GetTickCount64();

        /// <summary>Milliseconds since the machine booted.</summary>
        public static long Ms { get { return (long)GetTickCount64(); } }
    }

    public static class Theme
    {
        // -----------------------------------------------------------------
        // Palette: black and orange.
        //
        // Matched to the QR Studio window: neutral near-black backgrounds,
        // a hairline grey border, and one saturated orange carrying every
        // accent - the ring, the primary button, the selected preset, the
        // header glow. The orange is the Tailwind orange-500 ramp, so the
        // three oranges sit at clearly different depths instead of all
        // looking like the same shade.
        // -----------------------------------------------------------------
        public static readonly Color BgDeep      = Color.FromArgb(11, 11, 13);
        public static readonly Color Bg          = Color.FromArgb(17, 17, 19);
        public static readonly Color Surface     = Color.FromArgb(23, 23, 26);
        public static readonly Color Border      = Color.FromArgb(46, 46, 52);
        public static readonly Color BorderSoft  = Color.FromArgb(34, 34, 39);
        public static readonly Color Text        = Color.FromArgb(245, 245, 247);
        public static readonly Color TextMuted   = Color.FromArgb(158, 158, 168);
        public static readonly Color TextDim     = Color.FromArgb(120, 120, 130);
        public static readonly Color Cyan        = Color.FromArgb(249, 115, 22);
        public static readonly Color Blue        = Color.FromArgb(217, 84, 15);
        public static readonly Color Violet      = Color.FromArgb(154, 52, 18);
        public static readonly Color Danger      = Color.FromArgb(230, 60, 40);
        public static readonly Color Success     = Color.FromArgb(247, 179, 43);

        public static bool Animations = true;

        // ---------------------------------------------------------------
        // The real NightWatch icon.
        //
        // The script loads assets/icon.png, crops it to the mark and hands
        // the bitmap over. Null means "not supplied", and the emblem then
        // falls back to drawing the crescent itself.
        // ---------------------------------------------------------------
        private static Bitmap _brand;
        public static Bitmap Brand { get { return _brand; } }
        public static void SetBrandImage(Bitmap b) { _brand = b; }

        // ---------------------------------------------------------------
        // The banner art for the header band.
        //
        // assets/header-art.png is the README hero banner re-graded into the
        // app's own black-and-orange palette, with both edges faded out so it has no
        // visible border. The script loads it and hands the bitmap over.
        // Null means "not supplied" and the band paints exactly as before.
        // ---------------------------------------------------------------
        private static Bitmap _headerArt;
        public static Bitmap HeaderArt { get { return _headerArt; } }
        public static void SetHeaderArt(Bitmap b) { _headerArt = b; }

        // ---------------------------------------------------------------
        // Cached fonts and string formats.
        //
        // These used to be allocated inside OnPaint, which runs up to 30
        // times a second for every animated control. A Font is not cheap:
        // each one is a GDI handle plus a font-family lookup, so a screen
        // full of buttons was creating and destroying hundreds of them per
        // second. They are immutable, so they are built once and shared.
        //
        // Never dispose anything these return - the cache hands the same
        // instance out again.
        // ---------------------------------------------------------------
        private static readonly Dictionary<string, Font> _fonts = new Dictionary<string, Font>();
        private static StringFormat _center;

        private static Font Cached(string family, float size, FontStyle style)
        {
            string key = family + "|" + size.ToString("R") + "|" + (int)style;
            Font f;
            if (_fonts.TryGetValue(key, out f)) return f;
            f = new Font(family, size, style, GraphicsUnit.Point);
            _fonts[key] = f;
            return f;
        }

        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool SystemParametersInfo(uint a, uint b, ref bool c, uint d);

        public static void DetectReducedMotion()
        {
            try {
                bool on = true;
                // SPI_GETCLIENTAREAANIMATION
                if (SystemParametersInfo(0x1042, 0, ref on, 0)) Animations = on;
            } catch { Animations = true; }
        }

        public static void Setup(Graphics g)
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
        }

        public static GraphicsPath Rounded(Rectangle r, int radius)
        {
            var p = new GraphicsPath();
            if (r.Width <= 0 || r.Height <= 0) { p.AddRectangle(r); return p; }
            int d = radius * 2;
            if (d > Math.Min(r.Width, r.Height)) d = Math.Min(r.Width, r.Height);
            p.AddArc(r.X,          r.Y,          d, d, 180, 90);
            p.AddArc(r.Right - d,  r.Y,          d, d, 270, 90);
            p.AddArc(r.Right - d,  r.Bottom - d, d, d,   0, 90);
            p.AddArc(r.X,          r.Bottom - d, d, d,  90, 90);
            p.CloseFigure();
            return p;
        }

        public static StringFormat Center()
        {
            if (_center == null) {
                _center = new StringFormat {
                    Alignment = StringAlignment.Center,
                    LineAlignment = StringAlignment.Center,
                    FormatFlags = StringFormatFlags.NoWrap
                };
            }
            return _center;
        }

        /// <summary>Layered low-alpha strokes approximate a soft glow cheaply.</summary>
        public static void Glow(Graphics g, GraphicsPath path, Color c, int radius, int strength)
        {
            if (strength <= 0) return;
            for (int i = 0; i < 3; i++)
            {
                int a = Math.Max(1, Math.Min(255, (int)(strength * (0.16 / (i + 1)))));
                float w = radius + (float)(i + 1) * 2.2f;
                using (var pen = new Pen(Color.FromArgb(a, c), w) {
                    StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round })
                    g.DrawPath(pen, path);
            }
        }

        public static Font Ui(float size, FontStyle style)
        {
            return Cached("Segoe UI", size, style);
        }

        public static Font UiSemibold(float size)
        {
            try { return Cached("Segoe UI Semibold", size, FontStyle.Regular); }
            catch { return Cached("Segoe UI", size, FontStyle.Bold); }
        }

        /// <summary>Monospaced digits so timers do not jitter as they change.</summary>
        public static Font Num(float size, FontStyle style)
        {
            return Cached("Consolas", size, style);
        }
    }

    /// <summary>
    /// Base for NW controls that sit on a solid parent surface.
    ///
    /// Derives from Panel, not Control. A plain Control does NOT lay its
    /// children out with margins, so a docked child with a Margin was simply
    /// ignored: the header's inner row and the card's grid ended up flush to
    /// the edges, the emblem hung off the left of the window and the status
    /// chip ran into the right frame. Panel honours Margin, which is what
    /// keeps the header and card content aligned with the body.
    ///
    /// BackColor = Transparent only works when WinForms can ask the parent to
    /// repaint this control's rectangle. On a live composited window that
    /// repaint is not guaranteed, and when it is skipped the control's own
    /// back buffer is simply left untouched - which is black. It showed up as
    /// a black block behind the countdown ring, and it is intermittent: the
    /// same build captured clean on one run and broken on the next.
    ///
    /// -SelfTest cannot catch it, because DrawToBitmap (WM_PRINT) always takes
    /// the working path. Only -Capture, a real screen grab, can.
    ///
    /// So these controls never depend on that machinery at paint time: each
    /// paints its own background from BackFill.
    /// </summary>
    public abstract class SurfaceControl : Panel
    {
        private Color _backFill = Color.Empty;

        /// <summary>
        /// Colour painted behind this control. It must match whatever the
        /// control sits on, otherwise a rounded corner shows up as a square
        /// edge.
        ///
        /// Setting it also makes the control's BackColor opaque instead of
        /// transparent. A transparent control is composited by asking the
        /// PARENT to repaint the control's rectangle; if the parent has not
        /// painted that rectangle yet, the child shows a torn, half-drawn
        /// patch - that is exactly the intermittent black block that used to
        /// appear behind the countdown ring. Because BackFill always equals
        /// the colour behind the control, painting it opaque is visually
        /// identical to being transparent (the rounded corners still blend
        /// in) and it removes the parent-repaint dependency entirely.
        /// </summary>
        public Color BackFill {
            get { return _backFill; }
            set {
                _backFill = value;
                if (!value.IsEmpty) BackColor = value;
            }
        }

        protected SurfaceControl()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                     ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw |
                     ControlStyles.SupportsTransparentBackColor, true);
            // Without SupportsTransparentBackColor this assignment throws and
            // every NW control fails to construct, taking its whole dialog
            // with it. Keep the flag even though BackFill now does the work.
            BackColor = Color.Transparent;
        }

        /// <summary>
        /// Paint the background. Every derived OnPaint must call this first:
        /// AllPaintingInWmPaint suppresses WM_ERASEBKGND, so overriding
        /// OnPaintBackground would never run.
        /// </summary>
        protected void PaintBack(Graphics g)
        {
            if (BackFill.IsEmpty) return;
            var r = ClientRectangle;
            if (r.Width <= 0 || r.Height <= 0) return;
            using (var b = new SolidBrush(BackFill)) g.FillRectangle(b, r);
        }
    }

    /// <summary>Rounded surface with a subtle sheen and hairline border.</summary>
    public class Card : SurfaceControl
    {
        private int _Radius = 16;
        public int Radius { get { return _Radius; } set { _Radius = value; } }
        private Color _Fill = Theme.Surface;
        public Color Fill { get { return _Fill; } set { _Fill = value; } }
        private Color _BorderColor = Theme.BorderSoft;
        public Color BorderColor { get { return _BorderColor; } set { _BorderColor = value; } }
        private int _GlowStrength = 0;
        public int GlowStrength { get { return _GlowStrength; } set { _GlowStrength = value; } }
        private Color _GlowColor = Theme.Cyan;
        public Color GlowColor { get { return _GlowColor; } set { _GlowColor = value; } }

        // Set by UI.NewTimingCard so callers can drive the live countdown.
        // Both are properties, not fields: a public field on a
        // marshal-by-reference class (every Control is one) is exactly the
        // case the C# compiler warns about, and the value can come back
        // unmarshalled.
        public Ring Ring { get; set; }
        public Label TimeLabel { get; set; }

        public Card()
        {
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            if (Width <= 1 || Height <= 1) return;
            var g = e.Graphics; Theme.Setup(g);
            PaintBack(g);
            var r = new Rectangle(0, 0, Width - 1, Height - 1);
            using (var p = Theme.Rounded(r, Radius))
            {
                if (GlowStrength > 0) Theme.Glow(g, p, GlowColor, Radius, GlowStrength);
                using (var b = new SolidBrush(Fill)) g.FillPath(b, p);
                // No top-half sheen gradient: the ring and the labels sitting on
                // the card paint a flat Fill, so a gradient underneath would
                // show a seam along the edge of anything painted over it. The
                // glow and the border already carry the depth.
                using (var pen = new Pen(BorderColor, 1f)) g.DrawPath(pen, p);
            }
        }
    }

    /// <summary>Header strip: gradient, one restrained bloom, hairline base.</summary>
    public class HeaderBand : Panel
    {
        /// <summary>
        /// Space the status chip needs on the right. The band does not lay
        /// the chip out, so it cannot know how wide it is; NewHeader measures
        /// the chip and hands the number over.
        /// </summary>
        public int RightInset { get; set; }

        public HeaderBand()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                     ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            BackColor = Theme.BgDeep;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            if (Width <= 1 || Height <= 1) return;
            var g = e.Graphics; Theme.Setup(g);
            var r = new Rectangle(0, 0, Width, Height);
            using (var lg = new LinearGradientBrush(r, Theme.BgDeep, Theme.Bg, LinearGradientMode.Vertical))
                g.FillRectangle(lg, r);

            for (int i = 4; i >= 1; i--)
            {
                int rr = 46 * i;
                using (var b = new SolidBrush(Color.FromArgb(6, Theme.Cyan)))
                    g.FillEllipse(b, -rr / 2, -rr / 3, rr, rr);
            }
            using (var b2 = new SolidBrush(Color.FromArgb(5, Theme.Violet)))
                g.FillEllipse(b2, Width - 90, -30, 140, 140);

            using (var pen = new Pen(Theme.BorderSoft, 1f))
                g.DrawLine(pen, 0, Height - 1, Width, Height - 1);
        }
    }

    /// <summary>Crescent moon + pause bars: the NightWatch mark, drawn not shipped as a bitmap.</summary>
    public class Emblem : SurfaceControl
    {
        private Color _Tint = Theme.Cyan;
        public Color Tint { get { return _Tint; } set { _Tint = value; } }
        public Emblem()
        {
            // Opaque rather than transparent: the mark repaints the band's
            // gradient over its whole rectangle, so there is nothing for the
            // OS to composite and no reason to ask the band to repaint
            // behind it.
            BackColor = Theme.BgDeep;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            if (Width < 4 || Height < 4) return;
            var g = e.Graphics; Theme.Setup(g);
            // The mark sits on HeaderBand's vertical BgDeep->Bg gradient and
            // spans the band's full height, so it repaints that same gradient
            // instead of asking the band to repaint it. A flat fill would show
            // a visible seam along the bottom of the mark.
            using (var band = new LinearGradientBrush(
                       new Rectangle(0, 0, Width, Height),
                       Theme.BgDeep, Theme.Bg, LinearGradientMode.Vertical))
                g.FillRectangle(band, new Rectangle(0, 0, Width, Height));

            float s = Math.Min(Width, Height);

            var brand = Theme.Brand;
            if (brand != null)
            {
                float padB = s * 0.10f;
                float dsB = s - padB * 2f;
                var bBox = new RectangleF((Width - dsB) / 2f, (Height - dsB) / 2f, dsB, dsB);
                var oldInterp = g.InterpolationMode;
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.DrawImage(brand, bBox);
                g.InterpolationMode = oldInterp;
                return;
            }

            float pad = s * 0.16f;
            float ds = s - pad * 2f;
            var box = new RectangleF((Width - ds) / 2f, (Height - ds) / 2f, ds, ds);

            // Crescent = circle minus an offset circle (alternate fill).
            using (var moon = new GraphicsPath())
            using (var cut = new GraphicsPath())
            {
                moon.AddEllipse(box);
                float k = ds * 0.28f;
                cut.AddEllipse(box.X + k, box.Y - k * 0.60f, ds, ds);
                moon.FillMode = FillMode.Alternate;
                moon.AddPath(cut, true);

                using (var lg = new LinearGradientBrush(box, Theme.Cyan, Theme.Blue, LinearGradientMode.Vertical))
                    g.FillPath(lg, moon);
            }

            float bw = Math.Max(2f, ds * 0.11f);
            float bh = ds * 0.42f;
            float gap = ds * 0.14f;
            float by = box.Y + (ds - bh) / 2f;
            float bx = box.X + (ds - (bw * 2 + gap)) / 2f;
            using (var b = new SolidBrush(Color.FromArgb(255, 244, 232)))
            {
                g.FillRectangle(b, bx, by, bw, bh);
                g.FillRectangle(b, bx + bw + gap, by, bw, bh);
            }
        }
    }

    public enum BtnVariant { Ghost, Primary, Danger }

    /// <summary>
    /// Owner-drawn button: rounded, animated hover/press, optional selected state.
    /// Implements IButtonControl so Form.AcceptButton / CancelButton work, which
    /// is what gives the dialogs their Enter / Escape behaviour.
    /// </summary>
    public class NWButton : SurfaceControl, IButtonControl
    {
        private float _hover, _press, _focus;
        private bool _hovering, _pressing;
        private Timer _anim;

        public DialogResult DialogResult { get; set; }

        public void NotifyDefault(bool value) { }

        // Control does not provide PerformClick (only Button does), so the
        // interface member has to be implemented for AcceptButton/CancelButton.
        public void PerformClick()
        {
            if (!Enabled || !Visible) return;
            OnClick(EventArgs.Empty);
        }

        private bool _selected;
        public bool Selected {
            get { return _selected; }
            // Must be a property, not a field: a field assignment does not
            // invalidate, so the chip would keep its old look until some
            // unrelated repaint happened to redraw it.
            set { if (_selected != value) { _selected = value; Invalidate(); } }
        }
        private BtnVariant _Variant = BtnVariant.Ghost;
        public BtnVariant Variant { get { return _Variant; } set { _Variant = value; } }
        private Color _Accent = Theme.Cyan;
        public Color Accent { get { return _Accent; } set { _Accent = value; } }
        private int _Radius = 10;
        public int Radius { get { return _Radius; } set { _Radius = value; } }
        private int _Symbol = 0;
        public int Symbol { get { return _Symbol; } set { _Symbol = value; } }   // 0 none, 1 minus, 2 plus, 3 check
        private bool _SymbolOnly = false;
        public bool SymbolOnly { get { return _SymbolOnly; } set { _SymbolOnly = value; } }
        private string _Caption = "";
        public string Caption { get { return _Caption; } set { _Caption = value; } }

        public NWButton()
        {
            SetStyle(ControlStyles.Selectable, true);
            SetStyle(ControlStyles.StandardDoubleClick, false);
            ForeColor = Theme.Text;
            Cursor = Cursors.Hand;
            TabStop = true;
            AccessibleRole = AccessibleRole.PushButton;
            _anim = new Timer();
            // 33ms ~= 30fps. Hover tints and a sweeping arc do not need 60fps,
            // and each tick invalidates the control, so this is the single
            // biggest lever on how busy the UI feels.
            _anim.Interval = Theme.Animations ? 33 : 120;
            _anim.Tick += delegate {
                if (IsDisposed) { _anim.Stop(); return; }
                float dh = (_hovering ? 1f : 0f) - _hover;
                float dp = (_pressing ? 1f : 0f) - _press;
                float df = (Focused ? 1f : 0f) - _focus;
                if (Math.Abs(dh) < .01f && Math.Abs(dp) < .01f && Math.Abs(df) < .01f) { _anim.Stop(); return; }
                float k = Theme.Animations ? 0.30f : 1f;
                _hover += dh * k; _press += dp * k; _focus += df * k;
                Invalidate();
            };
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                if (_anim != null)
                {
                    _anim.Stop();
                    _anim.Dispose();
                    _anim = null;
                }
            }
            base.Dispose(disposing);
        }

        private void Kick()
        {
            if (!Theme.Animations) {
                _hover = _hovering ? 1f : 0f;
                _press = _pressing ? 1f : 0f;
                _focus = Focused ? 1f : 0f;
                Invalidate(); return;
            }
            if (!_anim.Enabled) _anim.Start();
        }

        protected override void OnMouseEnter(EventArgs e) { base.OnMouseEnter(e); _hovering = true;  Kick(); }
        protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); _hovering = false; _pressing = false; Kick(); }
        protected override void OnMouseDown(MouseEventArgs e) { base.OnMouseDown(e); _pressing = true;  Focus(); Kick(); }
        protected override void OnMouseUp(MouseEventArgs e)   { base.OnMouseUp(e);   _pressing = false; Kick(); }
        protected override void OnGotFocus(EventArgs e) { base.OnGotFocus(e); Kick(); Invalidate(); }
        protected override void OnLostFocus(EventArgs e){ base.OnLostFocus(e); Kick(); Invalidate(); }
        protected override void OnEnabledChanged(EventArgs e){ base.OnEnabledChanged(e); Invalidate(); }

        protected override bool IsInputKey(Keys k)
        {
            return k == Keys.Space || k == Keys.Enter || base.IsInputKey(k);
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            if (e.KeyCode == Keys.Space || e.KeyCode == Keys.Enter) { _pressing = true; Kick(); e.Handled = true; }
            base.OnKeyDown(e);
        }

        protected override void OnKeyUp(KeyEventArgs e)
        {
            if (e.KeyCode == Keys.Space || e.KeyCode == Keys.Enter)
            {
                _pressing = false; Kick();
                if (Enabled && Focused) PerformClick();
                e.Handled = true;
            }
            base.OnKeyUp(e);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            if (Width <= 1 || Height <= 1) return;
            var g = e.Graphics; Theme.Setup(g);
            PaintBack(g);
            var r = new Rectangle(0, 0, Width - 1, Height - 1);

            Color fill, edge, txt;
            bool emphasis = false;

            if (Variant == BtnVariant.Primary)
            {
                // A solid orange block, the way the primary action reads in
                // QR Studio. The hover blends it a shade lighter.
                fill = Blend(Color.FromArgb(236, 100, 14), Theme.Cyan, (int)(_hover * 70));
                edge = Theme.Cyan; txt = Color.White; emphasis = true;
            }
            else if (Variant == BtnVariant.Danger)
            {
                fill = Blend(Color.FromArgb(52, 22, 16), Theme.Danger, (int)(_hover * 60));
                edge = Theme.Danger; txt = Color.White; emphasis = true;
            }
            else if (Selected)
            {
                fill = Blend(Color.FromArgb(52, 32, 16), Theme.Cyan, (int)(_hover * 40));
                edge = Theme.Cyan; txt = Theme.Text; emphasis = true;
            }
            else
            {
                fill = Blend(Theme.Surface, Color.White, (int)(_hover * 10));
                edge = Theme.Border;
                txt = Blend(Theme.TextMuted, Theme.Text, (int)(_hover * 160));
            }

            if (_press > 0f)
            {
                fill = Blend(fill, Color.Black, (int)(_press * 45));
                txt  = Blend(txt, Color.White, (int)(_press * 60));
            }

            if (!Enabled)
            {
                fill = Blend(Theme.Surface, Theme.Bg, 140);
                edge = Theme.BorderSoft;
                txt  = Theme.TextDim;
                emphasis = false;
            }

            using (var p = Theme.Rounded(r, Radius))
            {
                if (emphasis) Theme.Glow(g, p, Variant == BtnVariant.Primary ? Theme.Blue : edge, Radius, Enabled ? 90 : 0);
                using (var b = new SolidBrush(fill)) g.FillPath(b, p);
                using (var pen = new Pen(edge, emphasis ? 1.4f : 1f)) g.DrawPath(pen, p);
            }

            // Keyboard focus ring: doubled inset so it reads on any fill.
            if (_focus > 0f)
            {
                var fr = new Rectangle(2, 2, Math.Max(1, r.Width - 4), Math.Max(1, r.Height - 4));
                int focusAlpha = Math.Max(0, Math.Min(255, (int)(210 * _focus)));
                if (focusAlpha > 0)
                {
                    using (var p2 = Theme.Rounded(fr, Math.Max(2, Radius - 2)))
                    using (var pen = new Pen(Color.FromArgb(focusAlpha, Theme.Cyan), 1.6f))
                        g.DrawPath(pen, p2);
                }
            }

            if (SymbolOnly) { DrawSymbol(g, r, txt); return; }

            // Theme.UiSemibold and Theme.Center hand back shared, cached
            // instances - disposing them here would break every later paint.
            using (var b = new SolidBrush(txt))
                g.DrawString(Caption, Theme.UiSemibold(9.75f), b, r, Theme.Center());
        }

        private void DrawSymbol(Graphics g, Rectangle r, Color txt)
        {
            float cx = r.X + r.Width / 2f, cy = r.Y + r.Height / 2f;
            float s = Math.Min(r.Width, r.Height) * 0.2f;
            using (var pen = new Pen(txt, 2f) {
                StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round })
            {
                if (Symbol == 1) g.DrawLine(pen, cx - s, cy, cx + s, cy);
                if (Symbol == 2)
                {
                    g.DrawLine(pen, cx - s, cy, cx + s, cy);
                    g.DrawLine(pen, cx, cy - s, cx, cy + s);
                }
                if (Symbol == 3)
                    g.DrawLines(pen, new PointF[] {
                        new PointF(cx - s, cy), new PointF(cx - s * 0.25f, cy + s * 0.8f), new PointF(cx + s, cy - s * 0.9f) });
            }
        }

        public static Color Blend(Color a, Color b, int amount)
        {
            if (amount <= 0) return a;
            if (amount >= 255) return b;
            return Color.FromArgb(
                a.A + (b.A - a.A) * amount / 255,
                a.R + (b.R - a.R) * amount / 255,
                a.G + (b.G - a.G) * amount / 255,
                a.B + (b.B - a.B) * amount / 255);
        }
    }

    /// <summary>Circular timer with glow and a tabular centre readout.</summary>
    public class Ring : SurfaceControl
    {
        private double _value, _shown;
        private Timer _anim;

        public double Value {
            get { return _value; }
            set { _value = Math.Max(0, Math.Min(1, value)); Kick(); }
        }
        private string _CenterBig = "";
        public string CenterBig { get { return _CenterBig; } set { _CenterBig = value; } }
        private string _CenterSmall = "";
        public string CenterSmall { get { return _CenterSmall; } set { _CenterSmall = value; } }
        private Color _Accent = Theme.Cyan;
        public Color Accent { get { return _Accent; } set { _Accent = value; } }
        private Color _Track = Theme.BorderSoft;
        public Color Track { get { return _Track; } set { _Track = value; } }
        private float _Thickness = 7f;
        public float Thickness { get { return _Thickness; } set { _Thickness = value; } }

        public Ring()
        {
            _anim = new Timer();
            _anim.Interval = Theme.Animations ? 33 : 100;
            _anim.Tick += delegate {
                if (IsDisposed) { _anim.Stop(); return; }
                double d = _value - _shown;
                if (Math.Abs(d) < 0.002) { _anim.Stop(); return; }
                _shown += d * (Theme.Animations ? 0.25 : 1.0);
                Invalidate();
            };
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                if (_anim != null)
                {
                    _anim.Stop();
                    _anim.Dispose();
                    _anim = null;
                }
            }
            base.Dispose(disposing);
        }

        private void Kick()
        {
            if (!Theme.Animations) { _shown = _value; Invalidate(); return; }
            if (!_anim.Enabled) _anim.Start();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            if (Width <= 1 || Height <= 1) return;
            var g = e.Graphics; Theme.Setup(g);
            PaintBack(g);
            float pad = Thickness + 3f;
            float d = Math.Min(Width, Height) - pad * 2f;
            if (d <= 8) return;
            var box = new RectangleF((Width - d) / 2f, (Height - d) / 2f, d, d);

            using (var pen = new Pen(Track, Thickness) {
                StartCap = LineCap.Round, EndCap = LineCap.Round })
                g.DrawEllipse(pen, box);

            double frac = _shown;
            if (frac > 0.0001)
            {
                float sweep = (float)(360.0 * Math.Min(1.0, Math.Max(0.0, frac)));
                using (var glow = new Pen(Color.FromArgb(38, Accent), Thickness + 7f) {
                    StartCap = LineCap.Round, EndCap = LineCap.Round })
                    g.DrawArc(glow, box, -90f, sweep);
                using (var glow2 = new Pen(Color.FromArgb(70, Accent), Thickness + 3f) {
                    StartCap = LineCap.Round, EndCap = LineCap.Round })
                    g.DrawArc(glow2, box, -90f, sweep);
                using (var pen = new Pen(Accent, Thickness) {
                    StartCap = LineCap.Round, EndCap = LineCap.Round })
                    g.DrawArc(pen, box, -90f, sweep);

                if (frac < 0.999)
                {
                    double ang = (-90f + sweep) * Math.PI / 180.0;
                    float hx = box.X + box.Width / 2f + (float)(Math.Cos(ang) * d / 2.0);
                    float hy = box.Y + box.Height / 2f + (float)(Math.Sin(ang) * d / 2.0);
                    using (var b = new SolidBrush(Color.FromArgb(255, 248, 238)))
                        g.FillEllipse(b, hx - 2.4f, hy - 2.4f, 4.8f, 4.8f);
                }
            }

            if (CenterBig != "")
            {
                using (var b = new SolidBrush(Theme.Text))
                    g.DrawString(CenterBig, Theme.Num(17f, FontStyle.Bold), b,
                        new RectangleF(box.X, box.Y + d * 0.22f, d, d * 0.34f), Theme.Center());

                if (CenterSmall != "")
                {
                    using (var b = new SolidBrush(Theme.TextDim))
                        g.DrawString(CenterSmall, Theme.Ui(7.5f, FontStyle.Regular), b,
                            new RectangleF(box.X, box.Y + d * 0.55f, d, d * 0.20f), Theme.Center());
                }
            }
        }
    }
}


// ==================================================================
// The dialogs.
//
// The layout that assembles the custom-drawn controls into the three
// windows used to be written in PowerShell. That works, but PowerShell
// has to create every control and every table cell through its own
// adapter at run time, which measured at about 420ms per dialog. The
// same layout written here costs about 40ms - the same order of
// magnitude as building the equivalent with plain WinForms controls.
//
// The window classes are typed rather than plain Forms, so the script
// (and the -SelfTest harness) can reach the controls it needs to drive
// without the reflection-and-script-scope gymnastics that the
// PowerShell version needed.
// ==================================================================
namespace NW
{
    public class PickerForm : Form
    {
        public Card Card { get; set; }
        public TextBox NumBox { get; set; }
        public Label ErrLabel { get; set; }
        public Label ResumeLabel { get; set; }
        public NWButton StartButton { get; set; }
        public List<NWButton> Presets { get; private set; }
        public Timer Clock { get; set; }
        public int ChosenMinutes { get; set; }
        public bool UsingCustom { get; set; }
        public DateTime BaseTime { get; set; }

        public PickerForm() { Presets = new List<NWButton>(); }
    }

    public class ActiveForm : Form
    {
        public Card Card { get; set; }
        public Label SubtitleLabel { get; set; }
        public Timer Clock { get; set; }
        public NWButton KeepButton { get; set; }
        public bool EndNow { get; set; }
    }

    public static class UI
    {
        public const int FORM_W = 468;
        public const int BTN_H = 42;
        public const int RADIUS = 12;
        public const int HEADER_H = 70;

        static Icon _icon;

        /// <summary>The window icon. Each form gets its own copy.</summary>
        public static void SetIcon(Icon icon) { _icon = icon; }

        // -----------------------------------------------------------------
        // Window sizing
        //
        // The window is sized to the content it actually holds, not to a
        // number guessed once. The layout reports the height it needs, so
        // the window ends up exactly that tall: no action buttons clipped
        // off the bottom, and no dead space under them.
        //
        // This also fixes the DPI problem for free. The AutoSize rows take
        // their height from the font, so on a 150% or 200% display the
        // measurement grows with the text instead of the window staying
        // the same size and cutting the content off.
        // -----------------------------------------------------------------
        static void FitToContent(Form f, TableLayoutPanel content, int headerHeight, int width)
        {
            f.PerformLayout();
            int inner = width - content.Padding.Horizontal;
            int need = content.GetPreferredSize(new Size(inner, 0)).Height;
            f.ClientSize = new Size(width, headerHeight + need);
        }

        // -----------------------------------------------------------------
        // Layout helpers
        // -----------------------------------------------------------------
        static void ConfigureBase(Form f, string title, int height)
        {
            f.Text = title;
            f.ClientSize = new Size(FORM_W, height);
            f.StartPosition = FormStartPosition.CenterScreen;
            f.FormBorderStyle = FormBorderStyle.FixedDialog;
            f.MaximizeBox = false;
            f.MinimizeBox = false;
            f.TopMost = true;
            f.BackColor = Theme.Bg;
            f.ForeColor = Theme.Text;
            // Critical: without this, Windows rescales every coordinate on a
            // non-100% DPI display and controls end up overlapping.
            f.AutoScaleMode = AutoScaleMode.None;
            f.ShowInTaskbar = false;
            if (_icon != null) {
                try { f.Icon = (Icon)_icon.Clone(); } catch { }
            }
        }

        public static TableLayoutPanel NewGrid(int cols)
        {
            TableLayoutPanel t = new TableLayoutPanel();
            t.Dock = DockStyle.Fill;
            t.ColumnCount = cols;
            t.RowCount = 0;
            t.BackColor = Color.Transparent;
            t.Margin = new Padding(0);
            for (int i = 0; i < cols; i++)
                t.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f / cols));
            return t;
        }

        public static int AddRow(TableLayoutPanel stack, string type, float value)
        {
            if (type == "Abs") stack.RowStyles.Add(new RowStyle(SizeType.Absolute, value));
            else if (type == "Fill") stack.RowStyles.Add(new RowStyle(SizeType.Percent, 100f));
            else stack.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            stack.RowCount = stack.RowStyles.Count;
            return stack.RowCount - 1;
        }

        public static int AddCol(TableLayoutPanel grid, string type, float value)
        {
            if (type == "Abs") grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, value));
            else if (type == "Fill") grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f));
            else grid.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            return grid.ColumnStyles.Count - 1;
        }

        /// <summary>Vertical text stack: AutoSize rows for labels with a
        /// bottom spacer so text stays top-aligned and never clips.</summary>
        static TableLayoutPanel NewVStack(TableLayoutPanel parent, int col)
        {
            TableLayoutPanel t = NewGrid(1);
            parent.Controls.Add(t, col, 0);
            return t;
        }

        public static Label NewLabel(string text, float size, Color color, bool bold,
                                     int bottomMargin, int wrapWidth)
        {
            Label l = new Label();
            l.Text = text;
            l.Font = (Font)Theme.Ui(size, bold ? FontStyle.Bold : FontStyle.Regular).Clone();
            l.ForeColor = color;
            l.BackColor = Color.Transparent;
            l.AutoSize = true;
            l.Dock = DockStyle.Fill;
            l.TextAlign = ContentAlignment.TopLeft;
            l.Margin = new Padding(0, 0, 0, bottomMargin);
            // Without an upper bound an AutoSize label runs off the edge of its
            // column and gets clipped. Wrapping keeps every line inside.
            if (wrapWidth > 0) l.MaximumSize = new Size(wrapWidth, 0);
            return l;
        }

        public static void AddText(TableLayoutPanel stack, string text, float size, Color color,
                                   bool bold, int bottomMargin, int wrapWidth)
        {
            int r = AddRow(stack, "Auto", 0);
            stack.Controls.Add(NewLabel(text, size, color, bold, bottomMargin, wrapWidth), 0, r);
        }

        public static Label AddAccent(TableLayoutPanel stack, string text, float size, Color color,
                                      int bottomMargin, int wrapWidth)
        {
            Label l = new Label();
            l.Text = text;
            l.Font = (Font)Theme.UiSemibold(size).Clone();
            l.ForeColor = color;
            l.BackColor = Color.Transparent;
            l.AutoSize = true;
            l.Dock = DockStyle.Fill;
            l.TextAlign = ContentAlignment.TopLeft;
            l.Margin = new Padding(0, 0, 0, bottomMargin);
            if (wrapWidth > 0) l.MaximumSize = new Size(wrapWidth, 0);
            int r = AddRow(stack, "Auto", 0);
            stack.Controls.Add(l, 0, r);
            return l;
        }

        public static NWButton NewNWButton(string caption, BtnVariant variant, Color? accent,
                                           int symbol, bool symbolOnly, int marginRight, int marginLeft)
        {
            NWButton b = new NWButton();
            b.Dock = DockStyle.Fill;
            b.Caption = caption;
            b.Variant = variant;
            b.Symbol = symbol;
            b.SymbolOnly = symbolOnly;
            b.Radius = RADIUS;
            if (accent.HasValue) b.Accent = accent.Value;
            b.Font = (Font)Theme.UiSemibold(9.75f).Clone();
            b.Margin = new Padding(marginLeft, 0, marginRight, 0);
            // Buttons sit on transparent grids over Theme.Bg. Paint that
            // background ourselves so the rounded corners never fall back to
            // a black block.
            b.BackFill = Theme.Bg;
            return b;
        }

        public static void NewHeader(TableLayoutPanel parent, string chip, Color chipColor)
        {
            HeaderBand band = new HeaderBand();
            band.Dock = DockStyle.Fill;
            band.Margin = new Padding(0);
            // Padding, not Margin: a docked child of a Panel ignores its own
            // Margin, so the header row would run edge to edge.
            band.Padding = new Padding(22, 0, 22, 0);

            TableLayoutPanel inner = NewGrid(3);
            inner.ColumnStyles.Clear();
            // 62px, not 54: the real icon needs room to be recognisable.
            AddCol(inner, "Abs", 62);
            AddCol(inner, "Fill", 0);
            // The status chip gets the width its text actually needs, so a
            // long one like "PROTECTION ARMED" stays on one line instead of
            // wrapping into two.
            int chipWidth = 0;
            if (!string.IsNullOrEmpty(chip)) {
                chipWidth = TextRenderer.MeasureText(chip, Theme.UiSemibold(8f)).Width + 10;
            }
            AddCol(inner, "Abs", chipWidth);
            // The banner art is painted into the band, not laid out, so the
            // band has to be told how much room the chip takes: the art
            // belongs in the gap between the wordmark and the chip, and the
            // chip has to stay on clean black.
            band.RightInset = chipWidth + 14;
            inner.Margin = new Padding(0);
            int r = AddRow(inner, "Fill", 0);

            Emblem em = new Emblem();
            em.Dock = DockStyle.Fill;
            em.Margin = new Padding(0, 0, 8, 0);
            em.AccessibleName = "NightWatch";

            TableLayoutPanel txt = new TableLayoutPanel();
            txt.Dock = DockStyle.Fill;
            txt.ColumnCount = 1;
            txt.RowCount = 2;
            txt.BackColor = Color.Transparent;
            txt.Margin = new Padding(0);
            txt.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f));
            txt.RowStyles.Add(new RowStyle(SizeType.Percent, 60f));
            txt.RowStyles.Add(new RowStyle(SizeType.Percent, 40f));

            Label t1 = new Label();
            t1.Text = "NIGHTWATCH";
            t1.Font = (Font)Theme.UiSemibold(13f).Clone();
            t1.ForeColor = Theme.Text;
            t1.BackColor = Color.Transparent;
            t1.AutoSize = false;
            t1.Dock = DockStyle.Fill;
            t1.TextAlign = ContentAlignment.BottomLeft;
            t1.Margin = new Padding(0);

            Label t2 = new Label();
            t2.Text = "study-break sentinel";
            t2.Font = (Font)Theme.Ui(8.5f, FontStyle.Regular).Clone();
            t2.ForeColor = Theme.TextDim;
            t2.BackColor = Color.Transparent;
            t2.AutoSize = false;
            t2.Dock = DockStyle.Fill;
            t2.TextAlign = ContentAlignment.TopLeft;
            t2.Margin = new Padding(0);

            txt.Controls.Add(t1, 0, 0);
            txt.Controls.Add(t2, 0, 1);
            inner.Controls.Add(em, 0, 0);
            inner.Controls.Add(txt, 1, 0);

            if (!string.IsNullOrEmpty(chip)) {
                Label chipLbl = new Label();
                chipLbl.Text = chip;
                chipLbl.Font = (Font)Theme.UiSemibold(8f).Clone();
                chipLbl.ForeColor = chipColor;
                chipLbl.BackColor = Color.Transparent;
                chipLbl.TextAlign = ContentAlignment.MiddleRight;
                chipLbl.Dock = DockStyle.Fill;
                chipLbl.AutoSize = false;
                chipLbl.Margin = new Padding(0);
                inner.Controls.Add(chipLbl, 2, 0);
            }

            band.Controls.Add(inner);
            parent.Controls.Add(band, 0, r);
        }

        /// <summary>
        /// The timing card: ring on the left, kicker/time/relative/footnote on
        /// the right. One implementation, reused by every dialog, so the call
        /// sites cannot drift apart.
        /// </summary>
        public static Card NewTimingCard(string kicker, string timeText, string relText,
                                          string footText, Color tint, string ringBig,
                                          string ringSmall, double ringValue)
        {
            Card card = new Card();
            card.Dock = DockStyle.Fill;
            card.Radius = 16;
            card.Margin = new Padding(0);
            // No glow. It bled outside the rounded corners and read as a
            // brown strip around the card. A clean hairline border is what
            // the card should have.
            card.GlowStrength = 0;
            card.GlowColor = tint;
            // The card has rounded corners, so the area outside them has to be
            // painted with whatever is behind the card or the corners go
            // square and black. The timing card always sits on a Theme.Bg panel.
            card.BackFill = Theme.Bg;
            // Same reason as the header band: a docked child ignores its
            // Margin, so the inset has to come from the card's Padding.
            card.Padding = new Padding(18, 14, 18, 14);

            TableLayoutPanel grid = NewGrid(2);
            grid.ColumnStyles.Clear();
            AddCol(grid, "Abs", 106);
            AddCol(grid, "Fill", 0);
            // Opaque, not transparent: a transparent child forces WinForms to
            // repaint every ancestor's background into it on every invalidate,
            // which is measurably slower.
            grid.BackColor = Theme.Surface;
            grid.Margin = new Padding(0);
            AddRow(grid, "Fill", 0);

            Ring ring = new Ring();
            ring.Dock = DockStyle.Fill;
            ring.Margin = new Padding(0, 0, 16, 0);
            ring.Accent = tint;
            ring.Thickness = 7f;
            // Paint the card's own surface behind the ring. Relying on the
            // ring's transparent background instead produced an intermittent
            // black block behind the countdown on a live window.
            ring.BackFill = card.Fill;
            ring.CenterBig = ringBig;
            ring.CenterSmall = ringSmall;
            ring.Value = ringValue;
            ring.AccessibleName = "Duration timer";

            TableLayoutPanel txt = NewVStack(grid, 1);
            // Leave room for the ring column, the card padding and a little
            // slack, so the footnote wraps instead of running under the card
            // edge on wide-DPI setups where the point-sized fonts render larger.
            int wrapW = FORM_W - 44 - 106 - 16 - 36 - 8;
            AddText(txt, kicker, 8f, Theme.TextDim, true, 5, wrapW);
            Label timeLabel = AddAccent(txt, timeText, 15f, tint, 3, wrapW);
            AddText(txt, relText, 9f, Theme.TextMuted, false, 4, wrapW);
            AddText(txt, footText, 8.5f, Theme.TextDim, false, 0, wrapW);
            AddRow(txt, "Fill", 0);

            grid.Controls.Add(ring, 0, 0);
            card.Controls.Add(grid);

            card.Ring = ring;
            card.TimeLabel = timeLabel;
            // Set the text again here. The label is created with it, but the
            // clock that drives it starts writing to it immediately, and a
            // countdown that shows blank for even one tick is a broken
            // countdown.
            if (card.TimeLabel != null) card.TimeLabel.Text = timeText;
            return card;
        }

        // -----------------------------------------------------------------
        // Picker state
        // -----------------------------------------------------------------
        static void SyncTiming(PickerForm f, int minutes, bool custom)
        {
            DateTime end = f.BaseTime.AddMinutes(minutes);
            Color tint = custom ? Theme.Blue : Theme.Cyan;
            if (f.ResumeLabel != null) {
                f.ResumeLabel.Text = "Resumes automatically at " + end.ToString("HH:mm") + " (" + minutes + "m from now)";
                f.ResumeLabel.ForeColor = tint;
            }
            if (f.Card != null) {
                if (f.Card.Ring != null) {
                    f.Card.Ring.CenterBig = minutes.ToString();
                    f.Card.Ring.Value = Math.Max(0.06, Math.Min(1.0, (double)(minutes / 120.0)));
                    f.Card.Ring.Accent = tint;
                    f.Card.GlowColor = tint;
                }
                if (f.Card.TimeLabel != null && f.Card.TimeLabel != f.ResumeLabel) {
                    f.Card.TimeLabel.Text = end.ToString("HH:mm:ss");
                    f.Card.TimeLabel.ForeColor = tint;
                }
            }
        }

        static void SyncAction(PickerForm f, int minutes)
        {
            f.StartButton.Caption = minutes == 1 ? "Start 1-minute break"
                                                 : "Start " + minutes + "-minute break";
            f.StartButton.Enabled = minutes >= 1 && minutes <= 1440;
        }

        static void SetCustom(PickerForm f, int delta)
        {
            int cur = 0;
            int.TryParse(f.NumBox.Text, out cur);
            int next = cur + delta;
            if (next < 1) next = 1;
            if (next > 1440) next = 1440;
            f.NumBox.Text = next.ToString();
        }

        // -----------------------------------------------------------------
        // Duration picker
        // -----------------------------------------------------------------
        public static PickerForm NewPickerForm()
        {
            PickerForm form = new PickerForm();
            ConfigureBase(form, "NightWatch - Study Break", 380);

            TableLayoutPanel outer = NewGrid(1);
            outer.BackColor = Theme.Bg;
            form.Controls.Add(outer);

            AddRow(outer, "Abs", HEADER_H);
            NewHeader(outer, "STANDBY", Theme.TextDim);

            TableLayoutPanel pad = NewGrid(1);
            pad.BackColor = Theme.Bg;
            pad.Padding = new Padding(26, 18, 26, 22);
            AddRow(outer, "Fill", 0);
            outer.Controls.Add(pad, 0, 1);

            // Title & Subtitle
            int r = AddRow(pad, "Auto", 0);
            Label title = new Label();
            title.Text = "Take a study break";
            title.Font = (Font)Theme.UiSemibold(14f).Clone();
            title.ForeColor = Theme.Text;
            title.BackColor = Color.Transparent;
            title.AutoSize = true;
            title.Dock = DockStyle.Fill;
            title.Margin = new Padding(0, 0, 0, 3);
            pad.Controls.Add(title, 0, r);

            r = AddRow(pad, "Auto", 0);
            pad.Controls.Add(NewLabel("Auto-shutdown pauses while you step away, then resumes.",
                                       8.75f, Theme.TextDim, false, 14, 0), 0, r);

            // Preset Pills: 15m, 30m, 45m, 60m
            r = AddRow(pad, "Auto", 0);
            pad.Controls.Add(NewLabel("CHOOSE DURATION", 8f, Theme.TextMuted, true, 6, 0), 0, r);

            int[] presets = { 15, 30, 45, 60 };
            TableLayoutPanel presetRow = NewGrid(presets.Length);
            presetRow.RowStyles.Clear();
            AddRow(presetRow, "Fill", 0);
            r = AddRow(pad, "Abs", 42);
            pad.Controls.Add(presetRow, 0, r);

            foreach (int val in presets) {
                NWButton b = NewNWButton(val + "m", BtnVariant.Ghost, null, 0, false, 4, 4);
                b.Tag = val;
                b.Selected = (val == 30);
                b.AccessibleName = "Take a " + val + " minute study break";
                b.Click += delegate {
                    form.ChosenMinutes = val;
                    form.UsingCustom = false;
                    form.NumBox.Text = val.ToString();
                    form.ErrLabel.Text = "";
                    foreach (NWButton pb in form.Presets) pb.Selected = ((int)pb.Tag == val);
                    SyncTiming(form, val, false);
                    SyncAction(form, val);
                };
                form.Presets.Add(b);
                presetRow.Controls.Add(b, form.Presets.Count - 1, 0);
            }

            // Custom duration
            AddRow(pad, "Abs", 10);
            r = AddRow(pad, "Auto", 0);
            pad.Controls.Add(NewLabel("OR CUSTOM MINUTES", 8f, Theme.TextMuted, true, 6, 0), 0, r);

            r = AddRow(pad, "Abs", 40);
            TableLayoutPanel customRow = NewGrid(5);
            customRow.ColumnStyles.Clear();
            AddCol(customRow, "Fill", 0);
            AddCol(customRow, "Abs", 40);
            AddCol(customRow, "Abs", 190);
            AddCol(customRow, "Abs", 40);
            AddCol(customRow, "Fill", 0);
            customRow.Margin = new Padding(0);
            AddRow(customRow, "Fill", 0);
            pad.Controls.Add(customRow, 0, r);

            NWButton btnMinus = NewNWButton("", BtnVariant.Ghost, null, 1, true, 8, 0);
            btnMinus.AccessibleName = "Decrease duration by one minute";
            btnMinus.Click += delegate { SetCustom(form, -1); };

            Card field = new Card();
            field.Dock = DockStyle.Fill;
            field.Radius = 10;
            field.Margin = new Padding(0);
            field.Padding = new Padding(8, 9, 8, 0);
            field.BackFill = Theme.Bg;

            TextBox num = new TextBox();
            num.Dock = DockStyle.Fill;
            num.Text = "30";
            num.TextAlign = HorizontalAlignment.Center;
            num.Font = (Font)Theme.Num(11.5f, FontStyle.Regular).Clone();
            num.ForeColor = Theme.Text;
            num.BackColor = Theme.Surface;
            num.BorderStyle = BorderStyle.None;
            num.MaxLength = 6;
            num.Margin = new Padding(0);
            num.AccessibleName = "Custom break duration in minutes, from 1 to 1440";
            field.Controls.Add(num);

            NWButton btnPlus = NewNWButton("", BtnVariant.Ghost, null, 2, true, 0, 8);
            btnPlus.AccessibleName = "Increase duration by one minute";
            btnPlus.Click += delegate { SetCustom(form, 1); };

            customRow.Controls.Add(btnMinus, 1, 0);
            customRow.Controls.Add(field, 2, 0);
            customRow.Controls.Add(btnPlus, 3, 0);

            r = AddRow(pad, "Abs", 20);
            Label errLabel = NewLabel("", 8.5f, Theme.Danger, false, 0, 0);
            pad.Controls.Add(errLabel, 0, r);

            // Sleek inline resume badge
            Card resumeCard = new Card();
            resumeCard.Dock = DockStyle.Fill;
            resumeCard.Radius = 10;
            resumeCard.Fill = Theme.Surface;
            resumeCard.BorderColor = Theme.BorderSoft;
            resumeCard.BackFill = Theme.Bg;
            resumeCard.Margin = new Padding(0);
            resumeCard.Padding = new Padding(12, 8, 12, 8);
            resumeCard.Ring = new Ring();

            Label resumeLabel = new Label();
            resumeLabel.Text = "Resumes automatically at 30m from now";
            resumeLabel.Font = (Font)Theme.UiSemibold(9.25f).Clone();
            resumeLabel.ForeColor = Theme.Cyan;
            resumeLabel.BackColor = Color.Transparent;
            resumeLabel.TextAlign = ContentAlignment.MiddleCenter;
            resumeLabel.Dock = DockStyle.Fill;
            resumeCard.Controls.Add(resumeLabel);

            Label dummyTime = new Label();
            dummyTime.Visible = false;
            dummyTime.Dock = DockStyle.None;
            dummyTime.Bounds = new Rectangle(0, 0, 0, 0);
            resumeCard.Controls.Add(dummyTime);
            resumeCard.TimeLabel = dummyTime;

            r = AddRow(pad, "Abs", 38);
            pad.Controls.Add(resumeCard, 0, r);

            // Footer
            AddRow(pad, "Fill", 0);
            r = AddRow(pad, "Abs", BTN_H);
            TableLayoutPanel actionRow = NewGrid(2);
            actionRow.ColumnStyles.Clear();
            AddCol(actionRow, "Abs", 96);
            AddCol(actionRow, "Fill", 0);
            AddRow(actionRow, "Fill", 0);
            pad.Controls.Add(actionRow, 0, r);

            NWButton btnCancel = NewNWButton("Cancel", BtnVariant.Ghost, null, 0, false, 8, 0);
            NWButton btnStart = NewNWButton("Start 30-minute break", BtnVariant.Primary,
                                            Theme.Cyan, 0, false, 0, 0);
            btnStart.Font = (Font)Theme.UiSemibold(10f).Clone();
            btnStart.AccessibleName = "Start the study break";
            actionRow.Controls.Add(btnCancel, 0, 0);
            actionRow.Controls.Add(btnStart, 1, 0);

            // Wiring
            form.Card = resumeCard;
            form.ResumeLabel = resumeLabel;
            form.NumBox = num;
            form.ErrLabel = errLabel;
            form.StartButton = btnStart;
            form.ChosenMinutes = 30;
            form.UsingCustom = false;
            form.BaseTime = DateTime.Now;

            num.TextChanged += delegate {
                int v;
                bool ok = int.TryParse(form.NumBox.Text, out v) && v >= 1 && v <= 1440;
                form.UsingCustom = true;
                foreach (NWButton pb in form.Presets) pb.Selected = false;
                if (!ok) {
                    form.ErrLabel.Text = string.IsNullOrWhiteSpace(form.NumBox.Text)
                        ? "" : "Enter a whole number from 1 to 1440.";
                    form.StartButton.Enabled = false;
                    return;
                }
                form.ErrLabel.Text = "";
                form.ChosenMinutes = v;
                SyncTiming(form, v, true);
                SyncAction(form, v);
            };

            btnCancel.Click += delegate { form.ChosenMinutes = 0; form.Close(); };
            btnStart.Click += delegate {
                int v;
                if (!int.TryParse(form.NumBox.Text, out v) || v < 1 || v > 1440) {
                    form.ErrLabel.Text = "Enter a whole number from 1 to 1440.";
                    form.NumBox.Focus();
                    return;
                }
                form.ChosenMinutes = v;
                form.Close();
            };

            Timer clock = new Timer();
            clock.Interval = 1000;
            clock.Tick += delegate {
                form.BaseTime = DateTime.Now;
                SyncTiming(form, form.ChosenMinutes, form.UsingCustom);
            };
            form.Clock = clock;

            form.AcceptButton = btnStart;
            form.CancelButton = btnCancel;
            form.FormClosed += delegate {
                if (form.Clock != null) {
                    try { form.Clock.Stop(); form.Clock.Dispose(); } catch { }
                    form.Clock = null;
                }
            };

            SyncTiming(form, 30, false);
            SyncAction(form, 30);
            FitToContent(form, pad, HEADER_H, FORM_W);
            return form;
        }

        // -----------------------------------------------------------------
        // Active break (live countdown)
        // -----------------------------------------------------------------
        public static ActiveForm NewActiveForm(DateTime expiresAt, int totalMinutes)
        {
            ActiveForm form = new ActiveForm();
            ConfigureBase(form, "NightWatch", 340);

            TableLayoutPanel outer = NewGrid(1);
            outer.BackColor = Theme.Bg;
            form.Controls.Add(outer);

            AddRow(outer, "Abs", HEADER_H);
            NewHeader(outer, "BREAK ACTIVE", Theme.Success);

            TableLayoutPanel pad = NewGrid(1);
            pad.BackColor = Theme.Bg;
            pad.Padding = new Padding(26, 18, 26, 22);
            AddRow(outer, "Fill", 0);
            outer.Controls.Add(pad, 0, 1);

            int total = Math.Max(1, totalMinutes);

            // Title
            int r = AddRow(pad, "Auto", 0);
            Label title = new Label();
            title.Text = "You're on a break";
            title.Font = (Font)Theme.UiSemibold(14f).Clone();
            title.ForeColor = Theme.Text;
            title.BackColor = Color.Transparent;
            title.AutoSize = true;
            title.Dock = DockStyle.Fill;
            title.Margin = new Padding(0, 0, 0, 3);
            pad.Controls.Add(title, 0, r);

            // Subtitle
            r = AddRow(pad, "Auto", 0);
            Label subtitle = new Label();
            subtitle.Text = "Break ends at " + expiresAt.ToString("HH:mm:ss") + " (" + total + " min total)";
            subtitle.Font = (Font)Theme.Ui(8.75f, FontStyle.Regular).Clone();
            subtitle.ForeColor = Theme.TextDim;
            subtitle.BackColor = Color.Transparent;
            subtitle.AutoSize = true;
            subtitle.Dock = DockStyle.Fill;
            subtitle.Margin = new Padding(0, 0, 0, 16);
            pad.Controls.Add(subtitle, 0, r);

            // Centered circular progress ring inside a sleek card
            r = AddRow(pad, "Abs", 156);
            Card card = new Card();
            card.Dock = DockStyle.Fill;
            card.Radius = 14;
            card.Fill = Theme.Surface;
            card.BorderColor = Theme.BorderSoft;
            card.BackFill = Theme.Bg;
            card.GlowStrength = 10;
            card.GlowColor = Theme.Success;
            card.Margin = new Padding(0);
            card.Padding = new Padding(12);

            TableLayoutPanel ringGrid = NewGrid(3);
            ringGrid.ColumnStyles.Clear();
            AddCol(ringGrid, "Fill", 0);
            AddCol(ringGrid, "Abs", 132);
            AddCol(ringGrid, "Fill", 0);
            ringGrid.RowStyles.Clear();
            AddRow(ringGrid, "Fill", 0);
            ringGrid.BackColor = Theme.Surface;
            ringGrid.Margin = new Padding(0);

            Ring ring = new Ring();
            ring.Dock = DockStyle.Fill;
            ring.Thickness = 8f;
            ring.Accent = Theme.Success;
            ring.Track = Theme.BorderSoft;
            ring.BackFill = card.Fill;
            ring.CenterBig = total.ToString();
            ring.CenterSmall = "MIN LEFT";
            ring.Value = 1.0;
            ring.AccessibleName = "Break countdown timer";
            ringGrid.Controls.Add(ring, 1, 0);

            Label timeLabel = new Label();
            timeLabel.Text = expiresAt.ToString("HH:mm:ss");
            timeLabel.Visible = false;
            timeLabel.Dock = DockStyle.None;
            timeLabel.Bounds = new Rectangle(0, 0, 0, 0);
            card.Controls.Add(timeLabel);
            card.Controls.Add(ringGrid);

            card.Ring = ring;
            card.TimeLabel = timeLabel;
            pad.Controls.Add(card, 0, r);

            // Spacer
            AddRow(pad, "Abs", 16);

            // Action row: Keep break & End break now
            r = AddRow(pad, "Abs", BTN_H);
            TableLayoutPanel split = NewGrid(2);
            split.ColumnStyles.Clear();
            AddCol(split, "Percent", 50f);
            AddCol(split, "Percent", 50f);
            split.RowStyles.Clear();
            AddRow(split, "Fill", 0);
            split.Margin = new Padding(0);
            pad.Controls.Add(split, 0, r);

            NWButton btnKeep = NewNWButton("Keep break", BtnVariant.Ghost, null, 0, false, 0, 6);
            NWButton btnEnd = NewNWButton("End break now", BtnVariant.Danger, Theme.Danger, 0, false, 6, 0);
            btnKeep.Font = (Font)Theme.UiSemibold(10f).Clone();
            btnEnd.Font = (Font)Theme.UiSemibold(10f).Clone();
            btnKeep.AccessibleName = "Keep the study break running";
            btnEnd.AccessibleName = "End the study break now and resume protection";
            split.Controls.Add(btnKeep, 0, 0);
            split.Controls.Add(btnEnd, 1, 0);

            form.Card = card;
            form.SubtitleLabel = subtitle;
            form.KeepButton = btnKeep;
            form.EndNow = false;
            btnKeep.Click += delegate { form.EndNow = false; form.Close(); };
            btnEnd.Click += delegate { form.EndNow = true; form.Close(); };

            DateTime endInstant = expiresAt;
            int totalM = total;

            Action update = delegate {
                TimeSpan left = endInstant - DateTime.Now;
                if (left.TotalSeconds < 0) left = TimeSpan.Zero;
                int mins = (int)Math.Ceiling(left.TotalMinutes);
                if (mins < 0) mins = 0;

                timeLabel.Text = endInstant.ToString("HH:mm:ss");
                if (form.SubtitleLabel != null) {
                    form.SubtitleLabel.Text = "Break ends at " + endInstant.ToString("HH:mm:ss") + " (" + totalM + " min total)";
                }
                ring.CenterBig = mins.ToString();
                double frac = left.TotalMinutes / totalM;
                ring.Value = Math.Max(0.0, Math.Min(1.0, frac));
            };

            Timer timer = new Timer();
            timer.Interval = 250;
            timer.Tick += delegate { update(); };
            update();

            form.Clock = timer;
            form.AcceptButton = btnKeep;
            form.CancelButton = btnKeep;
            form.FormClosed += delegate {
                if (form.Clock != null) {
                    try { form.Clock.Stop(); form.Clock.Dispose(); } catch { }
                    form.Clock = null;
                }
            };
            FitToContent(form, pad, HEADER_H, FORM_W);
            return form;
        }

        // -----------------------------------------------------------------
        // Status card (break started / protection re-armed)
        // -----------------------------------------------------------------
        public static Form NewStatusForm(string kicker, string headline, string detail,
                                         string timeLine, string footNote, Color tint,
                                         string ringBig, string buttonText)
        {
            Form form = new Form();
            ConfigureBase(form, "NightWatch", 340);

            TableLayoutPanel outer = NewGrid(1);
            outer.BackColor = Theme.Bg;
            form.Controls.Add(outer);

            AddRow(outer, "Abs", HEADER_H);
            NewHeader(outer, kicker, tint);

            TableLayoutPanel pad = NewGrid(1);
            pad.BackColor = Theme.Bg;
            pad.Padding = new Padding(22, 20, 22, 22);
            AddRow(outer, "Fill", 0);
            outer.Controls.Add(pad, 0, 1);

            // AutoSize row: a fixed row clipped the headline to 6px and the
            // text was invisible. Let the row take the label's own height.
            int r = AddRow(pad, "Auto", 0);
            Label hl = new Label();
            hl.Text = headline;
            hl.Font = (Font)Theme.UiSemibold(13.5f).Clone();
            hl.ForeColor = Theme.Text;
            hl.BackColor = Color.Transparent;
            hl.AutoSize = true;
            hl.Dock = DockStyle.Fill;
            hl.Margin = new Padding(0, 0, 0, 14);
            pad.Controls.Add(hl, 0, r);

            r = AddRow(pad, "Abs", 186);
            Card card = NewTimingCard("AUTO-OFF AT", timeLine, detail, footNote,
                tint, ringBig, "MIN", 1.0);
            pad.Controls.Add(card, 0, r);

            AddRow(pad, "Fill", 0);
            r = AddRow(pad, "Abs", BTN_H);
            NWButton btn = NewNWButton(buttonText, BtnVariant.Primary, tint, 0, false, 0, 0);
            btn.Font = (Font)Theme.UiSemibold(10f).Clone();
            btn.Click += delegate { form.Close(); };
            pad.Controls.Add(btn, 0, r);

            form.AcceptButton = btn;
            form.CancelButton = btn;
            FitToContent(form, pad, HEADER_H, FORM_W);
            return form;
        }
    }

    // ==================================================================
    // A small, strict JSON reader for the flat object NightWatch writes.
    //
    // The state file used to be searched with raw substring matching
    // (json.Contains("\"Active\": true")), which matched values that were
    // not the field at all, and which could not tell a boolean from the
    // STRING "false". This parser reads the object properly and keeps the
    // JSON type of every value, so the C# side and the PowerShell side
    // agree on exactly what a valid break state is.
    // ==================================================================
    internal static class FlatJson
    {
        public static bool TryParseObject(string text, out Dictionary<string, object> result)
        {
            result = null;
            if (string.IsNullOrEmpty(text)) return false;
            int i = 0;
            object value;
            if (!ParseValue(text, ref i, out value)) return false;
            SkipWhitespace(text, ref i);
            if (i != text.Length) return false;
            var dict = value as Dictionary<string, object>;
            if (dict == null) return false;
            result = dict;
            return true;
        }

        /// <summary>Returns the value only when it really is a JSON boolean.</summary>
        public static bool TryGetBool(Dictionary<string, object> obj, string key, out bool value)
        {
            value = false;
            if (obj == null) return false;
            object raw;
            if (!obj.TryGetValue(key, out raw)) return false;
            if (!(raw is bool)) return false;
            value = (bool)raw;
            return true;
        }

        /// <summary>Returns the value only when it really is a JSON number.</summary>
        public static bool TryGetInt64(Dictionary<string, object> obj, string key, out long value)
        {
            value = 0;
            if (obj == null) return false;
            object raw;
            if (!obj.TryGetValue(key, out raw)) return false;
            if (raw is long) { value = (long)raw; return true; }
            if (raw is double) {
                double d = (double)raw;
                if (Math.Abs(d) > 9.2e18) return false;
                value = (long)d;
                return true;
            }
            return false;
        }

        /// <summary>Returns the value only when it really is a JSON string.</summary>
        public static bool TryGetString(Dictionary<string, object> obj, string key, out string value)
        {
            value = null;
            if (obj == null) return false;
            object raw;
            if (!obj.TryGetValue(key, out raw)) return false;
            if (!(raw is string)) return false;
            value = (string)raw;
            return true;
        }

        private static void SkipWhitespace(string s, ref int i)
        {
            while (i < s.Length && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n')) i++;
        }

        private static bool Literal(string s, int i, string lit)
        {
            if (i + lit.Length > s.Length) return false;
            return string.CompareOrdinal(s, i, lit, 0, lit.Length) == 0;
        }

        private static bool ParseValue(string s, ref int i, out object value)
        {
            SkipWhitespace(s, ref i);
            if (i >= s.Length) { value = null; return false; }
            char c = s[i];
            if (c == '{') return ParseObject(s, ref i, out value);
            if (c == '[') return ParseArray(s, ref i, out value);
            if (c == '"') {
                string str;
                if (!ParseString(s, ref i, out str)) { value = null; return false; }
                value = str;
                return true;
            }
            if (c == 't' && Literal(s, i, "true")) { i += 4; value = true; return true; }
            if (c == 'f' && Literal(s, i, "false")) { i += 5; value = false; return true; }
            if (c == 'n' && Literal(s, i, "null")) { i += 4; value = null; return true; }
            return ParseNumber(s, ref i, out value);
        }

        private static bool ParseObject(string s, ref int i, out object value)
        {
            var dict = new Dictionary<string, object>(StringComparer.Ordinal);
            i++; // '{'
            SkipWhitespace(s, ref i);
            if (i < s.Length && s[i] == '}') { i++; value = dict; return true; }
            while (true)
            {
                SkipWhitespace(s, ref i);
                string key;
                if (!ParseString(s, ref i, out key)) { value = null; return false; }
                SkipWhitespace(s, ref i);
                if (i >= s.Length || s[i] != ':') { value = null; return false; }
                i++;
                object item;
                if (!ParseValue(s, ref i, out item)) { value = null; return false; }
                dict[key] = item;
                SkipWhitespace(s, ref i);
                if (i < s.Length && s[i] == ',') { i++; continue; }
                if (i < s.Length && s[i] == '}') { i++; value = dict; return true; }
                value = null;
                return false;
            }
        }

        private static bool ParseArray(string s, ref int i, out object value)
        {
            var list = new List<object>();
            i++; // '['
            SkipWhitespace(s, ref i);
            if (i < s.Length && s[i] == ']') { i++; value = list; return true; }
            while (true)
            {
                object item;
                if (!ParseValue(s, ref i, out item)) { value = null; return false; }
                list.Add(item);
                SkipWhitespace(s, ref i);
                if (i < s.Length && s[i] == ',') { i++; continue; }
                if (i < s.Length && s[i] == ']') { i++; value = list; return true; }
                value = null;
                return false;
            }
        }

        private static bool ParseString(string s, ref int i, out string value)
        {
            value = null;
            if (i >= s.Length || s[i] != '"') return false;
            i++;
            var sb = new StringBuilder();
            while (i < s.Length)
            {
                char c = s[i];
                if (c == '"') { i++; value = sb.ToString(); return true; }
                if (c == '\\')
                {
                    i++;
                    if (i >= s.Length) return false;
                    char e = s[i];
                    switch (e)
                    {
                        case '"': sb.Append('"'); break;
                        case '\\': sb.Append('\\'); break;
                        case '/': sb.Append('/'); break;
                        case 'b': sb.Append('\b'); break;
                        case 'f': sb.Append('\f'); break;
                        case 'n': sb.Append('\n'); break;
                        case 'r': sb.Append('\r'); break;
                        case 't': sb.Append('\t'); break;
                        case 'u':
                            if (i + 4 >= s.Length) return false;
                            int code;
                            if (!int.TryParse(s.Substring(i + 1, 4), NumberStyles.HexNumber,
                                              CultureInfo.InvariantCulture, out code)) return false;
                            sb.Append((char)code);
                            i += 4;
                            break;
                        default: return false;
                    }
                    i++;
                    continue;
                }
                sb.Append(c);
                i++;
            }
            return false;
        }

        private static bool ParseNumber(string s, ref int i, out object value)
        {
            int start = i;
            if (i < s.Length && (s[i] == '-' || s[i] == '+')) i++;
            bool any = false;
            bool isDouble = false;
            while (i < s.Length)
            {
                char c = s[i];
                if (c >= '0' && c <= '9') { any = true; i++; continue; }
                if (c == '.' || c == 'e' || c == 'E' || c == '-' || c == '+') { isDouble = true; i++; continue; }
                break;
            }
            if (!any) { value = null; return false; }
            string text = s.Substring(start, i - start);
            if (!isDouble)
            {
                long l;
                if (long.TryParse(text, NumberStyles.Integer, CultureInfo.InvariantCulture, out l))
                {
                    value = l;
                    return true;
                }
            }
            double d;
            if (double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out d))
            {
                value = d;
                return true;
            }
            value = null;
            return false;
        }
    }

    // ==================================================================
    // Standalone high-performance executable entry point.
    //
    // Allows compiling NWCore.cs directly into StudyBreak.exe (winexe),
    // opening the UI instantly (<50ms) without invoking the PowerShell
    // runtime, while maintaining full compatibility when compiled as a DLL.
    // ==================================================================
    public static class Program
    {
        /// <summary>
        /// The state lives in the signed-in user's own profile.
        ///
        /// It used to live in C:\ProgramData\NightWatch, a machine-wide
        /// folder that had to be opened up to BUILTIN\Users so that a
        /// non-elevated run could append to the log. Any local account
        /// could then rewrite break_state.json - and a forged "Active":
        /// true with a far-future expiry switches the sentinel off for
        /// good. The user's own profile is writable by that user, SYSTEM
        /// and the administrators, and by nobody else.
        /// </summary>
        private static readonly string StatePath = BuildStatePath();

        /// <summary>The machine-wide folder used by earlier versions.</summary>
        private static readonly string LegacyStatePath = @"C:\ProgramData\NightWatch\break_state.json";

        private static string BuildStatePath()
        {
            string local = "";
            try { local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData); }
            catch { }
            if (string.IsNullOrEmpty(local)) local = Environment.GetEnvironmentVariable("LOCALAPPDATA");
            if (string.IsNullOrEmpty(local)) local = Path.GetTempPath();
            return Path.Combine(local, "NightWatch", "break_state.json");
        }

        [STAThread]
        public static void Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Theme.DetectReducedMotion();

            // Load brand artwork and window icon if present
            try {
                string baseDir = AppDomain.CurrentDomain.BaseDirectory;
                string assets = Path.Combine(baseDir, "assets");
                string ico = Path.Combine(assets, "icon.ico");
                if (File.Exists(ico)) {
                    try { UI.SetIcon(new Icon(ico)); } catch { }
                }
                string iconPng = Path.Combine(assets, "icon.png");
                if (File.Exists(iconPng)) {
                    try {
                        using (var raw = (Bitmap)Image.FromFile(iconPng)) {
                            Bitmap tile = new Bitmap(128, 128, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
                            using (Graphics g = Graphics.FromImage(tile)) {
                                g.SmoothingMode = SmoothingMode.AntiAlias;
                                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                                g.Clear(Color.Transparent);
                                int d = 26;
                                using (GraphicsPath clip = new GraphicsPath()) {
                                    clip.AddArc(0, 0, d, d, 180, 90);
                                    clip.AddArc(128 - d, 0, d, d, 270, 90);
                                    clip.AddArc(128 - d, 128 - d, d, d, 0, 90);
                                    clip.AddArc(0, 128 - d, d, d, 90, 90);
                                    clip.CloseFigure();
                                    g.SetClip(clip);
                                    g.DrawImage(raw, new Rectangle(0, 0, 128, 128), new Rectangle(0, 0, raw.Width, raw.Height), GraphicsUnit.Pixel);
                                }
                            }
                            Theme.SetBrandImage(tile);
                        }
                    } catch { }
                }
            } catch { }

            // Check existing break state
            bool isActive = false;
            int durationMinutes = 30;
            DateTime expiresAt = DateTime.Now.AddMinutes(30);

            // The boot-session fingerprint. GetTickCount64, not
            // Environment.TickCount: the latter is a signed 32-bit int
            // that wraps every 24.8 days, and the wrapped value stays
            // negative when widened to long - so every "is this break
            // still from the current boot session?" comparison would fail
            // the wrong way and a running break would be thrown away.
            long bootUptimeMs = Uptime.Ms;

            // The per-user state wins; the machine-wide folder is consulted
            // only when the per-user file does not exist yet, so an upgrade
            // does not throw away a break that is already running.
            string[] candidates = File.Exists(StatePath)
                ? new string[] { StatePath }
                : new string[] { LegacyStatePath };

            foreach (string candidate in candidates)
            {
                if (!File.Exists(candidate)) continue;
                string json;
                try { json = File.ReadAllText(candidate); }
                catch { continue; }

                Dictionary<string, object> fields;
                if (!FlatJson.TryParseObject(json, out fields)) continue;

                bool active;
                if (!FlatJson.TryGetBool(fields, "Active", out active)) continue;
                if (!active) continue;

                long storedUptime;
                if (!FlatJson.TryGetInt64(fields, "BootUptimeMs", out storedUptime)) continue;
                if (storedUptime > bootUptimeMs) continue;

                string expiryText;
                if (!FlatJson.TryGetString(fields, "ExpiresAt", out expiryText)) continue;
                DateTime exp;
                if (!DateTime.TryParse(expiryText, CultureInfo.InvariantCulture,
                                       DateTimeStyles.RoundtripKind, out exp)) continue;
                if (DateTime.Now > exp) continue;
                // A break may not claim more than 24 hours of remaining
                // validity. The dialog never offers more than 1440
                // minutes, so a state that does is not one of ours - it
                // is the shape a forged "switch the sentinel off for
                // good" file takes.
                if ((exp - DateTime.Now) > TimeSpan.FromHours(24)) continue;

                isActive = true;
                expiresAt = exp;

                long durationValue;
                if (FlatJson.TryGetInt64(fields, "DurationMinutes", out durationValue) &&
                    durationValue > 0 && durationValue <= 1440)
                {
                    durationMinutes = (int)durationValue;
                }
                break;
            }

            if (isActive) {
                ActiveForm activeForm = UI.NewActiveForm(expiresAt, durationMinutes);
                if (activeForm.Clock != null) activeForm.Clock.Start();
                Application.Run(activeForm);

                if (activeForm.EndNow) {
                    SaveInactive();
                    try { System.Media.SystemSounds.Asterisk.Play(); } catch { }
                }
                return;
            }

            PickerForm picker = UI.NewPickerForm();
            if (picker.Clock != null) picker.Clock.Start();
            Application.Run(picker);

            int minutes = picker.ChosenMinutes;
            if (minutes < 1 || minutes > 1440) return;

            DateTime newExpiry = DateTime.Now.AddMinutes(minutes);
            SaveActive(minutes, newExpiry, bootUptimeMs);
            try { System.Media.SystemSounds.Asterisk.Play(); } catch { }
        }

        private static void SaveActive(int minutes, DateTime expiresAt, long uptime)
        {
            try
            {
                string json = string.Format(
                    "{{\r\n  \"Active\": true,\r\n  \"Timestamp\": \"{0:o}\",\r\n  \"Mode\": \"OnBreak\",\r\n  \"DurationMinutes\": {1},\r\n  \"ExpiresAt\": \"{2:o}\",\r\n  \"BootUptimeMs\": {3}\r\n}}",
                    DateTime.Now, minutes, expiresAt, uptime);
                WriteStateAtomic(json);
            }
            catch { }
        }

        private static void SaveInactive()
        {
            try
            {
                string json = string.Format(
                    "{{\r\n  \"Active\": false,\r\n  \"Timestamp\": \"{0:o}\",\r\n  \"Mode\": \"Working\"\r\n}}",
                    DateTime.Now);
                WriteStateAtomic(json);
            }
            catch { }
        }

        /// <summary>
        /// Writes the state file without ever leaving it half-written.
        ///
        /// File.WriteAllText truncates the target and then writes it. A
        /// crash, a power cut or a full disk between those two steps leaves
        /// a broken JSON file, the break is then unreadable, it is thrown
        /// away, and the machine shuts down a user who is sitting on a
        /// break. Writing to a temporary name in the same folder and
        /// moving it over the target means the file is either the old one
        /// or the new one, never half of either.
        /// </summary>
        private static void WriteStateAtomic(string json)
        {
            string dir = Path.GetDirectoryName(StatePath);
            if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir))
            {
                Directory.CreateDirectory(dir);
            }

            // Refuse to write through a reparse point. A symlink planted
            // in a writable folder would otherwise turn this write into an
            // arbitrary-file overwrite, because WriteAllText follows the
            // link.
            try
            {
                var info = new FileInfo(StatePath);
                if (info.Exists && (info.Attributes & FileAttributes.ReparsePoint) != 0)
                {
                    throw new IOException("Refusing to write through a reparse point: " + StatePath);
                }
            }
            catch (FileNotFoundException) { }

            // A UNIQUE temp name. The dialog and the elevated sentinel both
            // write the same state file, and a fixed name means one can
            // move the other's half-written content into place.
            string tmp = StatePath + "." + System.Diagnostics.Process.GetCurrentProcess().Id
                       + "." + Guid.NewGuid().ToString("N") + ".tmp";
            File.WriteAllText(tmp, json, new UTF8Encoding(false));
            try
            {
                if (File.Exists(StatePath))
                {
                    File.Replace(tmp, StatePath, null);
                }
                else
                {
                    File.Move(tmp, StatePath);
                }
            }
            catch
            {
                try { if (File.Exists(StatePath)) File.Delete(StatePath); } catch { }
                File.Move(tmp, StatePath);
            }
        }
    }
}