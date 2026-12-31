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
    nint lid;
    static string Decode(byte[] value) => Encoding.UTF8.GetString(value).TrimEnd('\0');
    public Speech(string folder)
    {
        byte[] Read(string name) => File.ReadAllBytes(Path.Combine(folder,name));
        var detector = Read("tinylid.bin");
        var vad = Read("silero_vad.onnx");
        try {
            lid = tinylid_load(detector,(nuint)detector.Length);
            if (lid == 0 || tinylid_set_vad(lid,vad,(nuint)vad.Length) != 0)
                throw new InvalidDataException("Không mở được TinyLID hoặc Silero.");
            foreach (string language in new[]{"ja","en","vi"}) {
                var data = Read(language == "en" ? "en-es-it-pt.tzf" : language+".tzf");
                var error = new byte[512];
                var handle = tinyasr_load(data,(nuint)data.Length,vad,(nuint)vad.Length,error,512);
                if (handle == 0) throw new InvalidDataException(Decode(error));
                models.Add(language,handle);
            }
        } catch { Dispose(); throw; }
    }

    public bool Voiced(float[] samples) => tinylid_speech(lid,samples,(nuint)samples.Length,new float[samples.Length]) > 0;

    public (string Language,string Text)? Recognize(float[] samples,string? forced=null)
    {
        var output = new byte[32];
        if (forced==null && tinylid_detect(lid,samples,(nuint)samples.Length,"ja,en,vi",output,32,out _) != 1) return null;
        string language = forced ?? Decode(output);
        var error = new byte[512];
        var session = tinyasr_session_new(models[language],language,0,0,1,error,512);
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
                        if (text.Length > 0 && language != "ja" &&
                            !(word.TryGetProperty("join",out var join) && join.ValueKind == JsonValueKind.True)) text.Append(' ');
                        text.Append(word.GetProperty("text").GetString());
                    }
                }
            }
            Apply(tinyasr_session_push(session,samples,(nuint)samples.Length));
            Apply(tinyasr_session_finish(session));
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

sealed class Utterances(Speech engine, Action<long,long,string,string,bool> publish,Func<string?>? source=null)
{
    const int Step = 2560, Window = Step*4;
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
            } else if (active && (silence >= 7680 || examined >= 160000)) {
                Emit(examined,true);
            } else if (active && examined % (Step*15) == 0) Emit(examined,false);
        }
    }
    void Emit(int count,bool final)
    {
        var result = engine.Recognize(buffer.GetRange(0,count).ToArray(),source?.Invoke());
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
