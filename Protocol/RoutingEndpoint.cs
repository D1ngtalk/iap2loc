namespace Iap2Loc.Protocol;

/// <summary>
/// Endpoint list handling shared by the routing backends. Public routing services go down, mirror
/// nodes come and go, and some networks only let a plain-HTTP fallback through, so each backend takes
/// an ordered list of mirrors instead of a single URL.
///
/// The environment variable holds a comma (or semicolon, or whitespace) separated list. The mirror
/// that answered last time is moved to the front on the next call, so a working mirror is not
/// rediscovered on every click.
/// </summary>
internal static class RoutingEndpoint
{
    private static readonly Dictionary<string, string> Preferred = new(StringComparer.Ordinal);
    private static readonly object Gate = new();

    /// <summary>
    /// Reads <paramref name="envName"/>, falls back to <paramref name="fallback"/> when it is unset or
    /// holds no usable absolute http(s) URL, and then ranks the list by the mirror that worked last.
    /// </summary>
    public static IReadOnlyList<string> Resolve(string envName, IReadOnlyList<string> fallback)
    {
        var list = Parse(Environment.GetEnvironmentVariable(envName), fallback);
        string? preferred;
        lock (Gate)
        {
            Preferred.TryGetValue(envName, out preferred);
        }

        return Order(list, preferred);
    }

    /// <summary>Parses a raw mirror list; entries must be absolute http(s) URLs.</summary>
    public static IReadOnlyList<string> Parse(string? raw, IReadOnlyList<string> fallback)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return fallback;
        }

        var parsed = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var entry in raw.Split(new[] { ',', ';', ' ', '\t', '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries))
        {
            var candidate = entry.Trim().TrimEnd('/');
            if (candidate.Length == 0 || !seen.Add(candidate))
            {
                continue;
            }

            if (!Uri.TryCreate(candidate, UriKind.Absolute, out var uri) ||
                (uri.Scheme != Uri.UriSchemeHttp && uri.Scheme != Uri.UriSchemeHttps))
            {
                continue;
            }

            parsed.Add(candidate);
        }

        return parsed.Count > 0 ? parsed : fallback;
    }

    /// <summary>Puts <paramref name="preferred"/> first, leaving the rest of the order untouched.</summary>
    public static IReadOnlyList<string> Order(IReadOnlyList<string> mirrors, string? preferred)
    {
        if (mirrors.Count < 2 || string.IsNullOrEmpty(preferred))
        {
            return mirrors;
        }

        var index = -1;
        for (var i = 0; i < mirrors.Count; i++)
        {
            if (string.Equals(mirrors[i], preferred, StringComparison.OrdinalIgnoreCase))
            {
                index = i;
                break;
            }
        }

        if (index <= 0)
        {
            return mirrors;
        }

        var ordered = new List<string>(mirrors.Count) { mirrors[index] };
        for (var i = 0; i < mirrors.Count; i++)
        {
            if (i != index)
            {
                ordered.Add(mirrors[i]);
            }
        }

        return ordered;
    }

    public static void Remember(string envName, string mirror)
    {
        lock (Gate)
        {
            Preferred[envName] = mirror;
        }
    }

    /// <summary>Short host for diagnostics, so the console does not print a full query URL.</summary>
    public static string Label(string mirror) =>
        Uri.TryCreate(mirror, UriKind.Absolute, out var uri) ? uri.Host : mirror;
}
