// Brightness of the laptop's own screen, through WMI. External monitors don't report here.
using System;
using System.Collections.Generic;
using System.Management;
using System.Runtime.InteropServices;

namespace Palmpad
{
    static class Display
    {
        /// The screens whose brightness can be set, as the page's "displays" list.
        public static object[] List()
        {
            var list = new List<object>();
            try
            {
                using (var search = new ManagementObjectSearcher("root\\wmi", "SELECT * FROM WmiMonitorBrightness WHERE Active=TRUE"))
                    foreach (ManagementObject screen in search.Get())
                        list.Add(new Dictionary<string, object> { { "id", list.Count + 1 }, { "name", "Built-in display" },
                            { "level", Convert.ToInt32(screen["CurrentBrightness"]) / 100.0 }, { "how", "" } });
            }
            catch (ManagementException) { } // no screen that supports it, as on a desktop PC
            catch (COMException) { }
            return list.ToArray();
        }

        public static bool Set(int id, double level)
        {
            try
            {
                int at = 0;
                using (var search = new ManagementObjectSearcher("root\\wmi", "SELECT * FROM WmiMonitorBrightnessMethods WHERE Active=TRUE"))
                    foreach (ManagementObject screen in search.Get())
                    {
                        if (++at != id) continue;
                        screen.InvokeMethod("WmiSetBrightness", new object[] { (uint)0, (byte)Math.Round(Math.Max(0, Math.Min(1, level)) * 100) });
                        return true;
                    }
            }
            catch (ManagementException) { }
            catch (COMException) { }
            return false;
        }
    }
}
