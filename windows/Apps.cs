// Lists the open apps and brings one to the front, and opens any app from the Start menu.
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

namespace Palmpad
{
    static class Apps
    {
        delegate bool EnumProc(IntPtr window, IntPtr data);

        [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc proc, IntPtr data);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
        [DllImport("user32.dll")] static extern bool IsIconic(IntPtr window);
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
        [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr window, int command);
        [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr window, uint relation);
        [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr window, int index);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr window, StringBuilder text, int max);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr window, StringBuilder text, int max);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
        [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr window, int attribute, out int value, int size);
        [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, uint id);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool QueryFullProcessImageName(IntPtr process, uint flags, StringBuilder name, ref int size);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);

        // --- icons and app ids from the Windows shell ---

        [StructLayout(LayoutKind.Sequential)] struct SIZE { public int cx, cy; }

        [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        interface IShellItemImageFactory { [PreserveSig] int GetImage(SIZE size, int flags, out IntPtr bitmap); }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        static extern int SHCreateItemFromParsingName(string path, IntPtr context, ref Guid id, [MarshalAs(UnmanagedType.Interface)] out IShellItemImageFactory item);

        [StructLayout(LayoutKind.Sequential, Pack = 4)] struct PROPERTYKEY { public Guid format; public int id; }
        [StructLayout(LayoutKind.Sequential)] struct PROPVARIANT { public ushort type, a, b, c; public IntPtr value, more; }

        [ComImport, Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        interface IPropertyStore
        {
            [PreserveSig] int GetCount(out uint count);
            [PreserveSig] int GetAt(uint index, out PROPERTYKEY key);
            [PreserveSig] int GetValue(ref PROPERTYKEY key, out PROPVARIANT value);
        }

        [DllImport("shell32.dll")] static extern int SHGetPropertyStoreForWindow(IntPtr window, ref Guid id, [MarshalAs(UnmanagedType.Interface)] out IPropertyStore store);
        [DllImport("ole32.dll")] static extern int PropVariantClear(ref PROPVARIANT value);

        [StructLayout(LayoutKind.Sequential)]
        struct BITMAP { public int type, width, height, stride; public short planes, bits; public IntPtr data; }

        [StructLayout(LayoutKind.Sequential)]
        struct BITMAPINFO
        {
            public int size, width, height;
            public short planes, bits;
            public int compression, imageSize, x, y, used, important, colour;
        }

        [DllImport("gdi32.dll")] static extern int GetObject(IntPtr handle, int size, out BITMAP bitmap);
        [DllImport("gdi32.dll")] static extern int GetDIBits(IntPtr dc, IntPtr bitmap, uint start, uint lines, byte[] data, ref BITMAPINFO info, uint usage);
        [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr handle);
        [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr window);
        [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr window, IntPtr dc);

        /// The shell's icon for a file or a Start menu app, as a base64 PNG with transparency.
        static string IconOf(string path)
        {
            var id = typeof(IShellItemImageFactory).GUID;
            IShellItemImageFactory item;
            IntPtr handle;
            if (SHCreateItemFromParsingName(path, IntPtr.Zero, ref id, out item) != 0) return "";
            if (item.GetImage(new SIZE { cx = 96, cy = 96 }, 0x4 /* icon only */, out handle) != 0) return "";
            try
            {
                BITMAP source;
                if (GetObject(handle, Marshal.SizeOf(typeof(BITMAP)), out source) == 0) return "";
                int width = source.width, height = Math.Abs(source.height);
                var pixels = new byte[width * height * 4];
                // A negative height asks for the top row first.
                var info = new BITMAPINFO { size = 40, width = width, height = -height, planes = 1, bits = 32 };
                var dc = GetDC(IntPtr.Zero);
                GetDIBits(dc, handle, 0, (uint)height, pixels, ref info, 0);
                ReleaseDC(IntPtr.Zero, dc);
                bool transparent = false;
                for (int i = 3; i < pixels.Length && !transparent; i += 4) transparent = pixels[i] != 0;
                var pin = GCHandle.Alloc(pixels, GCHandleType.Pinned);
                try
                {
                    using (var image = new Bitmap(width, height, width * 4, transparent ? PixelFormat.Format32bppPArgb : PixelFormat.Format32bppRgb, pin.AddrOfPinnedObject()))
                    {
                        var stream = new MemoryStream();
                        image.Save(stream, ImageFormat.Png);
                        return Convert.ToBase64String(stream.ToArray());
                    }
                }
                finally { pin.Free(); }
            }
            finally { DeleteObject(handle); }
        }

        /// The id Windows groups a window's app under, if the app set one.
        static string AppId(IntPtr window)
        {
            var id = typeof(IPropertyStore).GUID;
            IPropertyStore store;
            if (SHGetPropertyStoreForWindow(window, ref id, out store) != 0) return "";
            var key = new PROPERTYKEY { format = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"), id = 5 };
            PROPVARIANT value;
            var result = "";
            if (store.GetValue(ref key, out value) == 0 && value.type == 31) result = Marshal.PtrToStringUni(value.value);
            PropVariantClear(ref value);
            Marshal.ReleaseComObject(store);
            return result;
        }

        static string ProgramOf(uint process)
        {
            var handle = OpenProcess(0x1000 /* limited query */, false, process);
            if (handle == IntPtr.Zero) return "";
            var name = new StringBuilder(1024);
            int size = name.Capacity;
            bool got = QueryFullProcessImageName(handle, 0, name, ref size);
            CloseHandle(handle);
            return got ? name.ToString() : "";
        }

        // Everything below runs on one thread, which the shell needs and which keeps the pointer from waiting.
        static readonly BlockingCollection<Action> work = new BlockingCollection<Action>();
        static readonly Dictionary<string, string> icons = new Dictionary<string, string>();
        static readonly Dictionary<string, KeyValuePair<string, string>> installed = new Dictionary<string, KeyValuePair<string, string>>(); // id -> (app id, name)
        static readonly HashSet<int> listed = new HashSet<int>();

        static Apps()
        {
            var thread = new Thread(() =>
            {
                foreach (var job in work.GetConsumingEnumerable())
                {
                    try { job(); }
                    catch (Exception e) { Console.WriteLine("apps: " + e.Message); } // a phone leaving mid-answer, or an app that closed
                }
            }) { IsBackground = true };
            thread.SetApartmentState(ApartmentState.STA);
            thread.Start();
        }

        public static void Later(Action job) { work.Add(job); }

        static string CachedIcon(string path)
        {
            string icon;
            if (!icons.TryGetValue(path, out icon)) icons[path] = icon = IconOf(path);
            return icon;
        }

        static string Title(IntPtr window)
        {
            var text = new StringBuilder(256);
            GetWindowText(window, text, text.Capacity);
            return text.ToString();
        }

        /// The apps with a window on this desktop, one entry each. The "pid" the page sends back is a window.
        public static List<Dictionary<string, object>> List()
        {
            var found = new SortedDictionary<string, Dictionary<string, object>>(StringComparer.CurrentCultureIgnoreCase);
            var seen = new Dictionary<string, Dictionary<string, object>>(StringComparer.OrdinalIgnoreCase);
            var front = GetForegroundWindow();
            var me = (uint)Process.GetCurrentProcess().Id;
            listed.Clear();
            EnumWindows((window, data) =>
            {
                if (!IsWindowVisible(window)) return true;
                int style = GetWindowLong(window, -20);
                if ((style & 0x80 /* tool window */) != 0) return true;
                if (GetWindow(window, 4 /* owner */) != IntPtr.Zero && (style & 0x40000 /* app window */) == 0) return true;
                int cloaked;
                if (DwmGetWindowAttribute(window, 14, out cloaked, 4) == 0 && cloaked != 0) return true;
                var title = Title(window);
                var kind = new StringBuilder(64);
                GetClassName(window, kind, kind.Capacity);
                if (title.Length == 0 || kind.ToString() == "Progman") return true;
                uint process;
                GetWindowThreadProcessId(window, out process);
                if (process == me) return true;

                var program = ProgramOf(process);
                var appId = AppId(window);
                bool hosted = program.EndsWith("ApplicationFrameHost.exe", StringComparison.OrdinalIgnoreCase);
                var identity = hosted || program.Length == 0 ? appId + title : program;

                Dictionary<string, object> entry;
                if (seen.TryGetValue(identity, out entry))
                {
                    if (window == front) { entry["active"] = true; entry["pid"] = window.ToInt32(); listed.Add(window.ToInt32()); }
                    return true;
                }
                var name = title;
                if (!hosted && program.Length > 0)
                {
                    try { name = FileVersionInfo.GetVersionInfo(program).FileDescription; }
                    catch (IOException) { name = null; }
                    if (string.IsNullOrEmpty(name) || name.Trim().Length == 0) name = Path.GetFileNameWithoutExtension(program);
                }
                var icon = hosted && appId.Length > 0 ? CachedIcon("shell:AppsFolder\\" + appId) : program.Length > 0 ? CachedIcon(program) : "";
                entry = new Dictionary<string, object> { { "pid", window.ToInt32() }, { "name", name.Trim() }, { "icon", icon }, { "active", window == front }, { "kind", BrowserKind(program) } };
                seen[identity] = entry;
                found[name + "\n" + identity] = entry;
                listed.Add(window.ToInt32());
                return true;
            }, IntPtr.Zero);
            return new List<Dictionary<string, object>>(found.Values);
        }

        public static void Activate(int window, bool dryRun)
        {
            if (!listed.Contains(window)) return;
            if (dryRun) { Console.WriteLine("event: activate " + window); return; }
            Raise((IntPtr)window);
        }

        /// "chrome" or "edge" for those browsers, otherwise "".
        static string BrowserKind(string program)
        {
            return program.EndsWith("\\chrome.exe", StringComparison.OrdinalIgnoreCase) ? "chrome"
                : program.EndsWith("\\msedge.exe", StringComparison.OrdinalIgnoreCase) ? "edge" : "";
        }

        /// The browser's path if the window is one of Chrome's or Edge's, or else null.
        public static string BrowserProgram(IntPtr window)
        {
            uint process;
            GetWindowThreadProcessId(window, out process);
            var program = ProgramOf(process);
            return BrowserKind(program).Length > 0 ? program : null;
        }

        public static string Browser(IntPtr window)
        {
            return BrowserKind(BrowserProgram(window) ?? "");
        }

        /// One browser's windows, the front one first.
        public static List<IntPtr> BrowserWindows(string browser)
        {
            var windows = new List<IntPtr>();
            EnumWindows((window, data) =>
            {
                var kind = new StringBuilder(64);
                GetClassName(window, kind, kind.Capacity);
                if (IsWindowVisible(window) && kind.ToString() == "Chrome_WidgetWin_1" && Title(window).Length > 0 && browser.Length > 0 && Browser(window) == browser)
                    windows.Add(window);
                return true;
            }, IntPtr.Zero);
            return windows;
        }

        public static void Raise(IntPtr handle)
        {
            // Windows only lets the app that last sent input change the front window; an empty move is enough.
            Native.Mouse(0x0001, 0, 0, 0);
            if (IsIconic(handle)) ShowWindow(handle, 9 /* restore */);
            SetForegroundWindow(handle);
        }

        /// Every Start menu app by name. Phones get a made-up id, so they can only open apps from this list.
        public static List<Dictionary<string, object>> Installed()
        {
            installed.Clear();
            var list = new List<Dictionary<string, object>>();
            dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application"));
            dynamic folder = shell.NameSpace("shell:AppsFolder");
            foreach (dynamic item in folder.Items())
            {
                string name = item.Name, path = item.Path;
                var lower = path.ToLowerInvariant();
                if (name.StartsWith("Uninstall", StringComparison.OrdinalIgnoreCase) || lower.StartsWith("http") ||
                    lower.EndsWith(".url") || lower.EndsWith(".chm") || lower.EndsWith(".txt") || lower.EndsWith(".html") || lower.EndsWith(".pdf")) continue;
                string id;
                using (var sha = SHA256.Create()) id = Program.Hex(sha.ComputeHash(Encoding.UTF8.GetBytes(path))).Substring(0, 16);
                if (installed.ContainsKey(id)) continue;
                installed[id] = new KeyValuePair<string, string>(path, name);
                list.Add(new Dictionary<string, object> { { "id", id }, { "name", name } });
            }
            list.Sort((a, b) => string.Compare((string)a["name"], (string)b["name"], StringComparison.CurrentCultureIgnoreCase));
            return list;
        }

        public static Dictionary<string, object> Icons(IEnumerable<string> ids)
        {
            var result = new Dictionary<string, object>();
            foreach (var id in ids)
            {
                KeyValuePair<string, string> app;
                if (id != null && installed.TryGetValue(id, out app)) result[id] = CachedIcon("shell:AppsFolder\\" + app.Key);
            }
            return result;
        }

        public static bool Open(string id, bool dryRun)
        {
            KeyValuePair<string, string> app;
            if (!installed.TryGetValue(id, out app)) return false;
            if (dryRun) { Console.WriteLine("event: open " + app.Value); return true; }
            Process.Start("explorer.exe", "\"shell:AppsFolder\\" + app.Key + "\"");
            return true;
        }
    }
}
