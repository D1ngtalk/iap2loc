using System.Text;

namespace Iap2Loc.Protocol;

/// <summary>
/// The accessory brain: answers identification and MFi authentication, then streams NMEA
/// LocationInformation at the requested rate whenever the phone has subscribed. The target is a
/// shared, mutable object so the map can be clicked while the session stays connected.
/// </summary>
internal sealed class LocationSession : IDisposable
{
    private readonly Iap2Link _link;
    private readonly LocationTarget _target;
    private readonly AccessoryIdentity _identity;
    private readonly MfiSigner? _signer;
    private readonly byte[]? _bluetoothAdapter;

    private readonly object _timerGate = new();
    private Timer? _timer;
    private volatile bool _subscribed;
    private volatile Subscription? _subscription;
    private readonly Dictionary<int, long> _lastSent = new();
    private readonly object _pushGate = new();
    private double _lastFixLatitude;
    private double _lastFixLongitude;
    private bool _hasLastFix;
    private long _lastFixTicks;
    private long _coolingUntil;
    private int _intervalMs;
    private int _pushed;
    private bool _disposed;

    /// <summary>A displacement beyond this is a new target, not jitter or a path step.</summary>
    private const double JumpThresholdMeters = 100;

    /// <summary>What the phone asked for in 0xFFFA: sentence ids 1/2 and optional periods.</summary>
    private sealed record Subscription(HashSet<int> Sentences, Dictionary<int, int> RequestedMs);

    public LocationSession(
        Iap2Link link,
        LocationTarget target,
        AccessoryIdentity identity,
        MfiSigner? signer,
        int intervalMs,
        byte[]? bluetoothAdapter = null)
    {
        _link = link;
        _target = target;
        _identity = identity;
        _signer = signer;
        _intervalMs = Math.Max(10, intervalMs);
        _bluetoothAdapter = bluetoothAdapter;
        _link.CsmReceived += OnCsm;
    }

    /// <summary>Raised on 0x1D02 (true) or 0x1D03 (false, with the offending parameters).</summary>
    public event Action<bool, string>? IdentificationFinished;

    public bool Authenticated { get; private set; }

    public bool Subscribed => _subscribed;

    public int MessagesPushed => _pushed;

    public void SetInterval(int intervalMs)
    {
        var next = Math.Max(10, intervalMs);
        lock (_timerGate)
        {
            if (next == _intervalMs)
            {
                return;
            }

            _intervalMs = next;
            if (_timer is not null)
            {
                try { _timer.Change(0, Timeout.Infinite); } catch (ObjectDisposedException) { }
            }
        }
    }

    private void OnCsm(ushort messageId, IReadOnlyDictionary<int, byte[]> parameters)
    {
        try
        {
            switch (messageId)
            {
                case 0x1D00:
                    Log.Step($"rx 0x1D00 StartIdentification → tx 0x1D01 " +
                             $"(transport 17 {(_bluetoothAdapter is null ? "absent" : "present")})");
                    _link.Send(0x1D01, Identification.Build(_identity, _bluetoothAdapter));
                    break;

                case 0x1D02:
                    Log.Ok("rx 0x1D02 IdentificationAccepted");
                    IdentificationFinished?.Invoke(true, string.Empty);
                    break;

                case 0x1D03:
                    var detail = Describe(parameters);
                    Log.Error($"rx 0x1D03 IdentificationRejected, offending parameters: {detail}{Hint(parameters)}");
                    IdentificationFinished?.Invoke(false, detail);
                    break;

                case 0xAA00:
                    if (_signer is null)
                    {
                        Log.Warn("rx 0xAA00 RequestAuthenticationCertificate, but no identity was given");
                        break;
                    }

                    Log.Step($"rx 0xAA00 RequestAuthenticationCertificate → tx 0xAA01 ({_signer.Certificate.Length} bytes)");
                    _link.Send(0xAA01, Csm.Param(0, _signer.Certificate));
                    break;

                case 0xAA02:
                    if (_signer is null)
                    {
                        Log.Warn("rx 0xAA02 challenge, but no identity was given; authentication cannot succeed");
                        break;
                    }

                    if (!parameters.TryGetValue(0, out var challenge) || challenge.Length == 0)
                    {
                        Log.Error("rx 0xAA02 without a challenge in parameter 0");
                        break;
                    }

                    var signature = _signer.SignChallenge(challenge);
                    Log.Step($"rx 0xAA02 challenge ({challenge.Length} B) → tx 0xAA03 signature ({signature.Length} B)");
                    _link.Send(0xAA03, Csm.Param(0, signature));
                    break;

                case 0xAA04:
                    Log.Error("rx 0xAA04 AuthenticationFailed: the phone rejected the certificate or the signature");
                    break;

                case 0xAA05:
                    Authenticated = true;
                    Log.Ok("rx 0xAA05 AuthenticationSucceeded");
                    break;

                case 0xFFFA:
                {
                    var subscription = ParseSubscription(parameters);
                    lock (_timerGate)
                    {
                        if (_disposed)
                        {
                            break;
                        }

                        _subscription = subscription;
                        if (!_subscribed)
                        {
                            _subscribed = true;
                            _target.ResumePath();
                        }
                    }

                    lock (_pushGate)
                    {
                        _lastSent.Clear();
                        Volatile.Write(ref _coolingUntil, 0);
                    }

                    Log.Ok($"rx 0xFFFA StartLocationInformation, {Describe(subscription)}");
                    Log.Info($"0xFFFA raw parameters: {DescribeRaw(parameters)}");
                    StartTimer();
                    RestartTimer();
                    break;
                }

                case 0xFFFC:
                {
                    var paused = false;
                    lock (_timerGate)
                    {
                        _subscription = null;
                        if (_subscribed)
                        {
                            _subscribed = false;
                            _target.PausePath();
                            paused = _target.PathPaused;
                        }
                    }

                    lock (_pushGate)
                    {
                        _hasLastFix = false;
                        Volatile.Write(ref _coolingUntil, 0);
                    }

                    Log.Info("rx 0xFFFC StopLocationInformation");
                    StopTimer();
                    if (paused)
                    {
                        Log.Info("路径已冻结：手机停止订阅，恢复订阅后从当前点继续");
                    }

                    break;
                }

                case 0xEA00:
                case 0xEA01:
                    Log.Trace($"rx 0x{messageId:X4} external accessory protocol session (ignored)");
                    break;

                default:
                    Log.Trace($"rx 0x{messageId:X4} parameters=[{Describe(parameters)}]");
                    break;
            }
        }
        catch (Exception ex)
        {
            Log.Error($"handling 0x{messageId:X4} failed: {ex.Message}");
        }
    }

    private void StartTimer()
    {
        lock (_timerGate)
        {
            if (_disposed || _timer is not null)
            {
                return;
            }

            var state = _target.Snapshot();
            Log.Info(state.Mode == TargetMode.Path
                ? $"streaming {PlannedInterval()} ms NMEA along {state.RoutePoints} points " +
                  (state.PathTimed
                      ? $"({state.RouteLengthMeters / 1000:F2} km over " +
                        $"{TimeSpan.FromSeconds(state.PathDurationSeconds):hh\\:mm\\:ss} of GPX time)"
                      : $"({state.RouteLengthMeters / 1000:F2} km at {state.PathSpeedMps * 3.6:F1} km/h)")
                : $"streaming {PlannedInterval()} ms NMEA for {state.Latitude:F6},{state.Longitude:F6}");
            _timer = new Timer(_ => Push(), null, 0, Timeout.Infinite);
        }
    }

    private void StopTimer()
    {
        lock (_timerGate)
        {
            _timer?.Dispose();
            _timer = null;
        }
    }

    private void Push()
    {
        try
        {
            if (_disposed || !_subscribed || _link.State != LinkState.Normal)
            {
                return;
            }

            lock (_pushGate)
            {
                var now = DateTime.UtcNow;

                // After a teleport the stream stays silent for a moment: iOS fuses the far-away fix
                // into its previous track and reports a kilometre-wide accuracy until locationd is
                // restarted, so the new target is announced as a fresh fix instead.
                var coolingUntil = Volatile.Read(ref _coolingUntil);
                if (coolingUntil > 0)
                {
                    if (Environment.TickCount64 < coolingUntil)
                    {
                        return;
                    }

                    Volatile.Write(ref _coolingUntil, 0);
                }

                var fix = _target.Next();

                if (_hasLastFix)
                {
                    var displacement = Geo.Distance(
                        new GeoPoint(_lastFixLatitude, _lastFixLongitude),
                        new GeoPoint(fix.Latitude, fix.Longitude));

                    if (TrackMotion.NeedsColdStart(displacement))
                    {
                        _hasLastFix = false;
                        Volatile.Write(ref _coolingUntil, Environment.TickCount64 + TrackMotion.ColdStartPauseMs);
                        Log.Warn($"位置跳变 {displacement / 1000:F1} km：冷启动定位流，暂停 " +
                                 $"{TrackMotion.ColdStartPauseMs / 1000.0:F1} s 后以新位置重新开始。" +
                                 "若手机仍显示 km 级精度，切换一次“定位服务”开关即可重建会话");
                        return;
                    }
                }

                var (speed, bearing) = MotionFor(fix);
                var subscription = _subscription;

                var nmea = Nmea.Encode(
                    fix.Latitude,
                    fix.Longitude,
                    fix.AltitudeMeters,
                    bearing,
                    speed,
                    fix.AccuracyMeters,
                    fix.Quality,
                    fix.Satellites,
                    now);

                var parameters = new List<byte[]>();
                var sent = new List<int>();
                var tick = Environment.TickCount64;

                foreach (var sentence in nmea.Split("\r\n", StringSplitOptions.RemoveEmptyEntries))
                {
                    var id = SentenceId(sentence);
                    if (subscription is { Sentences.Count: > 0 } && !subscription.Sentences.Contains(id))
                    {
                        continue;
                    }

                    if (!Due(subscription, id, tick))
                    {
                        continue;
                    }

                    parameters.Add(Csm.Param(0, Encoding.UTF8.GetBytes(sentence + "\r\n\0")));
                    sent.Add(id);
                }

                if (parameters.Count == 0)
                {
                    return;
                }

                _link.Send(0xFFFB, parameters.ToArray());

                // Only RMC carries speed and course, so the jump marker is consumed when RMC goes out.
                if (sent.Contains(2))
                {
                    _lastFixLatitude = fix.Latitude;
                    _lastFixLongitude = fix.Longitude;
                    _lastFixTicks = Environment.TickCount64;
                    _hasLastFix = true;
                }

                foreach (var id in sent)
                {
                    _lastSent[id] = tick;
                }

                var count = Interlocked.Increment(ref _pushed);
                if (count == 1 || count % 30 == 0)
                {
                    Log.Trace($"tx 0xFFFB #{count} {parameters.Count} sentence(s), first: {nmea.Split("\r\n")[0]}");
                }
            }
        }
        catch (Exception ex)
        {
            Log.Warn($"sending 0xFFFB failed: {ex.Message}");
        }
        finally
        {
            Rearm();
        }
    }

    /// <summary>
    /// A 1000 km jump with GPRMC speed 0 is a contradiction, and a receiver is likely to throw the fix
    /// away. On the frame that jumps, report a cruise speed and the bearing towards the new point; the
    /// next frame falls back to the target's own speed (usually 0), which is what a parked car looks like.
    /// </summary>
    private (double? Speed, double? Bearing) MotionFor(LocationFix fix)
    {
        if (!_hasLastFix)
        {
            return (fix.SpeedMetersPerSecond, fix.BearingDegrees);
        }

        var from = new GeoPoint(_lastFixLatitude, _lastFixLongitude);
        var to = new GeoPoint(fix.Latitude, fix.Longitude);
        var distance = Geo.Distance(from, to);
        if (distance < JumpThresholdMeters)
        {
            return (fix.SpeedMetersPerSecond, fix.BearingDegrees);
        }

        var bearing = Geo.Bearing(from, to);
        var gap = Math.Max(0.05, (Environment.TickCount64 - _lastFixTicks) / 1000.0);
        var speed = TrackMotion.JumpSpeed(distance, gap);
        Log.Info($"位置跳变 {distance / 1000:F1} km / 间隔 {gap:F1} s，" +
                 $"该帧按 {speed:F1} m/s、航向 {bearing:F0}° 上报");
        return (speed, bearing);
    }

    /// <summary>A sentence is due when its own period elapsed; the device period wins when it asked for one.</summary>
    private bool Due(Subscription? subscription, int sentenceId, long now)
    {
        if (!_lastSent.TryGetValue(sentenceId, out var last))
        {
            return true;
        }

        return now - last >= EffectiveInterval(subscription, sentenceId);
    }

    private int EffectiveInterval(Subscription? subscription, int sentenceId) =>
        subscription is not null &&
        subscription.RequestedMs.TryGetValue(sentenceId, out var requested) &&
        requested > 0
            ? requested
            : _intervalMs;

    /// <summary>Logging only: the cadence the device asked for, or our own interval.</summary>
    private int PlannedInterval()
    {
        var subscription = _subscription;
        if (subscription is null)
        {
            return _intervalMs;
        }

        var fastest = int.MaxValue;
        foreach (var id in TrackedSentences(subscription))
        {
            fastest = Math.Min(fastest, EffectiveInterval(subscription, id));
        }

        return fastest == int.MaxValue ? _intervalMs : fastest;
    }

    /// <summary>One-shot timer: wake up exactly when the next sentence is due, then rearm.</summary>
    private int NextDelay()
    {
        var now = Environment.TickCount64;
        var coolingRemaining = TrackMotion.ColdStartRemainingMs(Volatile.Read(ref _coolingUntil), now);
        if (coolingRemaining > 0)
        {
            return Math.Max(10, coolingRemaining);
        }

        var subscription = _subscription;
        if (subscription is null)
        {
            return _intervalMs;
        }

        var soonest = int.MaxValue;
        foreach (var id in TrackedSentences(subscription))
        {
            var interval = EffectiveInterval(subscription, id);
            var elapsed = _lastSent.TryGetValue(id, out var last) ? now - last : interval;
            soonest = Math.Min(soonest, interval - (int)elapsed);
        }

        return soonest == int.MaxValue ? _intervalMs : Math.Max(10, soonest);
    }

    private static int[] TrackedSentences(Subscription subscription) =>
        subscription.Sentences.Count > 0 ? subscription.Sentences.ToArray() : new[] { 1, 2 };

    private void RestartTimer()
    {
        lock (_timerGate)
        {
            if (_timer is null)
            {
                return;
            }

            try { _timer.Change(0, Timeout.Infinite); } catch (ObjectDisposedException) { }
        }
    }

    private void Rearm()
    {
        lock (_timerGate)
        {
            if (_timer is null || _disposed)
            {
                return;
            }

            try { _timer.Change(NextDelay(), Timeout.Infinite); } catch (ObjectDisposedException) { }
        }
    }

    private static string Describe(IReadOnlyDictionary<int, byte[]> parameters) =>
        string.Join(", ", parameters.Select(pair => $"{pair.Key}:{pair.Value.Length}B"));

    /// <summary>
    /// Every parameter the phone actually sent, including ids the subscription parser does not know.
    /// Periods are decoded because "0x8001=250ms" is easier to read than four hex bytes.
    /// </summary>
    private static string DescribeRaw(IReadOnlyDictionary<int, byte[]> parameters) =>
        parameters.Count == 0
            ? "none"
            : string.Join(", ", parameters
                .OrderBy(pair => pair.Key)
                .Select(pair =>
                {
                    if (pair.Key is 0x8001 or 0x8002 && pair.Value.Length == 4)
                    {
                        var milliseconds = (pair.Value[0] << 24) | (pair.Value[1] << 16) |
                                           (pair.Value[2] << 8) | pair.Value[3];
                        return $"0x{pair.Key:X4}={milliseconds}ms";
                    }

                    return pair.Value.Length == 0
                        ? $"0x{pair.Key:X4}(empty)"
                        : $"0x{pair.Key:X4}({pair.Value.Length}B)";
                }));

    /// <summary>
    /// 0xFFFA carries the sentence ids it wants as empty parameters 1 (GGA) and 2 (RMC);
    /// 0x8001 / 0x8002 are the matching periods in milliseconds. A period the device asks for
    /// overrides the configured interval; the configured value only applies when it asks for none.
    /// </summary>
    private static Subscription ParseSubscription(IReadOnlyDictionary<int, byte[]> parameters)
    {
        var sentences = new HashSet<int>();
        var periods = new Dictionary<int, int>();

        foreach (var (id, data) in parameters)
        {
            if (id is 1 or 2 && data.Length == 0)
            {
                sentences.Add(id);
            }
            else if (id is 0x8001 or 0x8002 && data.Length == 4)
            {
                var milliseconds = (data[0] << 24) | (data[1] << 16) | (data[2] << 8) | data[3];
                if (milliseconds > 0)
                {
                    periods[id - 0x8000] = milliseconds;
                }
            }
        }

        return new Subscription(sentences, periods);
    }

    private string Describe(Subscription subscription)
    {
        var known = new[] { (Id: 1, Name: "gga"), (Id: 2, Name: "rmc") };
        var sentences = subscription.Sentences.Count == 0
            ? "all"
            : string.Join(",", known.Where(item => subscription.Sentences.Contains(item.Id)).Select(item => item.Name));
        var periods = subscription.RequestedMs.Count == 0
            ? "none"
            : string.Join(",", known.Where(item => subscription.RequestedMs.ContainsKey(item.Id))
                .Select(item => $"{item.Name} {subscription.RequestedMs[item.Id]}ms"));

        return $"sentences=[{sentences}], requested=[{periods}], sending every {PlannedInterval()} ms";
    }

    private static int SentenceId(string sentence) =>
        sentence.StartsWith("$GPGGA", StringComparison.Ordinal) ||
        sentence.StartsWith("$GNGGA", StringComparison.Ordinal)
            ? 1
            : sentence.StartsWith("$GPRMC", StringComparison.Ordinal) ||
              sentence.StartsWith("$GNRMC", StringComparison.Ordinal)
                ? 2
                : 0;

    /// <summary>Maps the parameter ids iOS quotes in 0x1D03 to the thing that is usually wrong.</summary>
    private static string Hint(IReadOnlyDictionary<int, byte[]> parameters)
    {
        var hints = new List<string>();
        if (parameters.ContainsKey(6)) hints.Add("6 = declared messages sent, iOS refuses one of them");
        if (parameters.ContainsKey(7)) hints.Add("7 = declared messages received, iOS refuses one of them");
        if (parameters.ContainsKey(16)) hints.Add("16 = USB transport component");
        if (parameters.ContainsKey(17)) hints.Add("17 = Bluetooth transport component was missing or malformed");
        if (parameters.ContainsKey(22)) hints.Add("22 = location component, check the nested parameters");
        if (parameters.ContainsKey(24)) hints.Add("24 = Wi-Fi transport component");
        return hints.Count == 0 ? string.Empty : " (" + string.Join("; ", hints) + ")";
    }

    public void Dispose()
    {
        lock (_timerGate)
        {
            if (_disposed)
            {
                return;
            }

            _disposed = true;
            _subscription = null;
            if (_subscribed)
            {
                _subscribed = false;
                _target.PausePath();
            }

            _timer?.Dispose();
            _timer = null;
        }

        _link.CsmReceived -= OnCsm;
    }
}
