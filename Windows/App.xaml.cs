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
                var panel=new Overlay();
                panel.Render([new Turn(0,16000,"Micro","ja","おはようございます"){Translation="Chào buổi sáng"}]);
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
    public Overlay()
    {
        Title="Meeting Trans · Phụ đề"; Topmost=true; Width=720; Height=210; MinHeight=170; MinWidth=390;
        ShowActivated=false; Background=new SolidColorBrush(Color.FromRgb(28,32,56)); Foreground=Brushes.White;
        var root=new DockPanel();
        var tools=new StackPanel{Orientation=Orientation.Horizontal,Margin=new Thickness(12,8,12,4)};
        toggle.Click+=(_,_)=>{
            conversation=!conversation;
            toggle.Content=conversation ? "Phụ đề" : "Hội thoại";
            Height=conversation ? 460 : 210;
            Render(turns);
        };
        follow.Checked+=(_,_)=>Render(turns);
        scroll.ScrollChanged+=(_,e)=>{if(e.VerticalChange<0 && e.ExtentHeightChange==0) follow.IsChecked=false;};
        tools.Children.Add(follow); tools.Children.Add(toggle);
        DockPanel.SetDock(tools,Dock.Top);
        root.Children.Add(tools); scroll.Content=text; root.Children.Add(scroll); Content=root;
    }
    public void Render(List<Turn> rows)
    {
        turns=rows;
        if (!conversation && follow.IsChecked!=true) return;
        var visible=conversation ? rows : rows.TakeLast(1);
        text.Text=rows.Count==0 ? "Đang chờ lời thoại…" : string.Join("\n\n",visible.Select(t=>t.Text+(t.Translation==null ? "" : "\n"+t.Translation)));
        if (follow.IsChecked==true) scroll.ScrollToBottom();
    }
}

static class Checks
{
    public static void Run()
    {
        var dll=NativeLibrary.Load(Path.Combine(AppContext.BaseDirectory,"tinyasr.dll"));
        foreach(var name in new[]{"tinylid_detect","tinylid_load","tinylid_speech","tinyasr_load","tinyasr_session_new","tinyasr_session_push","tinyasr_session_finish"})
            NativeLibrary.GetExport(dll,name);
        NativeLibrary.Free(dll);
        if (MicrophoneFilter.ForTrack(false,true)!=null || MicrophoneFilter.ForTrack(true,false)!=null)
            throw new Exception("Unexpected filter on desktop or unfiltered mic.");
        var filter=MicrophoneFilter.ForTrack(true,true)!;
        var input=Enumerable.Range(0,32237).Select(i=>(float)(.03*Math.Sin(i*2*Math.PI*60/16000))).ToArray();
        var output=input.Chunk(1037).SelectMany(block=>filter.Process(block)).ToList();
        output.AddRange(filter.Finish());
        if (input.Length!=output.Count || output.Skip(16000).Average(x=>x*x)>=input.Skip(16000).Average(x=>x*x)*.55)
            throw new Exception("Mic noise attenuation or duration failed.");
        var converter=new Downmix(48000,2,true);
        var frames=Enumerable.Range(0,30).Sum(_=>converter.Convert(new byte[1024*8],1024*8).Length);
        if (frames!=10240) throw new Exception("Resampling drift");
    }
}
