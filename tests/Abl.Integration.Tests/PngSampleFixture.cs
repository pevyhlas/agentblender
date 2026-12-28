using System.Buffers.Binary;
using System.IO.Compression;

namespace Abl.Integration.Tests;

/// <summary>Independent fixture-only sample decoder, not a host runtime import/export dependency.</summary>
internal static class PngSampleFixture
{
    public static byte[] Decode(byte[] png, int width, int height)
    {
        using var compressed = new MemoryStream();
        var offset = 8;
        while (offset < png.Length)
        {
            var length = BinaryPrimitives.ReadInt32BigEndian(png.AsSpan(offset));
            var type = System.Text.Encoding.ASCII.GetString(png, offset + 4, 4);
            if (type == "IHDR" && (BinaryPrimitives.ReadInt32BigEndian(png.AsSpan(offset + 8)) != width ||
                BinaryPrimitives.ReadInt32BigEndian(png.AsSpan(offset + 12)) != height)) throw new InvalidDataException("fixture dimensions");
            if (type == "IDAT") compressed.Write(png, offset + 8, length);
            offset += length + 12;
        }
        compressed.Position = 0;
        using var inflater = new ZLibStream(compressed, CompressionMode.Decompress);
        var stride = width * 4;
        var rows = new byte[height * (stride + 1)];
        inflater.ReadExactly(rows);
        if (inflater.ReadByte() != -1) throw new InvalidDataException("extra fixture samples");
        var result = new byte[height * stride];
        for (var y = 0; y < height; y++)
        {
            var filter = rows[y * (stride + 1)];
            for (var x = 0; x < stride; x++)
            {
                var at = y * stride + x;
                var left = x >= 4 ? result[at - 4] : 0;
                var up = y > 0 ? result[at - stride] : 0;
                var corner = y > 0 && x >= 4 ? result[at - stride - 4] : 0;
                var predictor = filter switch
                {
                    0 => 0,
                    1 => left,
                    2 => up,
                    3 => (left + up) / 2,
                    4 => Paeth(left, up, corner),
                    _ => throw new InvalidDataException("fixture filter"),
                };
                result[at] = unchecked((byte)(rows[y * (stride + 1) + x + 1] + predictor));
            }
        }
        return result;
    }
    private static int Paeth(int a, int b, int c)
    {
        var p = a + b - c;
        var da = Math.Abs(p - a); var db = Math.Abs(p - b); var dc = Math.Abs(p - c);
        return da <= db && da <= dc ? a : db <= dc ? b : c;
    }
}
