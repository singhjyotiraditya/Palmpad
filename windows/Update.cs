// Looks for a newer Palmpad.exe in the latest GitHub release and, when you ask, swaps it in.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Security.Cryptography;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace Palmpad
{
    class Updater
    {
        const string Latest = "https://api.github.com/repos/singhjyotiraditya/Palmpad/releases/latest";
        const string Downloads = "https://github.com/singhjyotiraditya/Palmpad/releases/download/";
        public const string Page = "https://github.com/singhjyotiraditya/Palmpad/releases/latest";

        public string Url, Sha256;

        static WebClient Client()
        {
            ServicePointManager.SecurityProtocol |= (SecurityProtocolType)3072; // TLS 1.2, which GitHub requires
            var client = new WebClient();
            client.Headers[HttpRequestHeader.UserAgent] = "Palmpad";
            return client;
        }

        /// The release's exe if it differs from this one and was published after this one was built,
        /// or else null. Going by the file, not the version number, so a replaced file is noticed too.
        public static Updater Check(DateTime built)
        {
            using (var client = Client())
            {
                var release = (Dictionary<string, object>)new JavaScriptSerializer().DeserializeObject(client.DownloadString(Latest));
                foreach (Dictionary<string, object> asset in (object[])release["assets"])
                {
                    if (asset["name"] as string != "Palmpad.exe") continue;
                    var digest = asset.ContainsKey("digest") ? asset["digest"] as string : null;
                    var url = asset["browser_download_url"] as string;
                    if (digest == null || !digest.StartsWith("sha256:") || url == null || !url.StartsWith(Downloads)) return null;
                    var published = DateTime.Parse((string)asset["created_at"], CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal);
                    var sha = digest.Substring(7);
                    if (published <= built || sha == Hash(File.ReadAllBytes(Application.ExecutablePath))) return null;
                    return new Updater { Url = url, Sha256 = sha };
                }
            }
            return null;
        }

        /// When this exe was compiled, as the compiler wrote it into the file.
        public static DateTime Built()
        {
            var file = File.ReadAllBytes(Application.ExecutablePath);
            uint seconds = BitConverter.ToUInt32(file, BitConverter.ToInt32(file, 0x3C) + 8);
            return new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(seconds);
        }

        static string Hash(byte[] data)
        {
            using (var sha = SHA256.Create()) return Program.Hex(sha.ComputeHash(data));
        }

        /// Downloads the new exe and puts it where this one is. Nothing changes unless the
        /// download is exactly the file the release lists.
        public void Install()
        {
            byte[] data;
            using (var client = Client()) data = client.DownloadData(Url);
            Swap(Application.ExecutablePath, data, Sha256);
        }

        public static void Swap(string program, byte[] data, string sha256)
        {
            if (Hash(data) != sha256) throw new InvalidDataException("The download didn't match the release.");
            string fresh = program + ".new", old = program + ".old";
            File.WriteAllBytes(fresh, data);
            File.Delete(old);
            File.Move(program, old); // Windows lets a running program be renamed, but not overwritten
            try { File.Move(fresh, program); }
            catch (Exception)
            {
                File.Move(old, program);
                throw;
            }
        }

        /// Starts the new exe, which waits for this one to close.
        public static void Restart()
        {
            Process.Start(Application.ExecutablePath, "--updated " + Process.GetCurrentProcess().Id);
        }

        /// Called on starting: waits for the old copy after an update, and removes its file.
        public static void Tidy(string[] args)
        {
            int old;
            if (args.Length > 1 && args[0] == "--updated" && int.TryParse(args[1], out old))
            {
                try { Process.GetProcessById(old).WaitForExit(15000); }
                catch (ArgumentException) { } // already gone
            }
            try { File.Delete(Application.ExecutablePath + ".old"); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }
}
