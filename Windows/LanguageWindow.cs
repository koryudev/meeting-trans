using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace MeetingTrans;

sealed class LanguageWindow : Window
{
    readonly SpeechCatalog catalog=SpeechCatalog.Current;
    readonly StackPanel list=new();
    readonly TextBox search=new(){Padding=new Thickness(8),Margin=new Thickness(0,12,0,8)};
    readonly TextBlock state=new(){TextWrapping=TextWrapping.Wrap,VerticalAlignment=VerticalAlignment.Center};
    readonly Button done=new(){Content="Xong",MinWidth=80};
    CancellationTokenSource? download;
    public LanguageWindow()
    {
        Title="Tải ngôn ngữ"; Width=510; Height=600; MinWidth=440; MinHeight=360;
        WindowStartupLocation=WindowStartupLocation.CenterOwner;
        var body=new DockPanel { Margin=new Thickness(22) };
        var header=new StackPanel();
        header.Children.Add(new TextBlock {Text="Ngôn ngữ nhận giọng nói",FontSize=21,FontWeight=FontWeights.SemiBold});
        header.Children.Add(new TextBlock {Text="Chỉ tải khi bạn bấm Tải. Dung lượng đã gồm các tệp dùng chung còn thiếu. Auto chỉ dùng các tiếng đang bật.",TextWrapping=TextWrapping.Wrap,Margin=new Thickness(0,7,0,0)});
        header.Children.Add(new TextBlock {Text="Tìm theo tên hoặc mã ngôn ngữ",Margin=new Thickness(0,12,0,0)});
        header.Children.Add(search);
        DockPanel.SetDock(header,Dock.Top); body.Children.Add(header);
        var footer=new DockPanel {Margin=new Thickness(0,12,0,0)};
        DockPanel.SetDock(done,Dock.Right); footer.Children.Add(done); footer.Children.Add(state);
        DockPanel.SetDock(footer,Dock.Bottom); body.Children.Add(footer);
        body.Children.Add(new ScrollViewer {Content=list,VerticalScrollBarVisibility=ScrollBarVisibility.Auto});
        Content=body;
        search.TextChanged+=(_,_)=>Refresh();
        done.Click+=(_,_)=>{if(download!=null) download.Cancel(); else Close();};
        Closing+=(_,e)=>{if(download!=null){e.Cancel=true; download.Cancel();}};
        Refresh();
    }
    void Refresh()
    {
        var root=LocalData.Models;
        var active=catalog.Active(root);
        list.Children.Clear();
        foreach(var language in catalog.Languages) {
            if (!$"{language.Vi} {language.Name} {language.Code} {(language.Code=="vi" ? "Gipformer" : "")}"
                .Contains(search.Text.Trim(),StringComparison.CurrentCultureIgnoreCase)) continue;
            Add(language,active.Contains(language.Code));
            if(language.Code=="vi" && active.Contains("vi")) Add(null,SpeechCatalog.Gip.All(f=>catalog.Present(root,f)));
        }
        if(list.Children.Count==0) list.Children.Add(new TextBlock{Text="Không tìm thấy ngôn ngữ."});
    }
    void Add(SpeechLanguage? lang,bool active)
    {
        var row=new DockPanel{Margin=new Thickness(0,5,6,5)};
        var bytes=catalog.Missing(LocalData.Models,lang).Sum(f=>catalog.Files[f].Bytes);
        var action=new Button {Content=active ? (lang==null ? "Đã tải" : "✓ Đang bật") :
            bytes==0 ? "Bật" : $"↓ Tải {bytes/1e6:0.0} MB", MinWidth=124,IsEnabled=!active || lang!=null};
        if(active && lang!=null) action.ToolTip="Tắt tiếng này, giữ lại tệp trên máy";
        action.Click+=async (_,_)=>await Change(lang,active);
        DockPanel.SetDock(action,Dock.Right); row.Children.Add(action);
        var labels=new StackPanel{VerticalAlignment=VerticalAlignment.Center};
        labels.Children.Add(new TextBlock{Text=lang==null ? "Gipformer · bổ sung cho tiếng Việt" : $"{lang.Vi}  ·  {lang.Code.ToUpperInvariant()}"});
        labels.Children.Add(new TextBlock{Text=lang?.Name ?? "CC BY-NC 4.0 · Phi thương mại",FontSize=12,Foreground=Brushes.SlateGray});
        row.Children.Add(labels); list.Children.Add(row);
    }
    async Task Change(SpeechLanguage? lang,bool active)
    {
        if(download!=null) return;
        using var task=new CancellationTokenSource();
        download=task; done.Content="Hủy"; list.IsEnabled=search.IsEnabled=false;
        try {
            if(active && lang!=null) catalog.Select(LocalData.Models,lang.Code,false);
            else await catalog.Install(LocalData.Models,lang,new Progress<string>(s=>{if(download==task) state.Text=s;}),task.Token);
            state.Text=(active ? "Đã tắt · " : "Đã bật · ")+(lang?.Vi ?? "Gipformer");
        } catch(OperationCanceledException) {state.Text="Đã hủy tải.";}
        catch(Exception ex) {state.Text=ex.Message;}
        finally {
            download=null; done.Content="Xong"; list.IsEnabled=search.IsEnabled=true; Refresh();
        }
    }
}
