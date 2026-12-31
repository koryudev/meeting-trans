using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Net.Http;
using System.Net.Http.Json;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text.Json;

namespace MeetingTrans;

static class LocalData
{
    public static readonly string Root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"MeetingTrans");
    public static readonly string Models = Path.Combine(Root,"Models");
    public static readonly string Meetings = Path.Combine(Root,"Meetings");
    public const string Model = "HY-MT1.5-1.8B-Q4_K_M.gguf";
    static readonly Dictionary<string,string> Files = new() {
        ["tinylid.bin"]="fd4535843d26625a3267b5ca269e145007c62188da718672930bb409653e64bc",
        ["silero_vad.onnx"]="f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31",
        ["ja.tzf"]="a26b9d0a81371d26fd8bb53feff6488051496d9843da86a74f5838dc560b6da8",
        ["en-es-it-pt.tzf"]="93d31b5893148bc52012611ad0075fd84d1b51eee5b32bac8fca39fa1c8afdf3",
        ["vi.tzf"]="6c4f2ad58ad6444bae8c636c98d0ed6ef8305f266bac5769d948dcb366ade31f",
        ["zh.tzf"]="77e634e6b16298862169df056b9f279dc9d4fd13f982eccc4f690c86a35e1bdd",
        ["ko.tzf"]="e35c44fd5da9f41daed7a7a2f18ef5cf3c00946a828de698258a28dce367dc4b",
        ["License.txt"]="d7d9db858500ac9073f4b5decef8e208454357226f535f65079ce4376047569f",
        [Model]="4383ac0c3c8e476de98ff979c2a3f069f8c4fb385e7860cf2d28da896cc477c7"
    };
    public static bool Ready(bool translate) => Files.Keys.Where(k=>translate || k!=Model && k!="License.txt").All(k=>File.Exists(Path.Combine(Models,k)));
    public static async Task Prepare(bool translate,IProgress<string> status,CancellationToken ct)
    {
        Directory.CreateDirectory(Models);
        using var client = new HttpClient { Timeout = TimeSpan.FromMinutes(30) };
        foreach (var (name,hash) in Files) {
            bool zip = name != Model && name != "License.txt";
            if (!translate && !zip) continue;
            string path = Path.Combine(Models,name);
            status.Report("Kiểm tra " + name);
            if (File.Exists(path)) {
                await using var existing = File.OpenRead(path);
                if (Convert.ToHexString(await SHA256.HashDataAsync(existing,ct)).Equals(hash,StringComparison.OrdinalIgnoreCase)) continue;
            }
            var url = zip ? $"https://huggingface.co/TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models/{name}.gz"
                : $"https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF/resolve/265b2e615a7dc9b06c435dc878829ad99a512ba2/{name}?download=true";
            var tmp = path + ".part";
            try {
                status.Report("Đang tải " + name);
                using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
                timeout.CancelAfter(TimeSpan.FromMinutes(30));
                await using var raw = await client.GetStreamAsync(url,timeout.Token);
                await using Stream source = zip ? new GZipStream(raw,CompressionMode.Decompress) : raw;
                using var digest = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
                await using (var file = File.Create(tmp)) {
                    var buffer = new byte[131072];
                    int n;
                    long reported = 0;
                    while ((n = await source.ReadAsync(buffer,timeout.Token)) > 0) {
                        digest.AppendData(buffer,0,n);
                        await file.WriteAsync(buffer.AsMemory(0,n),ct);
                        if (file.Position-reported > 4_000_000) {
                            reported = file.Position;
                            status.Report($"Đang tải {name} · {reported/1_000_000} MB");
                        }
                    }
                }
                if (!Convert.ToHexString(digest.GetHashAndReset()).Equals(hash,StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("Sai mã kiểm tra SHA-256 của " + name);
                File.Move(tmp,path,true);
            } finally { File.Delete(tmp); }
        }
    }
}

sealed class Translator : IDisposable
{
    readonly HttpClient http = new(new HttpClientHandler { UseProxy=false, AllowAutoRedirect=false }) { Timeout=TimeSpan.FromSeconds(90) };
    readonly SemaphoreSlim gate = new(1);
    Process? server;
    string address="";
    bool ready;
    async Task Start(CancellationToken ct)
    {
        if (server is not {HasExited:false}) {
            server?.Dispose();
            ready=false;
            using var listener = new TcpListener(IPAddress.Loopback,0);
            listener.Start();
            int port = ((IPEndPoint)listener.LocalEndpoint).Port;
            listener.Stop();
            var token = Convert.ToHexString(RandomNumberGenerator.GetBytes(32));
            address = $"http://127.0.0.1:{port}";
            http.DefaultRequestHeaders.Authorization = new("Bearer",token);
            var info = new ProcessStartInfo(Path.Combine(AppContext.BaseDirectory,"runtime","llama-server.exe")) {
                UseShellExecute=false,CreateNoWindow=true,WorkingDirectory=Path.Combine(AppContext.BaseDirectory,"runtime")
            };
            foreach (var arg in new[]{"-m",Path.Combine(LocalData.Models,LocalData.Model),"--host","127.0.0.1","--port",port.ToString(),
                "--api-key",token,"--offline","--no-ui","--no-mmproj","--log-disable","-np","1","-c","4096","-t","4"})
                info.ArgumentList.Add(arg);
            server = Process.Start(info) ?? throw new IOException("Không mở được HY-MT.");
        }
        if (ready) return;
        for (int i=0;i<300;i++) {
            if (server.HasExited) throw new IOException("HY-MT đã dừng. Kiểm tra RAM và thư mục runtime.");
            try {
                using var health = await http.GetAsync(address+"/health",ct);
                if (health.IsSuccessStatusCode) { ready=true; return; }
            } catch (HttpRequestException) {}
            await Task.Delay(250,ct);
        }
        throw new TimeoutException("Nạp HY-MT quá lâu.");
    }
    public async Task<string> Translate(string text,string target,CancellationToken ct)
    {
        await gate.WaitAsync(ct);
        try {
            await Start(ct);
            var language = target switch {"en"=>"English","ja"=>"Japanese","vi"=>"Vietnamese","zh"=>"Chinese","ko"=>"Korean",_=>throw new ArgumentException("Thiếu ngôn ngữ đích")};
            var prompt = $"Translate the following segment into {language}, without additional explanation.\n\n{text}";
            var request = new { messages=new[]{new{role="user",content=prompt}},temperature=0.7,top_p=0.6,top_k=20,repeat_penalty=1.05,seed=42,max_tokens=1024 };
            if (server!.HasExited) throw new IOException("HY-MT đã dừng.");
            using var response = await http.PostAsJsonAsync(address+"/v1/chat/completions",request,ct);
            response.EnsureSuccessStatusCode();
            using var result = JsonDocument.Parse(await response.Content.ReadAsStringAsync(ct));
            var choice=result.RootElement.GetProperty("choices")[0];
            var output=choice.GetProperty("message").GetProperty("content").GetString()?.Trim();
            if (choice.GetProperty("finish_reason").GetString()!="stop" || string.IsNullOrEmpty(output))
                throw new InvalidDataException("Bản dịch chưa hoàn chỉnh.");
            return output;
        } finally { gate.Release(); }
    }
    public void Dispose()
    {
        http.Dispose();
        try { if (server is {HasExited:false}) server.Kill(true); } catch (InvalidOperationException) {}
        server?.Dispose();
    }
}
