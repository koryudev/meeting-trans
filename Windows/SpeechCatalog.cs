using System.IO;
using System.Text.Json;

namespace MeetingTrans;

sealed record SpeechLanguage(string Code,string Name,string Vi,string File);
sealed record SpeechFile(long Bytes,string Sha256);
sealed record SpeechCatalog(string TinyURL,string GipURL,SpeechLanguage[] Languages,Dictionary<string,SpeechFile> Files)
{
    public static readonly SpeechCatalog Current = JsonSerializer.Deserialize<SpeechCatalog>(
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory,"SpeechCatalog.json")),
        new JsonSerializerOptions { PropertyNameCaseInsensitive=true })!;
    public static readonly string[] Core = ["tinylid.bin","silero_vad.onnx"];
    public static readonly string[] Gip = ["tokens.txt","encoder.onnx","decoder.onnx","joiner.onnx"];

    public SpeechLanguage Language(string code) => Languages.First(l=>l.Code==code);
    public bool Present(string root,string file) =>
        new FileInfo(Path.Combine(root,file)) is {Exists:true,Length:>0} info &&
        (!Gip.Contains(file) || info.Length==Files[file].Bytes);

    // Previous Windows versions stored five languages without a selection file.
    public string[] Active(string root)
    {
        if (!Core.All(f=>Present(root,f))) return [];
        var path=Path.Combine(root,"languages.txt");
        var selected=File.Exists(path) ? File.ReadAllLines(path) : new[]{"en","vi","ja","zh","ko"};
        return Languages.Where(l=>selected.Contains(l.Code) && Present(root,l.File)).Select(l=>l.Code).ToArray();
    }
    public void Select(string root,string code,bool enable)
    {
        Directory.CreateDirectory(root);
        var codes=Active(root).ToHashSet();
        if (enable) codes.Add(code); else codes.Remove(code);
        var path=Path.Combine(root,"languages.txt");
        File.WriteAllLines(path+".tmp",codes);
        File.Move(path+".tmp",path,true);
    }
    public string[] Missing(string root,SpeechLanguage? language) =>
        (language==null ? Gip.AsEnumerable() : Core.Append(language.File)).Where(f=>!Present(root,f)).ToArray();

    public async Task Install(string root,SpeechLanguage? language,IProgress<string> status,CancellationToken ct)
    {
        // Freeze the selection before writing shared packs, even if cancelled midway.
        if (language!=null) Select(root,language.Code,false);
        using var client=LocalData.DownloadClient();
        foreach (string name in Missing(root,language)) {
            string url=language==null ? GipURL+name : TinyURL+name+".gz";
            var file=Files[name];
            await LocalData.Fetch(client,url,Path.Combine(root,name),file.Sha256,file.Bytes,language!=null,status,ct);
        }
        ct.ThrowIfCancellationRequested();
        if (language!=null) Select(root,language.Code,true);
    }
}
