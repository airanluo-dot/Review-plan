// Extra acceptance harness. Compiled only with the exact, unmodified
// DropSpace downloader sources extracted by test_cloud_transport_reference.sh.
using System.Diagnostics;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using DropSpace.Infrastructure.Downloads;

var intervals = new StringBuilder();
int examples = 0;
foreach (long bytes in new long[] { 1, 2, 131_079, 16_777_219, 2_147_483_647, 5L << 30 })
foreach (int slots in new[] { 1, 2, 3, 4, 17, 32, 127, 255, 256, 1024 })
{
    var plan = HttpByteRangePlanner.Create(bytes, slots, 16_384);
    if (plan.Sum(x => x.Length) != bytes || plan.Count > 256) throw new InvalidDataException("Invalid plan");
    foreach (var span in plan)
        intervals.Append(FormattableString.Invariant($"{bytes},{slots},{span.From},{span.To}\n"));
    examples++;
}
Console.WriteLine($"C# plan examples={examples} sha256={Convert.ToHexStringLower(SHA256.HashData(Encoding.ASCII.GetBytes(intervals.ToString())))}");

var files = new Dictionary<string, byte[]> {
    ["small"] = new byte[(12 << 20) + 179],
    ["tail"] = new byte[(16 << 20) + 3]
};
var random = new Random(42);
foreach (var data in files.Values) random.NextBytes(data);
var hashes = files.ToDictionary(pair => pair.Key, pair => Convert.ToHexString(SHA256.HashData(pair.Value)));
int probes = 0, shards = 0, queuedCalls = 0;
var builder = WebApplication.CreateBuilder();
builder.Logging.ClearProviders();
builder.WebHost.ConfigureKestrel(options => options.Listen(IPAddress.Loopback, 0));
await using var server = builder.Build();
server.MapGet("/{name}", async (HttpContext request, string name) =>
{
    const string tag = "\"synthetic-only\"";
    if (!files.TryGetValue(name, out var bytes))
    {
        Interlocked.Increment(ref queuedCalls);
        request.Response.StatusCode = 404;
        return;
    }
    var range = request.Request.GetTypedHeaders().Range?.Ranges.Single();
    if (range?.From is not long from || range.To is not long to || from < 0 || to < from || to >= bytes.Length ||
        (to > 0 && request.Request.Headers.IfRange != tag))
    {
        request.Response.StatusCode = 400;
        return;
    }
    if (to == 0) Interlocked.Increment(ref probes);
    else Interlocked.Increment(ref shards);
    request.Response.StatusCode = 206;
    request.Response.Headers.ETag = tag;
    request.Response.Headers.ContentRange = $"bytes {from}-{to}/{bytes.Length}";
    request.Response.ContentLength = to - from + 1;
    for (var offset = (int)from; offset <= to; offset += 65536)
        await request.Response.Body.WriteAsync(bytes.AsMemory(offset, (int)Math.Min(65536, to + 1 - offset)), request.RequestAborted);
});
var root = Directory.CreateTempSubdirectory();
using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(30));
try
{
    await server.StartAsync(deadline.Token);
    using var engine = new HttpRangeDownloader();
    engine.Connections.SetLimit(3);
    engine.Transfers.SetLimit(2);
    engine.Bandwidth.SetLimit(6 << 20);
    var baseUrl = server.Urls.Single();
    Task GetFile(string endpoint, string key, CancellationToken token) => engine.DownloadAsync(
        new Uri(baseUrl + "/" + endpoint), Path.Combine(root.FullName, endpoint + ".partial"),
        engine.OrdinaryPolicy, null, token, expectedBytes: files[key].Length, sha256: hashes[key]);
    var start = Stopwatch.GetTimestamp();
    var running = Task.WhenAll(GetFile("small", "small", deadline.Token), GetFile("tail", "tail", deadline.Token));
    while (engine.Transfers.Active != 2 || Volatile.Read(ref shards) < 2) await Task.Delay(5, deadline.Token);
    using var stop = new CancellationTokenSource();
    var queued = GetFile("withdrawn", "tail", stop.Token);
    await Task.Delay(30, deadline.Token);
    engine.Bandwidth.SetLimit(6 << 20);
    stop.Cancel();
    try { await queued; throw new InvalidDataException("Queued cancellation not honored"); }
    catch (OperationCanceledException) when (stop.IsCancellationRequested) { }
    int peak = 0;
    while (!running.IsCompleted)
    {
        peak = Math.Max(peak, engine.Connections.Active);
        if (peak > 3 || engine.Transfers.Active > 2) throw new InvalidDataException("Budget exceeded");
        await Task.Delay(5, deadline.Token);
    }
    await running;
    var elapsed = Stopwatch.GetElapsedTime(start);
    if (elapsed.TotalSeconds < 4.50 || engine.Transfers.Active != 0 || engine.Connections.Active != 0 ||
        probes != 2 || queuedCalls != 0 || peak != 3)
        throw new InvalidDataException("Combined admission, throttle or release failure");
    foreach (var pair in files)
    {
        var actual = File.ReadAllBytes(Path.Combine(root.FullName, pair.Key + ".partial"));
        if (!actual.AsSpan().SequenceEqual(pair.Value)) throw new InvalidDataException("Wrong file");
    }
    Console.WriteLine(FormattableString.Invariant(
        $"C# aggregate: bytes={files.Values.Sum(data => data.Length)} speed=6 MiB/s peak={peak} queued-cancel=1 elapsed={elapsed.TotalSeconds:F6}s probes={probes} parts={shards} released=yes"));
}
finally
{
    await server.StopAsync();
    root.Delete(recursive: true);
}
