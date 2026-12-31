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
        ["License.txt"]="d7d9db858500ac9073f4b5decef8e208454357226f535f65079ce4376047569f",
        [Model]="4383ac0c3c8e476de98ff979c2a3f069f8c4fb385e7860cf2d28da896cc477c7"
    };
    public static bool TranslationReady => Files.Keys.All(k=>File.Exists(Path.Combine(Models,k)));
    public static HttpClient DownloadClient() => new() { Timeout=TimeSpan.FromMinutes(30) };

    public static async Task DownloadTranslation(IProgress<string> status,CancellationToken ct)
    {
        Directory.CreateDirectory(Models);
        using var client=DownloadClient();
        foreach (var (name,hash) in Files) {
            string path=Path.Combine(Models,name);
            if (File.Exists(path)) {
                await using var existing=File.OpenRead(path);
                if (Convert.ToHexString(await SHA256.HashDataAsync(existing,ct)).Equals(hash,StringComparison.OrdinalIgnoreCase)) continue;
            }
            string url=$"https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF/resolve/265b2e615a7dc9b06c435dc878829ad99a512ba2/{name}?download=true";
            await Fetch(client,url,path,hash,null,false,status,ct);
        }
    }

    public static async Task Fetch(HttpClient client,string url,string path,string hash,long? bytes,bool gzip,
                                  IProgress<string> status,CancellationToken ct)
    {
        string name=Path.GetFileName(path), tmp=path+".part";
        try {
            status.Report("Đang tải "+name);
            using var timeout=CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeout.CancelAfter(TimeSpan.FromMinutes(30));
            await using var raw=await client.GetStreamAsync(url,timeout.Token);
            using var digest=IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            await using (var file=File.Create(tmp)) {
                var buffer=new byte[131072];
                int n;
                long reported=0;
                while ((n=await raw.ReadAsync(buffer,timeout.Token))>0) {
                    digest.AppendData(buffer,0,n);
                    await file.WriteAsync(buffer.AsMemory(0,n),ct);
                    if (file.Position-reported>2_000_000) {
                        reported=file.Position;
                        status.Report($"Đang tải {name} · {reported/1_000_000} MB");
                    }
                }
                if (bytes!=null && file.Position!=bytes || !Convert.ToHexString(digest.GetHashAndReset()).Equals(hash,StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("Sai mã kiểm tra SHA-256 của "+name);
            }
            if (gzip) {
                await using var compressed=File.OpenRead(tmp);
                await using var source=new GZipStream(compressed,CompressionMode.Decompress);
                await using var file=File.Create(tmp+".unpacked");
                await source.CopyToAsync(file,ct);
            }
            ct.ThrowIfCancellationRequested();
            File.Move(gzip ? tmp+".unpacked" : tmp,path,true);
        } finally { File.Delete(tmp); File.Delete(tmp+".unpacked"); }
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
            var language = SpeechCatalog.Current.Language(target).Name;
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
