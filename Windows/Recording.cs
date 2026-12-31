using System.Diagnostics;
using System.IO;
using System.Threading.Channels;
using NAudio.CoreAudioApi;
using NAudio.Wave;

namespace MeetingTrans;

record Turn(long Start,long End,string Source,string Language,string Text,bool Final=true)
{
    public string? Target {get; set;}
    public string? Translation {get; set;}
    public string Time => TimeSpan.FromSeconds(Start/16000.0).ToString(@"hh\:mm\:ss");
    public string Caption => $"{Time}    {Source}    {Language.ToUpperInvariant()} → {Target?.ToUpperInvariant() ?? "?"}" + (Final ? "" : "    ·    Tạm");
}

sealed class Recording(string folder,Speech speech,bool denoise,Action<Turn> result,Action<string> failed)
{
    public const string Mic="Micro", Desktop="Máy tính";
    internal readonly record struct Packet(string Source,long End,float[] Samples);
    readonly Channel<Packet> input = Channel.CreateBounded<Packet>(512);
    readonly List<WasapiCapture> devices = [];
    readonly object sync = new();
    readonly Stopwatch clock = new();
    Task? worker;
    bool stopping,paused,fault;
    public TimeSpan Elapsed => clock.Elapsed;
    long Position => (long)(clock.Elapsed.TotalSeconds*16000);

    public void Start(bool microphone,bool desktop)
    {
        if (microphone) Attach(new WasapiCapture(),Mic);
        if (desktop) Attach(new WasapiLoopbackCapture(),Desktop);
        worker=Task.Run(()=>Process(microphone,desktop));
        clock.Start();
        foreach (var d in devices) d.StartRecording();
    }

    void Attach(WasapiCapture device,string name)
    {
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
                if (stopping || paused || fault || e.BytesRecorded==0) return;
                var samples=converter.Convert(e.Buffer,e.BytesRecorded);
                if (!input.Writer.TryWrite(new(name,Position,samples))) Fail("Máy xử lý không kịp. Đã dừng để tránh mất thêm âm thanh.");
            }
        };
        device.RecordingStopped += (_,e)=>{
            lock(sync) if (!stopping) Fail(e.Exception?.Message ?? $"Đã mất nguồn {name}.");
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
    public void Tick()
    {
        lock(sync) if (!stopping && !paused) input.Writer.TryWrite(new("idle",Position,[]));
    }
    public void Pause(bool value)
    {
        lock(sync) {
            paused=value;
            if (value) {
                clock.Stop();
                if (!input.Writer.TryWrite(new("",Position,[]))) Fail("Hàng đợi âm thanh đã đầy.");
            } else clock.Start();
        }
    }
    public async Task Stop()
    {
        lock(sync) { stopping=true; clock.Stop(); }
        foreach (var device in devices) {
            try {device.StopRecording();} catch(Exception ex){Fail(ex.Message);}
            finally {device.Dispose();}
        }
        input.Writer.TryComplete();
        if (worker!=null) await worker;
    }
    async Task Process(bool microphone,bool desktop)
    {
        try {
            Track Open(string name) {
                var turns=new Utterances(speech,(a,b,l,t,final)=>result(new(a,b,name,l,t,final)));
                return new Track(folder,name,denoise,turns.Add,turns.Flush);
            }
            using var mic=microphone ? Open(Mic) : null;
            using var pc=desktop ? Open(Desktop) : null;
            await foreach (var item in input.Reader.ReadAllAsync()) {
                if (item.Source=="idle") { if (pc!=null && item.End-pc.Position>16000) pc.Flush(); continue; }
                if (item.Source=="") { mic?.Flush(); pc?.Flush(); continue; }
                (item.Source==Mic ? mic : pc)!.Push(item);
                // Loopback stops producing callbacks when playback goes quiet.
                if (item.Source==Mic && pc!=null && item.End-pc.Position>16000) pc.Flush();
            }
            mic?.Flush(); pc?.Flush();
        } catch(Exception ex) { Fail(ex.Message); }
    }

    internal sealed class Track(string folder,string name,bool denoise,Action<long,float[]> recognize,Action flushRecognition) : IDisposable
    {
        MicrophoneFilter? filter=MicrophoneFilter.ForTrack(name==Mic,denoise);
        long decoded;
        readonly WaveFileWriter file=new(Path.Combine(folder,name+".wav"),new WaveFormat(16000,16,1));
        readonly byte[] zero=new byte[32000];
        long lastFlush;
        public long Position {get;private set;}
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
