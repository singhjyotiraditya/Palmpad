// The screen preview on the phone. Sends the same pictures as Sources/Screen.swift and Server.swift,
// scrambled so others on the Wi-Fi can't see the screen.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Threading;
using System.Windows.Forms;

namespace Palmpad
{
    /// What one phone has been shown.
    class Preview
    {
        /// How wide the zoomed view is, in pixels before Windows screen scaling.
        const int ZoomWidth = 520;

        readonly object gate = new object();
        readonly Dictionary<uint, Rectangle> shown = new Dictionary<uint, Rectangle>(); // which part of the screen each recent picture showed
        uint count;
        bool capturing, following;
        DateTime lastWatched;

        /// Takes a picture on a background thread and sends it, one at a time.
        public void Send(Client client, string token, bool full, double ratio, bool fake)
        {
            lock (gate)
            {
                lastWatched = DateTime.UtcNow;
                if (!following)
                {
                    following = true;
                    new Thread(() => Follow(client)) { IsBackground = true }.Start();
                }
                if (capturing || double.IsNaN(ratio)) return;
                capturing = true;
            }
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    Rectangle rect;
                    SizeF visible;
                    var jpeg = Capture(full, ratio, fake, out rect, out visible);
                    var contents = new MemoryStream();
                    foreach (float value in new float[] { rect.X, rect.Y, rect.Width, rect.Height, visible.Width, visible.Height })
                    {
                        var bytes = BitConverter.GetBytes(value);
                        Array.Reverse(bytes); // the page reads big-endian
                        contents.Write(bytes, 0, 4);
                    }
                    contents.Write(jpeg, 0, jpeg.Length);
                    uint id;
                    lock (gate)
                    {
                        id = ++count;
                        shown[id] = rect;
                        shown.Remove(id - 8);
                    }
                    client.Frame(2, Secret.SealBytes(token, "screen:" + client.Nonce, id, contents.ToArray()));
                }
                catch (Exception)
                {
                    // A locked PC can't be captured, and the phone may have left. Neither may stop Palmpad.
                    try { client.Send("t", "noscreen"); }
                    catch (Exception) { }
                }
                finally { lock (gate) capturing = false; }
            });
        }

        /// While the phone shows the preview, tells it where the pointer is. These messages are
        /// tiny, so the pointer stays smooth between pictures.
        void Follow(Client client)
        {
            var sent = new Point(int.MinValue, 0);
            try
            {
                while (true)
                {
                    lock (gate)
                        if ((DateTime.UtcNow - lastWatched).TotalSeconds >= 2) { following = false; return; }
                    var now = Cursor.Position;
                    if (now != sent) client.Send("t", "ptr", "x", now.X, "y", (sent = now).Y);
                    Thread.Sleep(16);
                }
            }
            catch (Exception)
            {
                lock (gate) following = false;
            }
        }

        /// The spot on the screen for a tap at (x, y), both 0 to 1, on picture number id.
        public bool Spot(uint id, double x, double y, out Point spot)
        {
            spot = Point.Empty;
            Rectangle rect;
            lock (gate)
                if (!shown.TryGetValue(id, out rect)) return false;
            if (!(x >= 0 && x <= 1 && y >= 0 && y <= 1)) return false;
            spot = new Point(rect.X + Math.Min((int)(x * rect.Width), rect.Width - 1),
                             rect.Y + Math.Min((int)(y * rect.Height), rect.Height - 1));
            return true;
        }

        /// The whole monitor the pointer is on, or the area around the pointer.
        public static byte[] Capture(bool full, double ratio, bool fake, out Rectangle rect, out SizeF visible)
        {
            var point = Cursor.Position;
            var bounds = fake ? new Rectangle(0, 0, 1470, 956) : System.Windows.Forms.Screen.FromPoint(point).Bounds;
            double scale = Native.Scale();
            rect = bounds;
            visible = bounds.Size;
            if (!full)
            {
                visible.Width = (float)Math.Min(ZoomWidth * scale, bounds.Width);
                visible.Height = (float)Math.Min(visible.Width * Math.Min(Math.Max(ratio, 0.3), 1.5), bounds.Height);
                // Larger than what's shown, so the phone can slide around while waiting for the next one.
                rect.Width = Math.Min((int)(visible.Width * 1.5f), bounds.Width);
                rect.Height = Math.Min((int)(visible.Height * 1.5f), bounds.Height);
                rect.X = Math.Min(Math.Max(point.X - rect.Width / 2, bounds.Left), bounds.Right - rect.Width);
                rect.Y = Math.Min(Math.Max(point.Y - rect.Height / 2, bounds.Top), bounds.Bottom - rect.Height);
            }
            int width = Math.Min(rect.Width, full ? 1100 : (int)(rect.Width / scale * 1.4));
            int height = Math.Max(1, width * rect.Height / rect.Width);

            using (var picture = new Bitmap(width, height, PixelFormat.Format24bppRgb))
            using (var source = new Bitmap(rect.Width, rect.Height, PixelFormat.Format24bppRgb))
            {
                using (var g = Graphics.FromImage(source))
                {
                    if (fake) Pattern(g, rect); // test mode never looks at the real screen
                    else g.CopyFromScreen(rect.Location, Point.Empty, rect.Size);
                }
                using (var g = Graphics.FromImage(picture))
                {
                    g.InterpolationMode = InterpolationMode.HighQualityBilinear;
                    g.DrawImage(source, new Rectangle(0, 0, width, height));
                }
                var jpeg = Array.Find(ImageCodecInfo.GetImageEncoders(), codec => codec.MimeType == "image/jpeg");
                using (var options = new EncoderParameters(1))
                {
                    options.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, 55L);
                    var output = new MemoryStream();
                    picture.Save(output, jpeg, options);
                    return output.ToArray();
                }
            }
        }

        static void Pattern(Graphics g, Rectangle rect)
        {
            g.TranslateTransform(-rect.X, -rect.Y);
            for (int column = 0; column < 15; column++)
                for (int row = 0; row < 10; row++)
                    using (var brush = new SolidBrush(Color.FromArgb(column * 17, row * 25, 153)))
                        g.FillRectangle(brush, column * 100 + 4, row * 100 + 4, 92, 92);
        }
    }
}
