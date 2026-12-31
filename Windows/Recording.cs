using System.Diagnostics;
using System.IO;
using System.Threading.Channels;
using NAudio.CoreAudioApi;
using NAudio.Wave;

namespace MeetingTrans;

record Turn(long Start,long End,string Source,string Language,string Text,bool Final=true)
{
    public string[]? Outputs {get;set;}
    public bool ShowOriginal => Translation==null || Outputs==null || Outputs.Contains(Language);
    public string DisplayText => ShowOriginal ? Text+(Translation==null ? "" : "\n"+Translation) : Translation!;
    public string? Target {get; set;}
    public string? Translation {get; set;}
    public string Time => TimeSpan.FromSeconds(Start/16000.0).ToString(@"hh\:mm\:ss");
    public string Caption => $"{Time}    {Source}    {Language.ToUpperInvariant()} → {(Outputs==null ? Target : string.Join(", ",Outputs))?.ToUpperInvariant() ?? "?"}" + (Final ? "" : "    ·    Tạm");
}

sealed class Recording(string folder,Speech speech,bool denoise,Action<Turn> result,Action<string> failed)
{
    public const string Mic="Micro", Desktop="Máy tính";
    internal readonly record struct Packet(string Source,long End,float[] Samples);
    readonly Channel<Packet> input = Channel.CreateBounded<Packet>(512);
    readonly List<WasapiCapture> devices = [];
    readonly object sync = new();
    readonly Dictionary<string,long> captureFrom = new();
    readonly Stopwatch clock = new();
    Task? worker;
    bool stopping,paused,fault;
    public TimeSpan Elapsed => clock.Elapsed;
    long Position => (long)(clock.Elapsed.TotalSeconds*16000);

    public void Start(bool microphone,bool desktop)
    {
        worker=Task.Run(Process);
        Connect(microphone,desktop);
        clock.Start();
    }
    int generation;
    void Connect(bool microphone,bool desktop)
    {
        if (microphone) Attach(new WasapiCapture(),Mic);
        if (desktop) Attach(new WasapiLoopbackCapture(),Desktop);

        foreach (var d in devices) d.StartRecording();
    }

    void Attach(WasapiCapture device,string name)
    {
        int epoch=generation;
        devices.Add(device);
        var format=device.WaveFormat;
        int channels=format.Channels, rate=format.SampleRate;
        bool floating = format.Encoding==WaveFormatEncoding.IeeeFloat && format.BitsPerSample==32;
        if (!floating && !(format.Encoding==WaveFormatEncoding.Pcm && format.BitsPerSample==16))
            throw new NotSupportedException($"Định dạng âm thanh chưa hỗ trợ: {format}");
        if (rate<16000) throw new NotSupportedException("Chọn thiết bị thu từ 16 kHz trở lên trong cài đặt Windows.");
        var converter = new Downmix(rate,channels,floating);
        device.DataAvailable += (_,e)=>{
            lock(sync) {
                if (epoch!=generation || stopping || paused || fault || e.BytesRecorded==0) return;
                long end=Position;
                long from=captureFrom.GetValueOrDefault(name);
                if (from==long.MaxValue) return;
                var samples=converter.Convert(e.Buffer,e.BytesRecorded);
                if (from>0 && end-samples.Length<from) {
                    if (end<=from) return;
                    samples=samples[^(int)(end-from)..];
                }
                if (!input.Writer.TryWrite(new(name,end,samples))) Fail("Máy xử lý không kịp. Đã dừng để tránh mất thêm âm thanh.");
            }
        };
        device.RecordingStopped += (_,e)=>{
            lock(sync) if (!stopping && epoch==generation) Fail(e.Exception?.Message ?? $"Đã mất nguồn {name}.");
        };
    }
    void Fail(string message)
    {
        lock(sync) {
            if (fault) return;
            fault=true;
            failed(message);
        }
    }
    public void SetDenoise(bool enabled)
    {
        lock(sync) if (!stopping && !input.Writer.TryWrite(new(enabled ? "filter:on" : "filter:off",Position,[])))
            Fail("Không thể đổi bộ lọc vì hàng đợi đã đầy.");
    }
    public void SetCapture(string source,bool enabled)
    {
        lock(sync) {
            if (stopping) return;
            captureFrom[source]=enabled ? Position : long.MaxValue;
            if (!enabled && !input.Writer.TryWrite(new("mute:"+source,Position,[])))
                Fail("Không thể tắt nguồn vì hàng đợi đã đầy.");
        }
    }
    public void ChangeLanguage(string source,string? language)
    {
        lock(sync) if (!stopping && !input.Writer.TryWrite(new("lang:"+source+":"+language,Position,[])))
            Fail("Không thể đổi ngôn ngữ vì hàng đợi đã đầy.");
    }
    public void Tick()
    {
        lock(sync) if (!stopping && !paused) input.Writer.TryWrite(new("idle",Position,[]));
    }
    void Disconnect()
    {
        lock(sync) generation++;
        foreach (var device in devices) {
            try {device.StopRecording();} catch(Exception ex){Fail(ex.Message);}
            finally {device.Dispose();}
        }
        devices.Clear();
    }
    public void Pause()
    {
        lock(sync) {
            paused=true;
            clock.Stop();
            if (!input.Writer.TryWrite(new("",Position,[]))) Fail("Hàng đợi âm thanh đã đầy.");
        }
        Disconnect();
    }
    public void Resume(bool microphone,bool desktop)
    {
        try { Connect(microphone,desktop); }
        catch { Disconnect(); throw; }
        lock(sync) { paused=false; clock.Start(); }
    }
    public async Task Stop()
    {
        lock(sync) { stopping=true; clock.Stop(); }
        Disconnect();
        input.Writer.TryComplete();
        if (worker!=null) await worker;
    }
    async Task Process()
    {
        Track? mic=null, pc=null;
        try {
            using var vietnamese = new Gipformer();
            var languages=new Dictionary<string,string?>();
            Track Open(string name) {
                var turns=new Utterances(speech,vietnamese,(a,b,l,t,final)=>result(new(a,b,name,l,t,final)),()=>languages.GetValueOrDefault(name));
                return new Track(folder,name,denoise,turns.Add,turns.Flush);
            }

            await foreach (var item in input.Reader.ReadAllAsync()) {
                if (item.Source is "filter:on" or "filter:off") {
                    denoise=item.Source=="filter:on";
                    mic?.SetDenoise(denoise);
                    continue;
                }
                if (item.Source.StartsWith("lang:",StringComparison.Ordinal)) {
                    var parts=item.Source.Split(':');
                    string source=parts[1];
                    if (languages.GetValueOrDefault(source)!=null) (source==Mic ? mic : pc)?.Flush();
                    languages[source]=parts[2].Length==0 ? null : parts[2];
                    continue;
                }
                if (item.Source.StartsWith("mute:",StringComparison.Ordinal)) {
                    (item.Source[5..]==Mic ? mic : pc)?.Flush();
                    continue;
                }
                if (item.Source=="idle") { if (pc!=null && item.End-pc.Position>16000) pc.Flush(); continue; }
                if (item.Source=="") { mic?.Flush(); pc?.Flush(); continue; }
                if (item.Source==Mic) (mic??=Open(Mic)).Push(item);
                else (pc??=Open(Desktop)).Push(item);
                // Loopback stops producing callbacks when playback goes quiet.
                if (item.Source==Mic && pc!=null && item.End-pc.Position>16000) pc.Flush();
            }
            mic?.Flush(); pc?.Flush();
        } catch(Exception ex) { Fail(ex.Message); }
        finally { try {mic?.Dispose();} finally {pc?.Dispose();} }
    }

    internal sealed class Track(string folder,string name,bool denoise,Action<long,float[]> recognize,Action flushRecognition) : IDisposable
    {
        MicrophoneFilter? filter=MicrophoneFilter.ForTrack(name==Mic,denoise);
        long decoded;
        readonly WaveFileWriter file=new(Path.Combine(folder,name+".wav"),new WaveFormat(16000,16,1));
        readonly byte[] zero=new byte[32000];
        long lastFlush;
        public long Position {get;private set;}
        public void SetDenoise(bool enabled)
        {
            if ((filter!=null)==enabled || name!=Mic) return;
            if (filter!=null && Position>decoded) Write(filter.Finish());
            filter=MicrophoneFilter.ForTrack(true,enabled);
        }
        public void Push(Packet item)
        {
            long gap=item.End-item.Samples.Length-Position;
            if (gap>2400) {
                Flush();
                while (gap>0) {
                    int frames=(int)Math.Min(16000,gap);
                    file.Write(zero,0,frames*2);
                    Position+=frames;
                    gap-=frames;
                }
                decoded=Position;
            }
            Write(filter?.Process(item.Samples) ?? item.Samples);
            if (Position-lastFlush>=32000) { file.Flush(); lastFlush=Position; }
            Position+=item.Samples.Length;
        }
        void Write(float[] pcm)
        {
            if (pcm.Length==0) return;
            file.WriteSamples(pcm,0,pcm.Length);
            recognize(decoded,pcm);
            decoded+=pcm.Length;
        }
        public void Flush() {
            if (filter!=null && Position>decoded) {
                Write(filter.Finish());
                filter=new();
            }
            flushRecognition(); file.Flush(); decoded=Position;
        }
        public void Dispose() => file.Dispose();
    }
}

sealed class Downmix(int rate,int channels,bool floating)
{
    // Carry fractional sample boundaries between WASAPI callbacks.
    int phase;
    double sum;
    public float[] Convert(byte[] bytes,int length)
    {
        int stride=floating ? 4 : 2;
        int frames=length/stride/channels;
        var output=new float[(int)((frames*16000L+phase)/rate)];
        int written=0;
        for (int i=0;i<frames;i++) {
            double value=0;
            for(int c=0;c<channels;c++) {
                int index=(i*channels+c)*stride;
                float x=floating ? BitConverter.ToSingle(bytes,index) : BitConverter.ToInt16(bytes,index)/32768f;
                if (float.IsFinite(x)) value+=x;
            }
            value/=channels;
            int used=Math.Min(rate-phase,16000);
            sum+=value*used;
            phase+=used;
            if (phase==rate) {
                output[written++]=(float)Math.Clamp(sum/rate,-1,1);
                phase=16000-used;
                sum=value*phase;
            }
        }
        return output;
    }
}
