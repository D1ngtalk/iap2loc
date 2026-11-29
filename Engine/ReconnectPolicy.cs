namespace Iap2Loc.Engine;

/// <summary>
/// Backoff for rebuilding a session whose transport died: the first retry waits
/// <see cref="InitialDelayMs"/> and every further failure doubles the wait, capped at
/// <see cref="MaxDelayMs"/>. A successful start resets the delay to the initial value.
/// </summary>
internal static class ReconnectPolicy
{
    public const int InitialDelayMs = 3000;

    public const int MaxDelayMs = 30_000;

    /// <summary>Delay to use after a failure that already waited <paramref name="currentDelayMs"/>.</summary>
    public static int Next(int currentDelayMs) =>
        Math.Min(MaxDelayMs, Math.Max(InitialDelayMs, currentDelayMs * 2));
}
