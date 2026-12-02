using System.Globalization;

namespace DownKyi.Windows.Core;

public static class Toolbox
{
    private const string Alphabet = "fZodR9XQDSUm21yCkr6zBqiveYah8bt4xsWpHnJE7jL5VG3guMTKNPAwcF";
    private const ulong Mask = 177451812;
    private const ulong Offset = 8728348608;
    private static readonly int[] Positions = [11, 10, 3, 8, 4, 6];
    private static readonly uint[] Crc = Enumerable.Range(0, 256).Select(number =>
    {
        uint value = (uint)number;
        for (int bit = 0; bit < 8; bit++)
            value = value >> 1 ^ ((value & 1) == 0 ? 0 : 0xedb88320U);
        return value;
    }).ToArray();
    private static readonly uint[] ReverseCrc = Crc.Select((value, index) => (value, index))
        .OrderBy(pair => pair.value >> 24).Select(pair => (uint)pair.index).ToArray();

    public static string ConvertId(string input)
    {
        var parsed = BiliInput.Parse(input);
        if (parsed.Kind != MediaKind.Video || parsed.ShortLink is not null)
            throw new ArgumentException("请输入 AV、BV 或相应的视频链接。");
        if (parsed.Key == "aid")
            return Encode(ulong.Parse(parsed.Value, CultureInfo.InvariantCulture));
        ulong value = 0;
        foreach (int position in Positions.Reverse())
        {
            int digit = Alphabet.IndexOf(parsed.Value[position]);
            if (digit < 0)
                throw InvalidId();
            value = value * 58 + (uint)digit;
        }
        if (value < Offset)
            throw InvalidId();
        ulong aid = (value - Offset) ^ Mask;
        if (aid == 0 || Encode(aid) != parsed.Value)
            throw InvalidId();
        return FormattableString.Invariant($"av{aid}");
    }

    private static string Encode(ulong aid)
    {
        ulong value = (aid ^ Mask) + Offset;
        if (value >= 38_068_692_544)
            throw InvalidId();
        var code = "BV1  4 1 7  ".ToCharArray();
        foreach (int position in Positions)
        {
            code[position] = Alphabet[(int)(value % 58)];
            value /= 58;
        }
        return new string(code);
    }

    private static ArgumentException InvalidId() => new("此编号无法用原版 AV/BV 算法转换。");

    public static IReadOnlyList<ulong> FindSenders(string hash, CancellationToken ct = default)
    {
        hash = hash.Trim();
        if (hash.Length is < 1 or > 8 || !uint.TryParse(hash, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out uint target))
            throw new ArgumentException("请输入一到八位十六进制弹幕发送者哈希。");
        var prefixes = Enumerable.Range(0, 6).Select(_ => new Dictionary<uint, ulong>()).ToArray();
        var result = new SortedSet<ulong>();
        uint targetState = target ^ uint.MaxValue;
        VisitPrefix(uint.MaxValue, 0, 0);
        VisitSuffix(targetState, 0, 1, 0);
        return result.ToArray();

        void VisitPrefix(uint state, ulong number, int length)
        {
            if (length == 5)
                return;
            ct.ThrowIfCancellationRequested();
            for (uint digit = length == 0 ? 1U : 0U; digit <= 9; digit++)
            {
                uint following = state >> 8 ^ Crc[(state ^ (digit + 48)) & 255];
                ulong prefix = number * 10 + digit;
                prefixes[length + 1][following] = prefix;
                if (following == targetState)
                    result.Add(prefix);
                VisitPrefix(following, prefix, length + 1);
            }
        }

        void VisitSuffix(uint state, ulong suffix, ulong factor, int depth)
        {
            if (depth > 0 && prefixes[5].TryGetValue(state, out ulong prefix))
                result.Add(prefix * factor + suffix);
            if (depth >= 6)
                return;
            if (depth <= 2)
                ct.ThrowIfCancellationRequested();
            uint index = ReverseCrc[state >> 24];
            uint high = (state ^ Crc[index]) << 8;
            for (uint digit = 0; digit <= 9; digit++)
                VisitSuffix(high | (index ^ (digit + 48)), suffix + digit * factor, factor * 10, depth + 1);
        }
    }
}
