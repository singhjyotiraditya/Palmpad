// The Windows calls Palmpad needs: input, power, and the speaker volume.
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace Palmpad
{
    static class Native
    {
        [StructLayout(LayoutKind.Sequential)]
        struct MOUSEINPUT { public int dx, dy, mouseData; public uint dwFlags, time; public IntPtr extra; }

        [StructLayout(LayoutKind.Sequential)]
        struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr extra; }

        [StructLayout(LayoutKind.Explicit)]
        struct Union { [FieldOffset(0)] public MOUSEINPUT mouse; [FieldOffset(0)] public KEYBDINPUT key; }

        [StructLayout(LayoutKind.Sequential)]
        struct INPUT { public uint type; public Union data; }

        [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint count, INPUT[] inputs, int size);
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")] public static extern bool LockWorkStation();
        [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, uint message, IntPtr w, IntPtr l);
        [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);
        [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr window);
        [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr window, IntPtr dc);
        [DllImport("gdi32.dll")] static extern int GetDeviceCaps(IntPtr dc, int index);

        public static double Scale()
        {
            IntPtr dc = GetDC(IntPtr.Zero);
            int dpi = GetDeviceCaps(dc, 88); // LOGPIXELSX
            ReleaseDC(IntPtr.Zero, dc);
            return dpi > 0 ? dpi / 96.0 : 1;
        }

        static bool Send(INPUT input)
        {
            return SendInput(1, new[] { input }, Marshal.SizeOf(typeof(INPUT))) == 1;
        }

        public static bool Mouse(uint flags, int x, int y, int data)
        {
            var input = new INPUT { type = 0 };
            input.data.mouse = new MOUSEINPUT { dx = x, dy = y, mouseData = data, dwFlags = flags };
            return Send(input);
        }

        public static bool Key(ushort code, bool up)
        {
            // Arrows, the Windows key and media keys are "extended" keys.
            bool extended = (code >= 0x21 && code <= 0x2E) || code == 0x5B || (code >= 0xAD && code <= 0xB3);
            var input = new INPUT { type = 1 };
            input.data.key = new KEYBDINPUT { wVk = code, dwFlags = (extended ? 1u : 0u) | (up ? 2u : 0u) };
            return Send(input);
        }

        public static bool Unicode(char unit, bool up)
        {
            var input = new INPUT { type = 1 };
            input.data.key = new KEYBDINPUT { wScan = unit, dwFlags = 4u | (up ? 2u : 0u) };
            return Send(input);
        }
    }

    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    class DeviceEnumerator { }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator
    {
        int EnumAudioEndpoints(int flow, int state, out IntPtr devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid id, int context, IntPtr parameters, [MarshalAs(UnmanagedType.IUnknown)] out object result);
    }

    [ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioEndpointVolume
    {
        int RegisterControlChangeNotify(IntPtr notify);
        int UnregisterControlChangeNotify(IntPtr notify);
        int GetChannelCount(out uint count);
        int SetMasterVolumeLevel(float level, IntPtr context);
        [PreserveSig] int SetMasterVolumeLevelScalar(float level, IntPtr context);
        int GetMasterVolumeLevel(out float level);
        [PreserveSig] int GetMasterVolumeLevelScalar(out float level);
        int SetChannelVolumeLevel(uint channel, float level, IntPtr context);
        int SetChannelVolumeLevelScalar(uint channel, float level, IntPtr context);
        int GetChannelVolumeLevel(uint channel, out float level);
        int GetChannelVolumeLevelScalar(uint channel, out float level);
        [PreserveSig] int SetMute([MarshalAs(UnmanagedType.Bool)] bool mute, IntPtr context);
        [PreserveSig] int GetMute([MarshalAs(UnmanagedType.Bool)] out bool mute);
    }

    static class Volume
    {
        static IAudioEndpointVolume Endpoint()
        {
            try
            {
                var enumerator = (IMMDeviceEnumerator)new DeviceEnumerator();
                IMMDevice device;
                if (enumerator.GetDefaultAudioEndpoint(0, 1, out device) != 0) return null;
                var id = typeof(IAudioEndpointVolume).GUID;
                object result;
                return device.Activate(ref id, 23, IntPtr.Zero, out result) == 0 ? (IAudioEndpointVolume)result : null;
            }
            catch (COMException) { return null; }
        }

        public static Dictionary<string, object> Read()
        {
            var endpoint = Endpoint();
            float level;
            bool muted;
            if (endpoint == null || endpoint.GetMasterVolumeLevelScalar(out level) != 0 || endpoint.GetMute(out muted) != 0) return null;
            return new Dictionary<string, object> { { "name", "Speakers" }, { "level", level }, { "muted", muted }, { "settable", true } };
        }

        public static bool SetLevel(float level)
        {
            var endpoint = Endpoint();
            return endpoint != null && endpoint.SetMasterVolumeLevelScalar(Math.Max(0, Math.Min(1, level)), IntPtr.Zero) == 0;
        }

        public static bool SetMute(bool mute)
        {
            var endpoint = Endpoint();
            return endpoint != null && endpoint.SetMute(mute, IntPtr.Zero) == 0;
        }
    }
}
