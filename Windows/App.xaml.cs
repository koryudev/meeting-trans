using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Runtime.InteropServices;

namespace MeetingTrans;

public partial class App : Application
{
    Mutex? single;
    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        if (e.Args.Contains("--smoke")) {
            try {
                ShutdownMode=ShutdownMode.OnExplicitShutdown;
                var window=new MainWindow();
                window.Measure(new Size(1120,760)); window.Arrange(new Rect(0,0,1120,760));
                window.Setup.IsEnabled=false;
                for (int index=0;index<3;index++) {
                    window.Source.SelectedIndex=index;
                    if (window.DenoiseMicrophone!=(index!=2)) throw new Exception("Incorrect microphone filter during startup");
                }
                window.Source.SelectedIndex=1;
                window.Filter.IsChecked=false;
                if (window.DenoiseMicrophone) throw new Exception("Disabled microphone filter active");
                var panel=new Overlay();
                panel.Render([new Turn(0,16000,"Micro","ja","おはようございます"){Translation="Chào buổi sáng"}]);
                window.CheckOverlay();
                Checks.Run();
                Shutdown(0);
            } catch(Exception ex) { File.WriteAllText("smoke-failure.txt",ex.ToString()); Shutdown(1); }
            return;
        }
        single=new Mutex(true,"Local\\MeetingTrans.Windows",out bool first);
        if (!first) {MessageBox.Show("Meeting Trans đang chạy.");Shutdown();return;}
        new MainWindow().Show();
    }
}
sealed class Overlay : Window
{
    readonly TextBlock text = new() {TextWrapping=TextWrapping.Wrap,FontSize=21,Margin=new Thickness(16,6,16,14)};
    readonly ScrollViewer scroll=new() {VerticalScrollBarVisibility=ScrollBarVisibility.Auto};
    readonly Button toggle=new(){Content="Hội thoại",Padding=new Thickness(10,4,10,4)};
    readonly CheckBox follow=new(){Content="Tự cuộn",Foreground=Brushes.White,IsChecked=true};
    bool conversation;
    List<Turn> turns=[];
    public Overlay(FrameworkElement? pair=null)
    {
        Title="Meeting Trans · Phụ đề"; Topmost=true; Width=720; Height=210; MinHeight=170; MinWidth=390;
        ShowActivated=false; Background=new SolidColorBrush(Color.FromRgb(28,32,56)); Foreground=Brushes.White;
        var root=new DockPanel();
        var tools=new WrapPanel{Orientation=Orientation.Horizontal,Margin=new Thickness(12,8,12,4)};
        toggle.Click+=(_,_)=>{
            conversation=!conversation;
            toggle.Content=conversation ? "Phụ đề" : "Hội thoại";
            Height=conversation ? 460 : 210;
            Render(turns);
        };
        follow.Checked+=(_,_)=>Render(turns);
        scroll.ScrollChanged+=(_,e)=>{if(e.VerticalChange<0 && e.ExtentHeightChange==0) follow.IsChecked=false;};
        if (pair!=null) tools.Children.Add(pair);
        var back=new Button {Content="Mở chính",Padding=new Thickness(8,4,8,4)};
        back.Click+=(_,_)=>Close();
        tools.Children.Add(back);
        tools.Children.Add(follow); tools.Children.Add(toggle);
        DockPanel.SetDock(tools,Dock.Top);
        root.Children.Add(tools); scroll.Content=text; root.Children.Add(scroll); Content=root;
    }
    public void Render(List<Turn> rows)
    {
        turns=rows;
        if (!conversation && follow.IsChecked!=true) return;
        var visible=conversation ? rows : rows.TakeLast(1);
        text.Text=rows.Count==0 ? "Đang chờ lời thoại…" : string.Join("\n\n",visible.Select(t=>t.DisplayText));
        if (follow.IsChecked==true) scroll.ScrollToBottom();
    }
}

static class Checks
{
    public static void Run()
    {
        var en=new Turn(0,16000,"Micro","en","Hello"){Translation="Xin chào",Outputs=["vi"]};
        if(en.DisplayText!="Xin chào" || (en with {Outputs=["en","vi"]}).DisplayText!="Hello\nXin chào")
            throw new Exception("Single and bilingual captions");
        var dll=NativeLibrary.Load(Path.Combine(AppContext.BaseDirectory,"tinyasr.dll"));
        foreach(var name in new[]{"tinylid_detect","tinylid_load","tinylid_speech","tinyasr_load","tinyasr_session_new","tinyasr_session_push","tinyasr_session_finish"})
            NativeLibrary.GetExport(dll,name);
        NativeLibrary.Free(dll);
        var quiet = Enumerable.Repeat(0f, 20480).ToList();
        if (Utterances.ShouldEnd(quiet, 9600, 9600) || !Utterances.ShouldEnd(quiet, 12800, 12800))
            throw new Exception("Unexpected pause timing.");
        quiet[12600] = 0.5f;
        if (Utterances.ShouldEnd(quiet,12800,12800) || !Utterances.ShouldEnd(quiet,20480,20480))
            throw new Exception("Speech onset guard failed.");
        var manager=new LanguageWindow();
        manager.Measure(new Size(510,600)); manager.Arrange(new Rect(0,0,510,600));
        manager.Close();
        var testRoot=Environment.GetEnvironmentVariable("MEETING_TEST_MODELS")!;
        var catalog=SpeechCatalog.Current;
        if (catalog.Active(testRoot).Length!=0 || catalog.Languages.Length!=34)
            throw new Exception("Unexpected languages on clean install");
        foreach(string name in SpeechCatalog.Core.Append(catalog.Language("es").File))
            File.WriteAllText(Path.Combine(testRoot,name),"fixture");
        catalog.Select(testRoot,"en",false);
        catalog.Select(testRoot,"es",true);
        if (!catalog.Active(testRoot).SequenceEqual(new[]{"es"}) || catalog.Missing(testRoot,catalog.Language("it")).Length!=0)
            throw new Exception("Shared pack activated unselected languages");
        catalog.Select(testRoot,"it",true);
        catalog.Select(testRoot,"es",false);
        if (!catalog.Active(testRoot).SequenceEqual(new[]{"it"}))
            throw new Exception("Turning off Spanish removed the Italian pack");
        using (var model = new Gipformer(testRoot)) {
            var result = model.Start(new float[16000]);
            if (result == null || !result.Wait(10000) || result.Result != "")
                throw new Exception("Gipformer failed to initialize or returned text on silence.");
            var tone = Enumerable.Range(0,16000).Select(i=>(float)(.01*Math.Sin(i*.05))).ToArray();
            var decoded = model.Start(tone);
            if (decoded == null || !decoded.Wait(10000) || decoded.Result == null)
                throw new Exception("Gipformer ONNX inference failed.");
        }
        if (MicrophoneFilter.ForTrack(false,true)!=null || MicrophoneFilter.ForTrack(true,false)!=null)
            throw new Exception("Unexpected filter on desktop or unfiltered mic.");
        var filter=MicrophoneFilter.ForTrack(true,true)!;
        var input=Enumerable.Range(0,32237).Select(i=>(float)(.03*Math.Sin(i*2*Math.PI*60/16000))).ToArray();
        var output=input.Chunk(1037).SelectMany(block=>filter.Process(block)).ToList();
        output.AddRange(filter.Finish());
        if (input.Length!=output.Count || output.Skip(16000).Average(x=>x*x)>=input.Skip(16000).Average(x=>x*x)*.55)
            throw new Exception("Mic noise attenuation or duration failed.");
        var temp=Directory.CreateTempSubdirectory("MeetingTrans-Test");
        try {
            foreach (var (source,enabled) in new[]{(Recording.Mic,true),(Recording.Desktop,true),(Recording.Mic,false)}) {
                var received=new List<float>();
                using (var track=new Recording.Track(temp.FullName,source,enabled,(time,pcm)=>{
                    if(time!=received.Count) throw new Exception("ASR timeline drift");
                    received.AddRange(pcm);
                },()=>{})) {
                    foreach(var block in input.Chunk(1037)) track.Push(new(source,track.Position+block.Length,block));
                    track.Flush();
                }
                if (!received.SequenceEqual(source==Recording.Mic && enabled ? output : input.AsEnumerable()))
                    throw new Exception("Unexpected ASR signal on "+source);
                using var wav=new NAudio.Wave.WaveFileReader(Path.Combine(temp.FullName,source+".wav"));
                if (wav.Length!=2*input.Length) throw new Exception("WAV duration mismatch");
                using var reader=new BinaryReader(wav);
                foreach(float x in received)
                    if(Math.Abs(reader.ReadInt16()/32768f-x)>.0001f) throw new Exception("WAV differs from ASR signal");
            }
            var switched=new List<float>();
            using(var track=new Recording.Track(temp.FullName,Recording.Mic,true,(time,samples)=>{
                if (time!=switched.Count) throw new Exception("Time drift while switching filter");
                switched.AddRange(samples);
            },()=>{})) {
                track.Push(new(Recording.Mic,input.Length,input));
                track.SetDenoise(false);
                track.Push(new(Recording.Mic,input.Length*2,input));
                track.SetDenoise(true);
                track.Push(new(Recording.Mic,input.Length*3,input));
                track.Flush();
            }
            if (!switched.SequenceEqual(output.Concat(input).Concat(output)))
                throw new Exception("Switching noise filter lost samples");
        } finally { temp.Delete(true); }
        var converter=new Downmix(48000,2,true);
        var frames=Enumerable.Range(0,30).Sum(_=>converter.Convert(new byte[1024*8],1024*8).Length);
        if (frames!=10240) throw new Exception("Resampling drift");
    }
}
