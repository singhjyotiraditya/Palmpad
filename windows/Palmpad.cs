// Palmpad for Windows: serves the phone page and turns its messages into mouse and keyboard input.
// Same protocol as Sources/Server.swift. Built with the C# compiler that ships with Windows (C# 5).
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace Palmpad
{
    static class Program
    {
        public const int DefaultPort = 8765;

        [STAThread]
        static int Main(string[] args)
        {
            Native.SetProcessDPIAware();
            if (args.Length > 0 && args[0] == "--selftest") return SelfTest();
            if (args.Length > 0 && args[0] == "--tabs")
            {
                // Counts only: tab titles are private.
                foreach (var browser in new[] { "chrome", "edge" })
                {
                    var tabs = Chrome.Tabs(browser);
                    Console.WriteLine(browser + ": windows " + Apps.BrowserWindows(browser).Count + ", tabs " + tabs.Count + ", in front " + tabs.FindAll(t => (bool)t["now"]).Count);
                }
                return 0;
            }
            if (args.Length > 0 && args[0] == "--screen")
            {
                // Takes one preview picture and says only how big it is.
                Rectangle rect;
                SizeF visible;
                var clock = System.Diagnostics.Stopwatch.StartNew();
                var jpeg = Preview.Capture(false, 1, false, out rect, out visible);
                var captured = clock.ElapsedMilliseconds;
                Secret.SealBytes(NewToken(), "screen:test", 1, jpeg);
                Console.WriteLine("area " + rect.Width + "x" + rect.Height + ", " + jpeg.Length / 1024 + " KB, capture " + captured + " ms, scramble " + (clock.ElapsedMilliseconds - captured) + " ms");
                return 0;
            }
            if (args.Length > 0 && args[0] == "--update-check")
            {
                // Looks only. A date after it pretends this exe was built then.
                var built = args.Length > 1 ? DateTime.Parse(args[1]).ToUniversalTime() : Updater.Built();
                var found = Updater.Check(built);
                Console.WriteLine("built " + built.ToString("u") + ", " + (found == null ? "up to date" : "newer release: " + found.Url));
                return 0;
            }
            if (args.Length > 1 && args[0] == "--picture")
            {
                // Draws the pairing window to a file, with a made-up code, to check the design.
                var sample = "http://my-laptop.local:8765/#0123456789abcdef0123456789abcdef";
                using (var picture = new Bitmap(744, 1034))
                using (var code = Qr.Image(sample, 8))
                {
                    using (var g = Graphics.FromImage(picture))
                    {
                        g.ScaleTransform(2, 2);
                        PairingForm.Draw(g, code, sample, 1, args.Length > 2);
                    }
                    picture.Save(args[1], ImageFormat.Png);
                }
                return 0;
            }
            if (args.Length > 1 && args[0] == "--qr")
            {
                foreach (var row in Qr.Rows(args[1])) Console.WriteLine(row);
                return 0;
            }

            // Test mode: this computer only, no window, and nothing is clicked or typed.
            if (Environment.GetEnvironmentVariable("PALMPAD_DRYRUN") == "1")
            {
                int port;
                if (!int.TryParse(Environment.GetEnvironmentVariable("PALMPAD_PORT"), out port)) port = DefaultPort;
                var test = new Server(new Input(true), Environment.GetEnvironmentVariable("PALMPAD_TOKEN") ?? NewToken());
                test.Start(IPAddress.Loopback, port);
                Console.WriteLine("test server on http://127.0.0.1:" + port);
                Thread.Sleep(Timeout.Infinite);
            }

            Updater.Tidy(args);

            bool first;
            using (new Mutex(true, "PalmpadForWindows", out first))
            {
                if (!first) { MessageBox.Show("Palmpad is already running. Look for it near the clock.", "Palmpad"); return 0; }
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                var server = new Server(new Input(false), LoadToken());
                try { server.Start(IPAddress.Any, DefaultPort); }
                catch (SocketException e)
                {
                    MessageBox.Show("Could not start on port " + DefaultPort + ": " + e.Message, "Palmpad");
                    return 1;
                }
                Application.Run(new PairingForm(server));
            }
            return 0;
        }

        static int SelfTest()
        {
            var input = new Input(false);
            Point before = Cursor.Position;
            input.Move(5, 5);
            Thread.Sleep(50);
            Point moved = Cursor.Position;
            input.Move(-5, -5);
            Thread.Sleep(50);
            Console.WriteLine("pointer " + before + " -> " + moved + " -> " + Cursor.Position);
            Console.WriteLine("keyboard events accepted: " + input.Tap(0x87)); // F24, which nothing uses
            foreach (Dictionary<string, object> screen in Display.List())
                Console.WriteLine("brightness " + screen["level"] + ", set to the same value: " + Display.Set((int)screen["id"], (double)screen["level"]));
            var volume = Volume.Read();
            Console.WriteLine(volume == null ? "volume: no output device" : "volume: " + volume["level"] + " muted=" + volume["muted"]);
            return 0;
        }

        static string TokenFile
        {
            get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Palmpad", "token"); }
        }

        public static string NewToken()
        {
            var bytes = new byte[16];
            using (var random = RandomNumberGenerator.Create()) random.GetBytes(bytes);
            return Hex(bytes);
        }

        public static void SaveToken(string token)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(TokenFile));
            File.WriteAllText(TokenFile, token);
        }

        /// The pairing code. Saved so a phone only has to scan once.
        static string LoadToken()
        {
            if (File.Exists(TokenFile))
            {
                var saved = File.ReadAllText(TokenFile).Trim();
                if (saved.Length == 32) return saved;
            }
            var token = NewToken();
            SaveToken(token);
            return token;
        }

        public static string Hex(byte[] bytes)
        {
            return BitConverter.ToString(bytes).Replace("-", "").ToLowerInvariant();
        }

        public static byte[] Resource(string name)
        {
            using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
            {
                var copy = new MemoryStream();
                stream.CopyTo(copy);
                return copy.ToArray();
            }
        }
    }

    /// The phone page from web/index.html, reworded for a PC, with what Windows doesn't do yet hidden.
    static class Page
    {
        const string HideStyle =
            ".toggle[data-set=\"wifi\"], .toggle[data-set=\"bluetooth\"], .toggle[data-set=\"dark\"], .toggle[data-set=\"night\"] " +
            "{ display:none !important; }\n</style>";

        static readonly string[,] Words =
        {
            // Windows only: starts Win+H, which listens through the PC's microphone.
            { "<h2>Edit</h2>", "<button data-send='{\"t\":\"voice\"}' class=\"wide\"><svg aria-hidden=\"true\"><use href=\"#i-chat\"/></svg>Voice typing (PC mic)</button>\n    <h2>Edit</h2>" },
            { "</style>", HideStyle },
            { "To see your screen: on the Mac, allow Palmpad in System Settings → Privacy & Security → Screen & System Audio Recording, then quit and reopen Palmpad.",
              "No picture of the screen. Windows does not allow one while the PC is locked." },
            { "Mission Control", "Task View" },
            { ">Spotlight<", ">Search<" },
            { "your Mac", "your PC" },
            { "Your Mac", "Your PC" },
            { "the Mac", "the PC" },
        };

        public static byte[] Build()
        {
            var html = Encoding.UTF8.GetString(Program.Resource("index.html"));
            for (int i = 0; i < Words.GetLength(0); i++) html = html.Replace(Words[i, 0], Words[i, 1]);
            return Encoding.UTF8.GetBytes(html);
        }

        /// The largest PNG inside the Mac icon file.
        public static Bitmap Icon()
        {
            var data = Program.Resource("AppIcon.icns");
            byte[] best = null;
            for (int at = 8; at + 8 <= data.Length; )
            {
                int length = data[at + 4] << 24 | data[at + 5] << 16 | data[at + 6] << 8 | data[at + 7];
                if (length < 8 || at + length > data.Length) break;
                if (length > 16 && data[at + 8] == 0x89 && data[at + 9] == 'P' && (best == null || length - 8 > best.Length))
                {
                    best = new byte[length - 8];
                    Array.Copy(data, at + 8, best, 0, best.Length);
                }
                at += length;
            }
            return new Bitmap(new MemoryStream(best));
        }

        public static byte[] Png(Bitmap source, int size)
        {
            using (var scaled = new Bitmap(size, size))
            {
                using (var g = Graphics.FromImage(scaled))
                {
                    g.Clear(Color.Black); // iOS rounds the corners itself
                    g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    g.DrawImage(source, 0, 0, size, size);
                }
                var stream = new MemoryStream();
                scaled.Save(stream, ImageFormat.Png);
                return stream.ToArray();
            }
        }
    }

    class Client
    {
        public TcpClient Tcp;
        public NetworkStream Stream;
        public volatile bool Authed;
        public uint Secrets; // how many scrambled messages have been sent, only touched on the Apps thread
        public readonly string Nonce = Program.NewToken();
        readonly object writing = new object();
        public readonly Preview Preview = new Preview();

        public void Write(byte[] data)
        {
            lock (writing) Stream.Write(data, 0, data.Length);
        }

        public void Frame(int opcode, byte[] payload)
        {
            var frame = new MemoryStream();
            frame.WriteByte((byte)(0x80 | opcode));
            if (payload.Length < 126) frame.WriteByte((byte)payload.Length);
            else if (payload.Length < 65536)
            {
                frame.WriteByte(126);
                frame.WriteByte((byte)(payload.Length >> 8));
                frame.WriteByte((byte)payload.Length);
            }
            else
            {
                frame.WriteByte(127); // app icons easily pass 64 KB
                for (int shift = 56; shift >= 0; shift -= 8) frame.WriteByte((byte)((long)payload.Length >> shift));
            }
            frame.Write(payload, 0, payload.Length);
            Write(frame.ToArray());
        }

        public void Send(params object[] pairs)
        {
            var message = new Dictionary<string, object>();
            for (int i = 0; i < pairs.Length; i += 2) message[(string)pairs[i]] = pairs[i + 1];
            Frame(1, Encoding.UTF8.GetBytes(new JavaScriptSerializer().Serialize(message)));
        }

        public void Close() { Tcp.Close(); }
    }

    class Server
    {
        readonly Input input;
        public volatile string Token;
        public Action Changed = delegate { };
        public SynchronizationContext Ui;

        readonly byte[] page = Page.Build();
        readonly Dictionary<string, KeyValuePair<string, byte[]>> files = new Dictionary<string, KeyValuePair<string, byte[]>>();
        readonly List<Client> clients = new List<Client>();
        volatile bool awake;

        public Server(Input input, string token)
        {
            this.input = input;
            Token = token;
            using (var icon = Page.Icon())
            {
                var touch = Page.Png(icon, 180);
                Add("/apple-touch-icon.png", "image/png", touch);
                Add("/icon.png", "image/png", touch);
                Add("/icon-192.png", "image/png", Page.Png(icon, 192));
                Add("/icon-512.png", "image/png", Page.Png(icon, 512));
            }
            Add("/manifest.webmanifest", "application/manifest+json", Encoding.UTF8.GetBytes(
                "{\"name\":\"Palmpad\",\"short_name\":\"Palmpad\",\"display\":\"standalone\",\"background_color\":\"#f1f2f3\",\"theme_color\":\"#f1f2f3\"," +
                "\"icons\":[{\"src\":\"/apple-touch-icon.png?v=2\",\"sizes\":\"180x180\",\"type\":\"image/png\"}," +
                "{\"src\":\"/icon-192.png?v=2\",\"sizes\":\"192x192\",\"type\":\"image/png\"}," +
                "{\"src\":\"/icon-512.png?v=2\",\"sizes\":\"512x512\",\"type\":\"image/png\"}]}"));
        }

        void Add(string path, string type, byte[] body) { files[path] = new KeyValuePair<string, byte[]>(type, body); }

        public int Phones
        {
            get { lock (clients) return clients.FindAll(c => c.Authed).Count; }
        }

        public void DisconnectAll()
        {
            lock (clients) clients.ForEach(c => c.Close());
        }

        public void Start(IPAddress address, int port)
        {
            var listener = new TcpListener(address, port);
            listener.Start();
            new Thread(() =>
            {
                while (true)
                {
                    TcpClient tcp;
                    try { tcp = listener.AcceptTcpClient(); }
                    catch (SocketException) { continue; }
                    var client = new Client { Tcp = tcp };
                    lock (clients)
                    {
                        if (clients.Count >= 32) { tcp.Close(); continue; }
                        clients.Add(client);
                    }
                    new Thread(() => Serve(client)) { IsBackground = true }.Start();
                }
            }) { IsBackground = true }.Start();
        }

        void Serve(Client client)
        {
            // Anything that has not proved it knows the code is dropped quickly.
            var deadline = new System.Threading.Timer(_ => { if (!client.Authed) client.Close(); }, null, 8000, Timeout.Infinite);
            try
            {
                client.Tcp.NoDelay = true;
                // The page pings every 3 seconds while open, so a long silence means it is gone.
                client.Tcp.ReceiveTimeout = 12000;
                client.Tcp.SendTimeout = 5000;
                client.Stream = client.Tcp.GetStream();
                if (Request(client)) Frames(client);
            }
            catch (IOException) { }
            catch (SocketException) { }
            catch (ObjectDisposedException) { }
            catch (InvalidOperationException) { }
            catch (ArgumentException) { } // a message that isn't valid JSON
            catch (InvalidCastException) { } // or has the wrong kind of value in it
            finally
            {
                deadline.Dispose();
                client.Close();
                lock (clients) clients.Remove(client);
                if (client.Authed) { input.Release(); Changed(); }
            }
        }

        static bool Fill(Stream stream, byte[] buffer)
        {
            for (int at = 0; at < buffer.Length; )
            {
                int read = stream.Read(buffer, at, buffer.Length - at);
                if (read <= 0) return false;
                at += read;
            }
            return true;
        }

        /// Answers a web request. True when it turned into a WebSocket.
        bool Request(Client client)
        {
            var head = new StringBuilder();
            while (!head.ToString().EndsWith("\r\n\r\n"))
            {
                int next = client.Stream.ReadByte();
                if (next < 0 || head.Length > 16384) return false;
                head.Append((char)next);
            }
            var lines = head.ToString().Split(new[] { "\r\n" }, StringSplitOptions.RemoveEmptyEntries);
            var parts = lines[0].Split(' ');
            if (parts.Length < 2 || parts[0] != "GET") return false;
            var path = parts[1].Split('?')[0];
            string key = null;
            foreach (var line in lines)
                if (line.StartsWith("Sec-WebSocket-Key:", StringComparison.OrdinalIgnoreCase)) key = line.Substring(18).Trim();

            if (path == "/ws" && key != null)
            {
                string accept;
                using (var sha = SHA1.Create())
                    accept = Convert.ToBase64String(sha.ComputeHash(Encoding.ASCII.GetBytes(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
                client.Write(Encoding.ASCII.GetBytes("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept + "\r\n\r\n"));
                client.Send("t", "hello", "nonce", client.Nonce);
                return true;
            }
            KeyValuePair<string, byte[]> file;
            if (path == "/") Respond(client, "200 OK", "text/html; charset=utf-8", page);
            else if (files.TryGetValue(path, out file)) Respond(client, "200 OK", file.Key, file.Value);
            else Respond(client, "404 Not Found", "text/plain", Encoding.ASCII.GetBytes("Not found"));
            return false;
        }

        static void Respond(Client client, string status, string type, byte[] body)
        {
            client.Write(Encoding.ASCII.GetBytes("HTTP/1.1 " + status + "\r\nContent-Type: " + type + "\r\nContent-Length: " + body.Length +
                "\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Frame-Options: DENY\r\nConnection: close\r\n\r\n"));
            client.Write(body);
        }

        void Frames(Client client)
        {
            var two = new byte[2];
            while (Fill(client.Stream, two))
            {
                bool final = (two[0] & 0x80) != 0, masked = (two[1] & 0x80) != 0;
                int opcode = two[0] & 0x0F, length = two[1] & 0x7F;
                if (length == 126)
                {
                    var more = new byte[2];
                    if (!Fill(client.Stream, more)) return;
                    length = more[0] << 8 | more[1];
                }
                else if (length == 127) return;
                // Browsers always mask, and these small messages are never split.
                if (!masked || !final) return;
                var mask = new byte[4];
                var payload = new byte[length];
                if (!Fill(client.Stream, mask) || !Fill(client.Stream, payload)) return;
                for (int i = 0; i < length; i++) payload[i] ^= mask[i % 4];

                if (opcode == 1) { if (!Handle(client, Encoding.UTF8.GetString(payload))) return; }
                else if (opcode == 9) client.Frame(10, payload);
                else if (opcode != 10) return;
            }
        }

        bool Handle(Client client, string json)
        {
            var m = new JavaScriptSerializer().DeserializeObject(json) as Dictionary<string, object>;
            if (m == null) return true;
            var type = Text(m, "t");

            if (!client.Authed)
            {
                // The phone proves it knows the code without ever sending it.
                string expected;
                using (var hmac = new HMACSHA256(Encoding.UTF8.GetBytes(Token)))
                    expected = Program.Hex(hmac.ComputeHash(Encoding.UTF8.GetBytes(client.Nonce)));
                if (type != "auth" || Text(m, "mac") != expected) { client.Send("t", "denied"); return false; }
                client.Authed = true;
                client.Send("t", "ready", "name", Environment.MachineName, "trusted", true);
                Changed();
                return true;
            }

            if (type == "ping") client.Send("t", "pong", "trusted", true);
            else if (type == "controls") SendControls(client);
            else if (type == "set") Set(client, m);
            else if (type == "apps") Apps.Later(() => client.Send("t", "apps", "list", Apps.List()));
            else if (type == "activate")
            {
                int window = (int)Input.Number(m, "pid", int.MaxValue);
                Apps.Later(() => { Apps.Activate(window, input.DryRun); Thread.Sleep(300); client.Send("t", "apps", "list", Apps.List()); });
            }
            else if (type == "do")
            {
                int window = (int)Input.Number(m, "pid", int.MaxValue);
                var action = Text(m, "a");
                var words = Text(m, "s");
                Apps.Later(() =>
                {
                    client.Send("t", "did", "a", action, "ok", Chrome.Run(window, action, words, input));
                    Thread.Sleep(300);
                    client.Send("t", "apps", "list", Apps.List());
                });
            }
            else if (type == "frame")
            {
                object full;
                m.TryGetValue("full", out full);
                client.Preview.Send(client, Token, full is bool && (bool)full, Input.Number(m, "ratio"), input.DryRun);
            }
            else if (type == "tapAt")
            {
                Point spot;
                if (client.Preview.Spot((uint)Input.Number(m, "id", int.MaxValue), Input.Number(m, "x"), Input.Number(m, "y"), out spot))
                    input.ClickAt(spot, Text(m, "b") == "right");
            }
            else if (type == "tabs")
            {
                int window = (int)Input.Number(m, "pid", int.MaxValue);
                Apps.Later(() => SendTabs(client, window));
            }
            else if (type == "tab")
            {
                var action = Text(m, "a");
                var id = Text(m, "id");
                Apps.Later(() => client.Send("t", "did", "a", "tab", "ok", Chrome.Tab(action, id, input)));
            }
            else if (type == "installed") Apps.Later(() => client.Send("t", "installed", "list", Apps.Installed()));
            else if (type == "icons")
            {
                object ids;
                var wanted = new List<string>();
                if (m.TryGetValue("ids", out ids) && ids is object[])
                    foreach (var one in (object[])ids) if (wanted.Count < 40) wanted.Add(one as string);
                Apps.Later(() => client.Send("t", "icons", "icons", Apps.Icons(wanted)));
            }
            else if (type == "open")
            {
                var id = Text(m, "id");
                Apps.Later(() => { client.Send("t", "opened", "id", id, "ok", Apps.Open(id, input.DryRun)); client.Send("t", "apps", "list", Apps.List()); });
            }
            else if (type == "sys") input.System(Text(m, "a"));
            else input.Handle(m);
            return true;
        }

        void SendTabs(Client client, int window)
        {
            var message = new Dictionary<string, object> { { "t", "tabs" }, { "list", Chrome.Tabs(Apps.Browser((IntPtr)window)) } };
            client.Send("t", "secret", "d", Secret.Seal(Token, client.Nonce, ++client.Secrets, new JavaScriptSerializer().Serialize(message)));
        }

        void SendControls(Client client)
        {
            client.Send("t", "controls", "wifi", null, "bluetooth", null, "dark", false, "night", null, "awake", awake,
                "volume", Volume.Read(), "outputs", new object[0], "displays", Display.List());
        }

        void Set(Client client, Dictionary<string, object> m)
        {
            var key = Text(m, "k");
            object value;
            m.TryGetValue("v", out value);
            bool worked = false;
            if (key == "volume") worked = input.DryRun || Volume.SetLevel((float)Input.Number(m, "v"));
            else if (key == "mute" && value is bool) worked = input.DryRun || Volume.SetMute((bool)value);
            else if (key == "bright") worked = input.DryRun || Display.Set((int)Input.Number(m, "id"), Input.Number(m, "v"));
            else if (key == "awake" && value is bool)
            {
                awake = (bool)value;
                // Windows ties this to the thread that asks, so it goes through the long-lived window thread.
                if (Ui != null) Ui.Post(_ => Native.SetThreadExecutionState(awake ? 0x80000003u : 0x80000000u), null);
                worked = true;
            }
            if (input.DryRun) Console.WriteLine("event: set " + key + " " + value);
            if (!worked) client.Send("t", "unset", "k", key);
            if (key != "volume" && key != "bright") SendControls(client);
        }

        public static string Text(Dictionary<string, object> m, string name)
        {
            object value;
            return m.TryGetValue(name, out value) ? value as string ?? "" : "";
        }
    }

    /// Turns messages from the phone into mouse and keyboard input.
    class Input
    {
        public readonly bool DryRun;
        readonly object gate = new object();
        bool buttonDown;
        double moveX, moveY, wheelX, wheelY;

        public Input(bool dryRun) { DryRun = dryRun; }

        public static double Number(Dictionary<string, object> m, string name, double limit = 2000)
        {
            object value;
            if (!m.TryGetValue(name, out value) || !(value is int || value is long || value is decimal || value is double)) return 0;
            double n = Convert.ToDouble(value);
            return double.IsNaN(n) ? 0 : Math.Max(-limit, Math.Min(limit, n));
        }

        void Log(string text) { Console.WriteLine("event: " + text); Console.Out.Flush(); }

        public void Handle(Dictionary<string, object> m)
        {
            lock (gate)
            {
                switch (Server.Text(m, "t"))
                {
                    case "move": Move(Number(m, "dx"), Number(m, "dy")); break;
                    case "scroll": Scroll(Number(m, "dx"), Number(m, "dy")); break;
                    case "click": Click(Server.Text(m, "b") == "right"); break;
                    case "down": Press(); break;
                    case "up": Release(); break;
                    case "key":
                        object list;
                        var mods = new List<string>();
                        if (m.TryGetValue("mods", out list) && list is object[])
                            foreach (var mod in (object[])list) mods.Add(mod as string);
                        Key(Server.Text(m, "k"), mods);
                        break;
                    case "text": Type(Server.Text(m, "s")); break;
                    case "media": Media(Server.Text(m, "k")); break;
                    case "voice":
                        if (DryRun) Log("voice typing");
                        else Chord(new ushort[] { 0x5B }, 0x48); // Win+H
                        break;
                    case "mission":
                        if (DryRun) Log("task view");
                        else Chord(new ushort[] { 0x5B }, 0x09); // Win+Tab
                        break;
                }
            }
        }

        public void Move(double dx, double dy)
        {
            if (DryRun) { Log("move " + (int)dx + " " + (int)dy); return; }
            // The phone counts in Mac-style points; a scaled Windows screen has more pixels than that.
            double scale = Native.Scale();
            moveX += dx * scale;
            moveY += dy * scale;
            int x = (int)moveX, y = (int)moveY;
            if (x == 0 && y == 0) return;
            moveX -= x;
            moveY -= y;
            var screen = SystemInformation.VirtualScreen;
            var now = Cursor.Position;
            long toX = Math.Max(screen.Left, Math.Min(screen.Right - 1, now.X + x)) - screen.Left;
            long toY = Math.Max(screen.Top, Math.Min(screen.Bottom - 1, now.Y + y)) - screen.Top;
            // Absolute, so that Windows pointer acceleration isn't applied on top of the phone's.
            Native.Mouse(0x0001 | 0x8000 | 0x4000,
                (int)((toX * 65536 + screen.Width - 1) / screen.Width),
                (int)((toY * 65536 + screen.Height - 1) / screen.Height), 0);
        }

        void Scroll(double dx, double dy)
        {
            if (DryRun) { Log("scroll " + (int)dx + " " + (int)dy); return; }
            wheelY += dy * 1.2;
            wheelX -= dx * 1.2; // Windows counts sideways the other way round
            int y = (int)wheelY, x = (int)wheelX;
            wheelY -= y;
            wheelX -= x;
            if (y != 0) Native.Mouse(0x0800, 0, 0, y);
            if (x != 0) Native.Mouse(0x1000, 0, 0, x);
        }

        /// A tap on the screen preview.
        public void ClickAt(Point spot, bool right)
        {
            lock (gate)
            {
                if (DryRun) Log("at " + spot.X + " " + spot.Y);
                else Cursor.Position = spot;
                Click(right);
            }
        }

        void Click(bool right)
        {
            if (DryRun) { Log(right ? "right click" : "click"); return; }
            Native.Mouse(right ? 0x0008u : 0x0002u, 0, 0, 0);
            Native.Mouse(right ? 0x0010u : 0x0004u, 0, 0, 0);
        }

        void Press()
        {
            if (buttonDown) return;
            buttonDown = true;
            if (DryRun) Log("mouse down");
            else Native.Mouse(0x0002, 0, 0, 0);
        }

        /// Also called when the phone disconnects, so a drag never stays stuck.
        public void Release()
        {
            lock (gate)
            {
                if (!buttonDown) return;
                buttonDown = false;
                if (DryRun) Log("mouse up");
                else Native.Mouse(0x0004, 0, 0, 0);
            }
        }

        static readonly Dictionary<string, ushort> KeyCodes = new Dictionary<string, ushort>
        {
            { "a", 0x41 }, { "c", 0x43 }, { "f", 0x46 }, { "j", 0x4A }, { "k", 0x4B }, { "l", 0x4C }, { "n", 0x4E },
            { "t", 0x54 }, { "v", 0x56 }, { "w", 0x57 }, { "x", 0x58 }, { "z", 0x5A },
            { "comma", 0xBC }, { "period", 0xBE }, { "equal", 0xBB }, { "minus", 0xBD },
            { "space", 0x20 }, { "return", 0x0D }, { "delete", 0x08 }, { "tab", 0x09 }, { "esc", 0x1B },
            { "left", 0x25 }, { "up", 0x26 }, { "right", 0x27 }, { "down", 0x28 },
        };

        void Key(string name, List<string> mods)
        {
            ushort code;
            if (!KeyCodes.TryGetValue(name, out code)) return;
            var held = new List<ushort>();
            // The page speaks Mac. Translate its shortcuts to what Windows does.
            if (name == "space" && mods.Contains("cmd")) { held.Add(0x5B); code = 0x53; }          // Spotlight: Win+S
            else if ((name == "left" || name == "right") && mods.Contains("ctrl")) { held.Add(0x11); held.Add(0x5B); } // desktops
            else
            {
                if (mods.Contains("cmd") || mods.Contains("ctrl")) held.Add(0x11);
                if (mods.Contains("shift")) held.Add(0x10);
                if (mods.Contains("alt")) held.Add(0x12);
            }
            if (DryRun)
            {
                Log("key " + string.Join("+", mods.ToArray()) + " " + name + " -> vk " + string.Join(",", held) + " " + code);
                return;
            }
            Chord(held.ToArray(), code);
        }

        public void Chord(ushort[] held, ushort code)
        {
            foreach (var key in held) Native.Key(key, false);
            Tap(code);
            for (int i = held.Length - 1; i >= 0; i--) Native.Key(held[i], true);
        }

        public bool Tap(ushort code)
        {
            bool down = Native.Key(code, false);
            bool up = Native.Key(code, true);
            return down && up;
        }

        void Type(string text)
        {
            if (text.Length > 2000) text = text.Substring(0, 2000);
            if (DryRun) { Log("text \"" + text + "\""); return; }
            foreach (char unit in text)
            {
                if (unit == '\n') { Tap(0x0D); continue; }
                Native.Unicode(unit, false);
                Native.Unicode(unit, true);
            }
        }

        void Media(string name)
        {
            ushort code = name == "volup" ? (ushort)0xAF : name == "voldown" ? (ushort)0xAE : name == "mute" ? (ushort)0xAD
                : name == "play" ? (ushort)0xB3 : name == "next" ? (ushort)0xB0 : name == "prev" ? (ushort)0xB1 : (ushort)0;
            if (code == 0) return;
            if (DryRun) Log("media " + name);
            else Tap(code);
        }

        public void System(string action)
        {
            if (DryRun) { Log("system " + action); return; }
            if (action == "lock") Native.LockWorkStation();
            else if (action == "sleep") Native.PostMessage((IntPtr)0xFFFF, 0x0112, (IntPtr)0xF170, (IntPtr)2); // screens off
        }
    }
}
