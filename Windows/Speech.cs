using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

namespace MeetingTrans;

// Only the audio worker calls the native models. Sessions are scoped to one utterance.
sealed class Speech : IDisposable
{
    const string Lib = "tinyasr";
    [DllImport(Lib)] static extern nint tinylid_load(byte[] bytes, nuint length);
    [DllImport(Lib)] static extern int tinylid_set_vad(nint m, byte[] bytes, nuint length);
    [DllImport(Lib)] static extern long tinylid_speech(nint m, float[] audio, nuint n, [Out] float[] result);
    [DllImport(Lib)] static extern int tinylid_detect(nint m, float[] audio, nuint n, string languages, [Out] byte[] lang, nuint length, out float confidence);
    [DllImport(Lib)] static extern void tinylid_free(nint m);
    [DllImport(Lib)] static extern nint tinyasr_load(byte[] bytes, nuint length, byte[] vad, nuint vadLength, [Out] byte[] error, nuint capacity);
    [DllImport(Lib)] static extern void tinyasr_free(nint m);
    [DllImport(Lib)] static extern nint tinyasr_session_new(nint m, string lang, nint clock, uint beam, int lowCpu, [Out] byte[] error, nuint capacity);
    [DllImport(Lib)] static extern nint tinyasr_session_push(nint session, float[] audio, nuint n);
    [DllImport(Lib)] static extern nint tinyasr_session_finish(nint session);
    [DllImport(Lib)] static extern void tinyasr_session_free(nint session);

    readonly Dictionary<string,nint> models = new();
    readonly string[] active;
    readonly string folder;
    readonly byte[] vad;
    nint lid;
    static string Decode(byte[] value) => Encoding.UTF8.GetString(value).TrimEnd('\0');
    public Speech(string folder)
    {
        byte[] Read(string name) => File.ReadAllBytes(Path.Combine(folder,name));
        this.folder=folder;
        active=SpeechCatalog.Current.Active(folder);
        if (active.Length==0) throw new InvalidDataException("Hãy tải ngôn ngữ trước khi ghi.");
        var detector = Read("tinylid.bin");
        vad = Read("silero_vad.onnx");
        try {
            lid = tinylid_load(detector,(nuint)detector.Length);
            if (lid == 0 || tinylid_set_vad(lid,vad,(nuint)vad.Length) != 0)
                throw new InvalidDataException("Không mở được TinyLID hoặc Silero.");
        } catch { Dispose(); throw; }
    }

    nint Model(string language)
    {
        if (!active.Contains(language)) throw new InvalidDataException("Ngôn ngữ chưa bật.");
        var file=SpeechCatalog.Current.Language(language).File;
        if (models.TryGetValue(file,out var loaded)) return loaded;
        var data=File.ReadAllBytes(Path.Combine(folder,file));
        var error=new byte[512];
        var handle=tinyasr_load(data,(nuint)data.Length,vad,(nuint)vad.Length,error,512);
        if (handle==0) throw new InvalidDataException(Decode(error));
        return models[file]=handle;
    }

    public bool Voiced(float[] samples) => tinylid_speech(lid,samples,(nuint)samples.Length,new float[samples.Length]) > 0;

    public (string Language,string Text)? Recognize(float[] samples,string? forced,Gipformer? vietnamese)
    {
        var output = new byte[32];
        if (active.Length==1) forced??=active[0];
        if (forced==null && tinylid_detect(lid,samples,(nuint)samples.Length,string.Join(",",active),output,32,out _) != 1) return null;
        string language = forced ?? Decode(output);
        var preferred = language == "vi" ? vietnamese?.Start(samples) : null;
        var error = new byte[512];
        var session = tinyasr_session_new(Model(language),language,0,0,1,error,512);
        if (session == 0) throw new InvalidDataException(Decode(error));
        try {
            var text = new StringBuilder();
            void Apply(nint data) {
                if (data == 0) return;
                using var events = JsonDocument.Parse(Marshal.PtrToStringUTF8(data)!);
                foreach (var e in events.RootElement.EnumerateArray()) {
                    string? type = e.GetProperty("type").GetString();
                    if (type is not ("commit" or "replace")) continue;
                    if (type == "replace") text.Clear();
                    foreach (var word in e.GetProperty("words").EnumerateArray()) {
                        if (text.Length > 0 && language is not ("ja" or "zh" or "yue") &&
                            !(word.TryGetProperty("join",out var join) && join.ValueKind == JsonValueKind.True)) text.Append(' ');
                        text.Append(word.GetProperty("text").GetString());
                    }
                }
            }
            Apply(tinyasr_session_push(session,samples,(nuint)samples.Length));
            Apply(tinyasr_session_finish(session));
            if (preferred != null && preferred.Wait(900) && !string.IsNullOrWhiteSpace(preferred.Result))
                return (language,preferred.Result);
            return text.Length == 0 ? null : (language,text.ToString().Trim());
        } finally { tinyasr_session_free(session); }
    }
    public void Dispose()
    {
        foreach (var model in models.Values) tinyasr_free(model);
        models.Clear();
        if (lid != 0) tinylid_free(lid);
        lid = 0;
    }
}

sealed class Utterances(Speech engine, Gipformer vietnamese, Action<long,long,string,string,bool> publish,Func<string?> source)
{
    const int Step = 1280, Window = Step*6, Pause = 12800;
    readonly List<float> buffer = [];
    int examined, silence;
    bool active;
    long start;
    public void Add(long frame, float[] pcm)
    {
        if (buffer.Count > 0 && frame - (start + buffer.Count) > 4000) Flush();
        if (buffer.Count == 0) start = frame;
        buffer.AddRange(pcm);
        while (buffer.Count - examined >= Step) {
            examined += Step;
            int size = Math.Min(examined,Window);
            bool voice = size >= 5120 && engine.Voiced(buffer.GetRange(examined-size,size).ToArray());
            if (voice) active = true;
            silence = voice ? 0 : silence+Step;
            if (!active && examined > Window) {
                buffer.RemoveRange(0,Step);
                examined -= Step;
                start += Step;
            } else if (active && (ShouldEnd(buffer,examined,silence) || examined >= 240000)) {
                Emit(examined,true);
            } else if (active && examined % (Step*30) == 0) Emit(examined,false);
        }
    }
    // Match the Mac pause guard. Let the VAD catch a new syllable, but
    // bound the wait even when the background gets louder.
    internal static bool ShouldEnd(List<float> audio,int end,int quiet)
    {
        if (quiet < Pause) return false;
        if (quiet >= Pause+Window) return true;
        const int count=3*Step;
        float Energy(int offset) {
            float sum=0;
            for (int i=offset;i<offset+count;i++) sum+=audio[i]*audio[i];
            return sum;
        }
        return Energy(end-count)<=Math.Max(4*Energy(end-quiet),count*.004f*.004f);
    }
    void Emit(int count,bool final)
    {
        var result = engine.Recognize(buffer.GetRange(0,count).ToArray(),source(),final && active ? vietnamese : null);
        if (result is {} row) publish(start,start+count,row.Language,row.Text,final);
        else if (final) publish(start,start+count,"","",true);
        if (!final) return;
        buffer.RemoveRange(0,count);
        start += count;
        active = false;
        examined = silence = 0;
    }
    public void Flush()
    {
        if (buffer.Count >= 4000) Emit(buffer.Count,true);
        buffer.Clear();
        examined = silence = 0;
        active = false;
    }
}
