// A small QR code maker: byte mode, error correction M, versions 1-6 (up to 106 bytes).
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Text;

namespace Palmpad
{
    static class Qr
    {
        // Per version 1-6: data bytes, error bytes per block, blocks.
        static readonly int[,] Layout = { { 16, 10, 1 }, { 28, 16, 1 }, { 44, 26, 1 }, { 64, 18, 2 }, { 86, 24, 2 }, { 108, 16, 4 } };

        static int Multiply(int a, int b)
        {
            int result = 0;
            for (int i = 7; i >= 0; i--)
            {
                result = (result << 1) ^ ((result >> 7) * 0x11D);
                result ^= ((b >> i) & 1) * a;
            }
            return result & 0xFF;
        }

        static byte[] ErrorBytes(byte[] data, int count)
        {
            var generator = new int[count];
            generator[count - 1] = 1;
            int root = 1;
            for (int i = 0; i < count; i++)
            {
                for (int j = 0; j < count; j++)
                {
                    generator[j] = Multiply(generator[j], root);
                    if (j + 1 < count) generator[j] ^= generator[j + 1];
                }
                root = Multiply(root, 2);
            }
            var remainder = new byte[count];
            foreach (var value in data)
            {
                int factor = value ^ remainder[0];
                Array.Copy(remainder, 1, remainder, 0, count - 1);
                remainder[count - 1] = 0;
                for (int i = 0; i < count; i++) remainder[i] ^= (byte)Multiply(generator[i], factor);
            }
            return remainder;
        }

        static byte[] Codewords(byte[] text, out int version)
        {
            version = 0;
            while (version < 6 && text.Length + 2 > Layout[version, 0]) version++;
            if (version == 6) throw new ArgumentException("Too long for this QR maker");
            int capacity = Layout[version, 0], errors = Layout[version, 1], blocks = Layout[version, 2];
            version++;

            var bits = new List<int>();
            Action<int, int> add = (value, length) => { for (int i = length - 1; i >= 0; i--) bits.Add((value >> i) & 1); };
            add(4, 4);
            add(text.Length, 8);
            foreach (var b in text) add(b, 8);
            add(0, Math.Min(4, capacity * 8 - bits.Count));
            while (bits.Count % 8 != 0) bits.Add(0);
            for (int pad = 0xEC; bits.Count < capacity * 8; pad ^= 0xEC ^ 0x11) add(pad, 8);

            var data = new byte[capacity];
            for (int i = 0; i < bits.Count; i++) data[i / 8] |= (byte)(bits[i] << (7 - i % 8));

            int perBlock = capacity / blocks;
            var parts = new byte[blocks][];
            var checks = new byte[blocks][];
            for (int b = 0; b < blocks; b++)
            {
                parts[b] = new byte[perBlock];
                Array.Copy(data, b * perBlock, parts[b], 0, perBlock);
                checks[b] = ErrorBytes(parts[b], errors);
            }
            var all = new List<byte>();
            for (int i = 0; i < perBlock; i++) for (int b = 0; b < blocks; b++) all.Add(parts[b][i]);
            for (int i = 0; i < errors; i++) for (int b = 0; b < blocks; b++) all.Add(checks[b][i]);
            return all.ToArray();
        }

        static bool[,] Matrix(string text)
        {
            int version;
            var words = Codewords(Encoding.UTF8.GetBytes(text), out version);
            int size = version * 4 + 17;
            var dark = new bool[size, size];      // [x, y]
            var reserved = new bool[size, size];
            Action<int, int, bool> set = (x, y, on) => { dark[x, y] = on; reserved[x, y] = true; };

            for (int i = 0; i < size; i++) { set(6, i, i % 2 == 0); set(i, 6, i % 2 == 0); }
            foreach (var corner in new[] { new Point(3, 3), new Point(size - 4, 3), new Point(3, size - 4) })
                for (int dy = -4; dy <= 4; dy++)
                    for (int dx = -4; dx <= 4; dx++)
                    {
                        int x = corner.X + dx, y = corner.Y + dy, ring = Math.Max(Math.Abs(dx), Math.Abs(dy));
                        if (x >= 0 && x < size && y >= 0 && y < size) set(x, y, ring != 2 && ring != 4);
                    }
            if (version > 1)
                for (int dy = -2; dy <= 2; dy++)
                    for (int dx = -2; dx <= 2; dx++)
                        set(size - 7 + dx, size - 7 + dy, Math.Max(Math.Abs(dx), Math.Abs(dy)) != 1);

            // Format: error level M (00) and mask 0, with its BCH check bits.
            int remainder = 0;
            for (int i = 0; i < 10; i++) remainder = (remainder << 1) ^ ((remainder >> 9) * 0x537);
            int format = remainder ^ 0x5412;
            Func<int, bool> bit = i => ((format >> i) & 1) != 0;
            for (int i = 0; i <= 5; i++) set(8, i, bit(i));
            set(8, 7, bit(6));
            set(8, 8, bit(7));
            set(7, 8, bit(8));
            for (int i = 9; i < 15; i++) set(14 - i, 8, bit(i));
            for (int i = 0; i < 8; i++) set(size - 1 - i, 8, bit(i));
            for (int i = 8; i < 15; i++) set(8, size - 15 + i, bit(i));
            set(8, size - 8, true);

            int next = 0;
            for (int right = size - 1; right >= 1; right -= 2)
            {
                if (right == 6) right = 5;
                for (int step = 0; step < size; step++)
                    for (int side = 0; side < 2; side++)
                    {
                        int x = right - side;
                        int y = ((right + 1) & 2) == 0 ? size - 1 - step : step;
                        if (reserved[x, y]) continue;
                        bool on = next < words.Length * 8 && ((words[next / 8] >> (7 - next % 8)) & 1) != 0;
                        next++;
                        dark[x, y] = on ^ ((x + y) % 2 == 0); // mask 0
                    }
            }
            return dark;
        }

        public static IEnumerable<string> Rows(string text)
        {
            var dark = Matrix(text);
            int size = dark.GetLength(0);
            for (int y = 0; y < size; y++)
            {
                var row = new StringBuilder();
                for (int x = 0; x < size; x++) row.Append(dark[x, y] ? '1' : '0');
                yield return row.ToString();
            }
        }

        public static Bitmap Image(string text, int scale)
        {
            var dark = Matrix(text);
            int size = dark.GetLength(0), border = 4;
            var image = new Bitmap((size + border * 2) * scale, (size + border * 2) * scale);
            using (var g = Graphics.FromImage(image))
            {
                g.Clear(Color.White);
                for (int y = 0; y < size; y++)
                    for (int x = 0; x < size; x++)
                        if (dark[x, y]) g.FillRectangle(Brushes.Black, (x + border) * scale, (y + border) * scale, scale, scale);
            }
            return image;
        }
    }
}
