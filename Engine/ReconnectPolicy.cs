namespace Iap2Loc.Engine;

/// <summary>
/// Backoff for rebuilding a session whose transport died: the first retry waits
/// <see cref="InitialDelayMs"/> and every further failure doubles the wait, capped at
/// <see cref="MaxDelayMs"/>.
/// </summary>
internal static class ReconnectPolicy
{
    public const int InitialDelayMs = 3000;

    public const int MaxDelayMs = 30_000;

    /// <summary>
    /// A session that lasted at least this long really worked, so its next failure may start from the
    /// initial delay again.
    /// </summary>
    public const int StableSessionMs = 10_000;

    /// <summary>Delay to use after a failure that already waited <paramref name="currentDelayMs"/>.</summary>
    public static int Next(int currentDelayMs) =>
        Math.Min(MaxDelayMs, Math.Max(InitialDelayMs, currentDelayMs * 2));

    /// <summary>
    /// The delay to wait after a connection dropped. A stable session resets the backoff; a transport
    /// that answers and hangs up immediately must not, or the retry settles into a fixed few seconds
    /// and the operator sees a session that never stays connected.
    /// </summary>
    public static int AfterFailure(int currentDelayMs, long sessionLifetimeMs) =>
        sessionLifetimeMs >= StableSessionMs ? InitialDelayMs : Next(currentDelayMs);
}