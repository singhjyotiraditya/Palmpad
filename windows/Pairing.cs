// The pairing window, drawn like Sources/PairingView.swift and Brand.swift: a grey page,
// white rounded cards, black pills and the Figtree font.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

namespace Palmpad
{
    static class Brand
    {
        public static readonly Color Background = Color.FromArgb(0xf1, 0xf2, 0xf3), Card = Color.White, Ink = Color.Black,
            Text = Color.FromArgb(0x2a, 0x2a, 0x2a), Muted = Color.FromArgb(0x6a, 0x6a, 0x6e), Good = Color.FromArgb(0x2f, 0x9e, 0x62);

        static readonly PrivateFontCollection fonts = new PrivateFontCollection();
        static readonly Dictionary<string, FontFamily> families = new Dictionary<string, FontFamily>();

        static FontFamily Family(string weight)
        {
            FontFamily family;
            if (families.TryGetValue(weight, out family)) return family;
            using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("Figtree-" + weight + ".ttf"))
            {
                if (stream != null)
                {
                    var bytes = new byte[stream.Length];
                    stream.Read(bytes, 0, bytes.Length);
                    var memory = Marshal.AllocCoTaskMem(bytes.Length); // kept for as long as the app runs
                    Marshal.Copy(bytes, 0, memory, bytes.Length);
                    var one = new PrivateFontCollection();
                    one.AddMemoryFont(memory, bytes.Length);
                    family = one.Families[0];
                }
            }
            families[weight] = family;
            return family;
        }

        /// Figtree, the website's font; Segoe UI if the app was built without it.
        public static Font Font(float size, string weight)
        {
            var family = Family(weight);
            if (family != null)
            {
                var style = family.IsStyleAvailable(FontStyle.Regular) ? FontStyle.Regular : FontStyle.Bold;
                return new Font(family, size, style, GraphicsUnit.Pixel);
            }
            return new Font("Segoe UI", size, weight == "Medium" ? FontStyle.Regular : FontStyle.Bold, GraphicsUnit.Pixel);
        }

        public static GraphicsPath Rounded(RectangleF r, float radius)
        {
            var path = new GraphicsPath();
            float d = radius * 2;
            path.AddArc(r.X, r.Y, d, d, 180, 90);
            path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            path.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        public static void Fill(Graphics g, Color color, RectangleF r, float radius)
        {
            using (var path = Rounded(r, radius))
            using (var brush = new SolidBrush(color)) g.FillPath(brush, path);
        }

        /// The black rounded tile with the "P", designed on a 128-point square.
        public static void Tile(Graphics g, RectangleF r)
        {
            Fill(g, Ink, r, r.Width * 30 / 128);
            var state = g.Save();
            g.TranslateTransform(r.X, r.Y);
            g.ScaleTransform(r.Width / 128, r.Height / 128);
            using (var pen = new Pen(Color.White, 12) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round })
            using (var path = new GraphicsPath())
            {
                path.AddLine(38, 101, 38, 49);
                path.AddArc(38, 31, 36, 36, 180, 90);
                path.AddArc(56, 31, 36, 36, 270, 90);
                path.AddArc(56, 49, 36, 36, 0, 90);
                path.AddLine(74, 85, 38, 85);
                g.DrawPath(pen, path);
            }
            g.FillEllipse(Brushes.White, 56, 49, 18, 18);
            g.Restore(state);
        }
    }

    class PairingForm : Form
    {
        const int Wide = 372, Tall = 517;
        static readonly RectangleF NewCodeButton = new RectangleF(18, 455, 336, 44);
        static readonly RectangleF LinkArea = new RectangleF(38, 410, 296, 22);

        [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);

        readonly Server server;
        readonly NotifyIcon tray = new NotifyIcon();
        readonly float scale = (float)Native.Scale();
        string address, url = "";
        Bitmap code;
        int phones;
        bool quitting;
        bool byNumber; // the QR code holds the PC's name, unless the phone can't find it that way

        public PairingForm(Server server)
        {
            this.server = server;
            Text = "Palmpad";
            ClientSize = new Size((int)(Wide * scale), (int)(Tall * scale));
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Brand.Background;
            DoubleBuffered = true;

            using (var icon = Page.Icon())
            using (var small = new Bitmap(icon, 32, 32))
                Icon = System.Drawing.Icon.FromHandle(small.GetHicon());
            tray.Icon = Icon;
            tray.Text = "Palmpad";
            tray.Visible = true;
            tray.ContextMenu = new ContextMenu(new[]
            {
                new MenuItem("Show QR code", delegate { Reveal(); }),
                new MenuItem("Phone can't connect? Use the IP address", (item, e) =>
                {
                    byNumber = ((MenuItem)item).Checked = !byNumber;
                    Redraw(true);
                    Reveal();
                }),
                new MenuItem("Quit Palmpad", delegate { quitting = true; Close(); }),
            });
            tray.DoubleClick += delegate { Reveal(); };

            var timer = new System.Windows.Forms.Timer { Interval = 2000 };
            timer.Tick += delegate { Redraw(false); };
            timer.Start();
            Load += delegate
            {
                server.Ui = SynchronizationContext.Current;
                server.Changed = () => { if (IsHandleCreated) BeginInvoke((Action)(() => Redraw(false))); };
                Redraw(true);
            };
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            // Windows 11 can colour the title bar to match the page; older versions ignore this.
            int colour = 0x00f3f2f1;
            DwmSetWindowAttribute(Handle, 35, ref colour, 4);
        }

        void Reveal()
        {
            Show();
            WindowState = FormWindowState.Normal;
            Activate();
        }

        void NewCode()
        {
            server.Token = Program.NewToken();
            Program.SaveToken(server.Token);
            server.DisconnectAll();
            Redraw(true);
        }

        /// The address of the network this PC uses to reach the internet, normally the Wi-Fi.
        static string LocalAddress()
        {
            foreach (var network in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (network.OperationalStatus != OperationalStatus.Up || network.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                var properties = network.GetIPProperties();
                if (properties.GatewayAddresses.Count == 0) continue;
                foreach (var address in properties.UnicastAddresses)
                    if (address.Address.AddressFamily == AddressFamily.InterNetwork) return address.Address.ToString();
            }
            return null;
        }

        void Redraw(bool force)
        {
            var now = LocalAddress();
            if (force || now != address)
            {
                address = now;
                // The name stays the same when the router hands out a new IP address.
                var host = byNumber ? now : Dns.GetHostName().ToLowerInvariant() + ".local";
                url = now == null ? "" : "http://" + host + ":" + Program.DefaultPort + "/#" + server.Token;
                if (code != null) code.Dispose();
                code = now == null ? null : Qr.Image(url, 8);
            }
            phones = server.Phones;
            Invalidate();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.ScaleTransform(scale, scale);
            Draw(e.Graphics, code, url, phones);
        }

        static void Write(Graphics g, string text, float size, string weight, Color color, RectangleF area, StringAlignment align)
        {
            using (var font = Brand.Font(size, weight))
            using (var brush = new SolidBrush(color))
            using (var format = new StringFormat(StringFormat.GenericTypographic))
            {
                format.Alignment = align;
                format.LineAlignment = StringAlignment.Center;
                format.Trimming = StringTrimming.EllipsisCharacter;
                format.FormatFlags = StringFormatFlags.NoClip;
                if (area == LinkArea) format.FormatFlags |= StringFormatFlags.NoWrap;
                g.DrawString(text, font, brush, area, format);
            }
        }

        public static void Draw(Graphics g, Bitmap code, string url, int phones)
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
            g.Clear(Brand.Background);

            Brand.Tile(g, new RectangleF(22, 10, 34, 34));
            Write(g, "palmpad.", 25, "ExtraBold", Brand.Ink, new RectangleF(66, 9, 170, 34), StringAlignment.Near);

            var words = phones == 0 ? "No phone yet" : phones == 1 ? "1 phone" : phones + " phones";
            float width;
            using (var font = Brand.Font(13, "SemiBold")) width = g.MeasureString(words, font, 300, StringFormat.GenericTypographic).Width + 42;
            var pill = new RectangleF(350 - width, 11, width, 32);
            Brand.Fill(g, Brand.Card, pill, 16);
            using (var dot = new SolidBrush(phones == 0 ? Color.FromArgb(199, 199, 199) : Brand.Good)) g.FillEllipse(dot, pill.X + 13, 23, 8, 8);
            Write(g, words, 13, "SemiBold", Brand.Text, new RectangleF(pill.X + 28, 11, width - 26, 32), StringAlignment.Near);

            Brand.Fill(g, Brand.Card, new RectangleF(18, 58, 336, 385), 28);
            Write(g, "scan to connect.", 21, "ExtraBold", Brand.Ink, new RectangleF(38, 76, 296, 28), StringAlignment.Center);

            var square = new RectangleF(70, 116, 232, 232);
            if (code != null)
            {
                var state = g.Save();
                g.InterpolationMode = InterpolationMode.NearestNeighbor;
                g.PixelOffsetMode = PixelOffsetMode.Half;
                // The picture has a 4-module white border, which the card already provides.
                int border = 32;
                g.DrawImage(code, square, new RectangleF(border, border, code.Width - border * 2, code.Height - border * 2), GraphicsUnit.Pixel);
                g.Restore(state);
                float size = square.Width * 0.18f;
                var middle = new RectangleF(square.X + (square.Width - size) / 2, square.Y + (square.Height - size) / 2, size, size);
                Brand.Fill(g, Brand.Card, RectangleF.Inflate(middle, 4, 4), 12);
                Brand.Tile(g, middle);
            }
            Write(g, code == null ? "Connect this PC to Wi-Fi." : "Point your iPhone camera at this.\nSame Wi-Fi as your PC.",
                13, "Medium", Brand.Muted, new RectangleF(38, 360, 296, 38), StringAlignment.Center);
            Write(g, url, 11, "Medium", Brand.Muted, LinkArea, StringAlignment.Center);

            Brand.Fill(g, Brand.Card, NewCodeButton, 22);
            Write(g, "New code  \u00b7  disconnects phones", 13, "Bold", Brand.Text, NewCodeButton, StringAlignment.Center);
        }

        PointF Unscaled(Point p) { return new PointF(p.X / scale, p.Y / scale); }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            var at = Unscaled(e.Location);
            Cursor = NewCodeButton.Contains(at) || LinkArea.Contains(at) ? Cursors.Hand : Cursors.Default;
        }

        protected override void OnMouseClick(MouseEventArgs e)
        {
            var at = Unscaled(e.Location);
            if (e.Button != MouseButtons.Left) return;
            if (NewCodeButton.Contains(at)) NewCode();
            else if (LinkArea.Contains(at) && url.Length > 0) Clipboard.SetText(url);
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            // Closing the window keeps Palmpad running near the clock.
            if (!quitting && e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                Hide();
                tray.ShowBalloonTip(3000, "Palmpad is still running", "Right-click the icon near the clock to quit.", ToolTipIcon.Info);
                return;
            }
            tray.Visible = false;
            base.OnFormClosing(e);
        }
    }
}
