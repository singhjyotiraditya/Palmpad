// ChaCha20-Poly1305, so others on the Wi-Fi can't read your tab titles or see your screen. Matches sendSecret in Server.swift.
using System;
using System.Numerics;
using System.Security.Cryptography;
using System.Text;

namespace Palmpad
{
    static class Secret
    {
        static void Quarter(uint[] x, int a, int b, int c, int d)
        {
            x[a] += x[b]; x[d] ^= x[a]; x[d] = (x[d] << 16) | (x[d] >> 16);
            x[c] += x[d]; x[b] ^= x[c]; x[b] = (x[b] << 12) | (x[b] >> 20);
            x[a] += x[b]; x[d] ^= x[a]; x[d] = (x[d] << 8) | (x[d] >> 24);
            x[c] += x[d]; x[b] ^= x[c]; x[b] = (x[b] << 7) | (x[b] >> 25);
        }

        public static byte[] ChaCha20(byte[] key, byte[] nonce, byte[] data, uint counter)
        {
            var state = new uint[16];
            state[0] = 0x61707865; state[1] = 0x3320646e; state[2] = 0x79622d32; state[3] = 0x6b206574;
            for (int i = 0; i < 8; i++) state[4 + i] = BitConverter.ToUInt32(key, i * 4);
            state[12] = counter;
            for (int i = 0; i < 3; i++) state[13 + i] = BitConverter.ToUInt32(nonce, i * 4);
            var result = new byte[data.Length];
            var x = new uint[16];
            for (int offset = 0; offset < data.Length; offset += 64, state[12]++)
            {
                Array.Copy(state, x, 16);
                for (int round = 0; round < 10; round++)
                {
                    Quarter(x, 0, 4, 8, 12); Quarter(x, 1, 5, 9, 13); Quarter(x, 2, 6, 10, 14); Quarter(x, 3, 7, 11, 15);
                    Quarter(x, 0, 5, 10, 15); Quarter(x, 1, 6, 11, 12); Quarter(x, 2, 7, 8, 13); Quarter(x, 3, 4, 9, 14);
                }
                for (int i = 0; i < 16; i++) x[i] += state[i];
                for (int i = 0; i < 64 && offset + i < data.Length; i++)
                    result[offset + i] = (byte)(data[offset + i] ^ (x[i / 4] >> (8 * (i % 4))));
            }
            return result;
        }

        static BigInteger Number(byte[] data, int at, int length)
        {
            var bytes = new byte[length + 1]; // the extra zero keeps it positive
            Array.Copy(data, at, bytes, 0, length);
            return new BigInteger(bytes);
        }

        public static byte[] Poly1305(byte[] key, byte[] data)
        {
            var r = Number(key, 0, 16) & BigInteger.Parse("00ffffffc0ffffffc0ffffffc0fffffff", System.Globalization.NumberStyles.HexNumber);
            var p = BigInteger.Pow(2, 130) - 5;
            BigInteger sum = 0;
            for (int i = 0; i < data.Length; i += 16)
            {
                int length = Math.Min(16, data.Length - i);
                sum = (sum + Number(data, i, length) + BigInteger.Pow(2, 8 * length)) * r % p;
            }
            sum += Number(key, 16, 16);
            var bytes = sum.ToByteArray();
            var tag = new byte[16];
            Array.Copy(bytes, tag, Math.Min(16, bytes.Length));
            return tag;
        }

        public static string Seal(string token, string nonce, uint count, string json)
        {
            return Convert.ToBase64String(SealBytes(token, "secret:" + nonce, count, Encoding.UTF8.GetBytes(json)));
        }

        /// The sealed message as the page expects it: its number, the scrambled data, then the seal.
        /// The key comes from the pairing code and the label, and a count is never used twice with one key.
        public static byte[] SealBytes(string token, string label, uint count, byte[] data)
        {
            byte[] key;
            using (var hmac = new HMACSHA256(Encoding.UTF8.GetBytes(token)))
                key = hmac.ComputeHash(Encoding.UTF8.GetBytes(label));
            var number = new byte[] { (byte)(count >> 24), (byte)(count >> 16), (byte)(count >> 8), (byte)count };
            var once = new byte[12];
            Array.Copy(number, 0, once, 8, 4);
            var hidden = ChaCha20(key, once, data, 1);

            int padded = (hidden.Length + 15) / 16 * 16;
            var sealedData = new byte[padded + 16];
            Array.Copy(hidden, sealedData, hidden.Length);
            Array.Copy(BitConverter.GetBytes((ulong)hidden.Length), 0, sealedData, padded + 8, 8);
            var tag = Poly1305(ChaCha20(key, once, new byte[32], 0), sealedData);

            var message = new byte[4 + hidden.Length + 16];
            number.CopyTo(message, 0);
            hidden.CopyTo(message, 4);
            tag.CopyTo(message, 4 + hidden.Length);
            return message;
        }
    }
}
