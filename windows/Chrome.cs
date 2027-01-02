// The Chrome and Edge pages on the phone: their buttons, and the list of open tabs.
// Like Sources/Actions.swift, the phone can only name an action from a fixed list, and keys are
// only sent once Chrome is confirmed to be the window in front.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Automation;

namespace Palmpad
{
    static class Chrome
    {
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr window, int command);
        [DllImport("user32.dll")] static extern bool PostMessage(IntPtr window, uint message, IntPtr w, IntPtr l);

        // Tabs the phone has been told about. Only used on the Apps thread.
        static readonly Dictionary<string, KeyValuePair<IntPtr, AutomationElement>> shown = new Dictionary<string, KeyValuePair<IntPtr, AutomationElement>>();

        /// What you typed as a web address: the site itself if it looks like one, or else a search.
        public static string Address(string text)
        {
            text = text.Trim();
            Uri url;
            if (!Regex.IsMatch(text, @"\s"))
            {
                if (Regex.IsMatch(text, @"^https?://", RegexOptions.IgnoreCase) && Uri.TryCreate(text, UriKind.Absolute, out url)) return url.AbsoluteUri;
                if (Regex.IsMatch(text, @"^localhost([:/?#]|$)") && Uri.TryCreate("http://" + text, UriKind.Absolute, out url)) return url.AbsoluteUri;
                if (Regex.IsMatch(text, @"^[^/?#:@]+\.\p{L}{2,}([:/?#]|$)") && Uri.TryCreate("https://" + text, UriKind.Absolute, out url)) return url.AbsoluteUri;
            }
            return "https://www.google.com/search?q=" + Uri.EscapeDataString(text);
        }

        static bool BringForward(IntPtr window)
        {
            Apps.Raise(window);
            for (int i = 0; i < 40; i++)
            {
                if (GetForegroundWindow() == window) return true;
                Thread.Sleep(50);
            }
            return false;
        }

        public static bool Run(int pid, string action, string text, Input input)
        {
            var window = (IntPtr)pid;
            var program = Apps.BrowserProgram(window);
            if (program == null) return false;
            if (input.DryRun) { Console.WriteLine("event: do " + Apps.Browser(window) + " " + action + " " + text); return true; }
            if (text.Length > 4000) text = text.Substring(0, 4000);

            if (action == "front") return BringForward(window);
            if (action == "hide" || action == "quit")
            {
                foreach (var one in Apps.BrowserWindows(Apps.Browser(window)))
                    if (action == "hide") ShowWindow(one, 6 /* minimise */);
                    else PostMessage(one, 0x0010 /* close, so the browser can still ask first */, IntPtr.Zero, IntPtr.Zero);
                return true;
            }
            if (action == "search")
            {
                if (text.Trim().Length == 0) return false;
                // The address always starts with http and has its quotes escaped, so it can't pass as an option.
                BringForward(window);
                Process.Start(program, "\"" + Address(text) + "\"");
                return true;
            }

            const ushort ctrl = 0x11, shift = 0x10, alt = 0x12;
            ushort[] held;
            ushort key;
            switch (action)
            {
                case "back": held = new[] { alt }; key = 0x25; break;
                case "forward": held = new[] { alt }; key = 0x27; break;
                case "reload": held = new[] { ctrl }; key = 0x52; break;
                case "reopen": held = new[] { ctrl, shift }; key = 0x54; break;
                case "incognito": held = new[] { ctrl, shift }; key = 0x4E; break;
                case "new": held = new[] { ctrl }; key = 0x4E; break;
                case "newTab": held = new[] { ctrl }; key = 0x54; break;
                default: return false;
            }
            if (!BringForward(window)) return false;
            input.Chord(held, key);
            return true;
        }

        /// Every tab of every ordinary window; Incognito and InPrivate windows are left out.
        public static List<Dictionary<string, object>> Tabs(string browser)
        {
            shown.Clear();
            var list = new List<Dictionary<string, object>>();
            bool first = true;
            foreach (var window in Apps.BrowserWindows(browser)) // front window first
            {
                var root = AutomationElement.FromHandle(window);
                if (root.Current.Name.IndexOf(browser == "edge" ? "InPrivate" : "Incognito", StringComparison.OrdinalIgnoreCase) >= 0) continue;
                var strip = root.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Tab));
                if (strip == null) continue;
                var tabs = strip.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.TabItem));
                foreach (AutomationElement tab in tabs)
                {
                    object pattern;
                    bool selected = tab.TryGetCurrentPattern(SelectionItemPattern.Pattern, out pattern) && ((SelectionItemPattern)pattern).Current.IsSelected;
                    var id = (list.Count + 1).ToString();
                    shown[id] = new KeyValuePair<IntPtr, AutomationElement>(window, tab);
                    // The browser adds memory use or sleep to some names.
                    var title = Regex.Replace(tab.Current.Name, @" - (High memory usage|Memory usage|Sleeping)( - [\d.,]+ [KMG]B)?$", "");
                    list.Add(new Dictionary<string, object> { { "id", id }, { "title", title }, { "site", "" }, { "now", first && selected } });
                }
                first = false;
            }
            return list;
        }

        public static bool Tab(string action, string id, Input input)
        {
            if (action != "show" && action != "close") return false;
            if (input.DryRun) { Console.WriteLine("event: tab " + action + " " + id); return true; }
            KeyValuePair<IntPtr, AutomationElement> tab;
            if (!shown.TryGetValue(id, out tab)) return false;
            try
            {
                object pattern;
                if (action == "close")
                {
                    var button = tab.Value.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button));
                    if (button != null && button.TryGetCurrentPattern(InvokePattern.Pattern, out pattern))
                    {
                        ((InvokePattern)pattern).Invoke();
                        return true;
                    }
                }
                if (!tab.Value.TryGetCurrentPattern(SelectionItemPattern.Pattern, out pattern)) return false;
                ((SelectionItemPattern)pattern).Select();
                if (!BringForward(tab.Key)) return false;
                if (action == "close") input.Chord(new ushort[] { 0x11 }, 0x57); // Ctrl+W
                return true;
            }
            catch (ElementNotAvailableException) { return false; } // the tab has gone since
        }
    }
}
