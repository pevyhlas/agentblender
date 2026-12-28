using System.Buffers.Binary;
using System.IO.Compression;
using System.Text;
using Xunit;

namespace Abl.Integration.Tests;

/// <summary>Test-only reader for the reference Blender's multipart ZIP scanline fixtures.</summary>
internal static class ExrSampleFixture
{
    public static void Check(string path, bool sampleIndices = false)
    {
        using var file = new BinaryReader(File.OpenRead(path));
        Assert.Equal(20000630, file.ReadInt32());
        Assert.NotEqual(0, file.ReadInt32() & 0x1000); // multipart
        var channels = new HashSet<string>();
        var parts = new List<(string Name, int Chunks)>();
        while (ReadString(file) is { Length: > 0 } key)
        {
            var attributes = new Dictionary<string, byte[]>();
            do
            {
                ReadString(file); // attribute type
                attributes.Add(key, file.ReadBytes(file.ReadInt32()));
                key = ReadString(file);
            } while (key.Length > 0);
            var name = Encoding.ASCII.GetString(attributes["name"]);
            parts.Add((name, BinaryPrimitives.ReadInt32LittleEndian(attributes["chunkCount"])));
            Assert.Equal("scanlineimage", Encoding.ASCII.GetString(attributes["type"]));
            Assert.Equal(3, Assert.Single(attributes["compression"])); // ZIP, 16 scanlines
            using var list = new BinaryReader(new MemoryStream(attributes["channels"]));
            while (ReadString(list) is { Length: > 0 } channel)
            {
                channels.Add(channel);
                Assert.Equal(2, list.ReadInt32()); // FLOAT, not HALF
                list.ReadInt32(); // linear flag and padding
                Assert.Equal(1, list.ReadInt32());
                Assert.Equal(1, list.ReadInt32());
            }
        }
        foreach (var channel in new[] { "Depth.Z", "Normal.X", "Normal.Y", "Normal.Z", "Object Index.X", "Material Index.X" })
            Assert.Contains("ViewLayer." + channel, channels);
        if (!sampleIndices) return;

        // The red plane is centered at (24,24) on this 96x48 canvas. Both index
        // parts have one float channel; read the second 16-line block in each.
        var table = file.BaseStream.Position;
        foreach (var (name, expected) in new[] { ("ViewLayer.Object Index", 7f), ("ViewLayer.Material Index", 3f) })
        {
            int part = parts.FindIndex(p => p.Name == name);
            Assert.True(part >= 0);
            file.BaseStream.Position = table + 8L * (parts.Take(part).Sum(p => p.Chunks) + 1);
            file.BaseStream.Position = file.ReadInt64();
            Assert.Equal(part, file.ReadInt32());
            Assert.Equal(16, file.ReadInt32());
            var block = Unzip(file.ReadBytes(file.ReadInt32()), 96 * 16 * 4);
            Assert.Equal(expected, BinaryPrimitives.ReadSingleLittleEndian(block.AsSpan(((24 - 16) * 96 + 24) * 4)));
            Assert.Equal(0f, BinaryPrimitives.ReadSingleLittleEndian(block)); // background
        }
    }

    private static string ReadString(BinaryReader input)
    {
        var text = new StringBuilder();
        for (byte b = input.ReadByte(); b != 0; b = input.ReadByte()) text.Append((char)b);
        return text.ToString();
    }

    private static byte[] Unzip(byte[] packed, int size)
    {
        if (packed.Length == size) return packed; // incompressible block stored raw
        using var stream = new ZLibStream(new MemoryStream(packed), CompressionMode.Decompress);
        var bytes = new byte[size];
        stream.ReadExactly(bytes);
        Assert.Equal(-1, stream.ReadByte());
        // Undo the byte-difference predictor, then interleave even and odd bytes.
        for (int i = 1; i < size; i++)
            bytes[i] = unchecked((byte)(bytes[i - 1] + bytes[i] - 128));
        var raw = new byte[size];
        for (int i = 0; i < size; i++)
            raw[i] = bytes[i / 2 + i % 2 * (size / 2)];
        return raw;
    }
}
