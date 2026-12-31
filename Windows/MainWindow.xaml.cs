using System.ComponentModel;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;
using NAudio.Wave;
using NAudio.Wave.SampleProviders;

namespace MeetingTrans;

public partial class MainWindow : Window
{
    readonly DispatcherTimer timer=new() {Interval=TimeSpan.FromMilliseconds(400)};
    readonly Translator translator=new();
    readonly CancellationTokenSource lifetime=new();
    readonly List<Turn> turns=[];
    readonly List<Task> pending=[];
    readonly List<WaveFileReader> readers=[];
    WasapiOut? playback;
    Speech? speech;
    Recording? recording;
    Overlay? panel;
    string? folder;
    bool closeRequested,busy,paused,closing,saveFailed;
    int draftRevision;
    string? failure;
    static readonly JsonSerializerOptions json=new(){ IgnoreReadOnlyProperties=true };
    static Visibility ShowIf(bool yes)=>yes ? Visibility.Visible : Visibility.Collapsed;

    public MainWindow()
    {
        InitializeComponent();
        RebuildInputs(SpeechCatalog.Current.Active(LocalData.Models));
        foreach(var lang in SpeechCatalog.Current.Languages) {
            string code=lang.Code;
            if (code!="vi") Target.Items.Add(new ComboBoxItem{Content="Trả lời · "+code.ToUpperInvariant(),Tag=code,ToolTip=lang.Vi});
            var output=new CheckBox {ToolTip=lang.Vi,Margin=new Thickness(0,4,4,4),Content=code.ToUpperInvariant(),IsChecked=outputs.Contains(code)};
            output.Click+=(_,_)=>{
                if (output.IsChecked==true) outputs.Add(code);
                else if (outputs.Count>1) outputs.Remove(code);
                else output.IsChecked=true;
                UpdateTargets();
            };
            Outputs.Children.Add(output);
        }
        UpdateTargets();
        Directory.CreateDirectory(LocalData.Meetings);
        RefreshHistory();
        UpdatePrivacy();
        timer.Tick+=(_,_)=>{
            if (recording==null) return;
            Clock.Text=(paused ? "Ⅱ  " : "● REC  ")+recording.Elapsed.ToString(@"hh\:mm\:ss");
            recording.Tick();
        };
        Translate.IsChecked=LocalData.TranslationReady;
        Download.Visibility=ShowIf(Translate.IsChecked!=true);
        Status.Text=Inputs.Children.Count==1 ? "Chọn Tải ngôn ngữ để bắt đầu." : "Sẵn sàng";
    }
    void RebuildInputs(string[] active)
    {
        Inputs.Children.Clear(); DesktopInputs.Children.Clear();
        if (Spoken!=null && !active.Contains(Spoken)) Spoken=null;
        if (DesktopSpoken!=null && !active.Contains(DesktopSpoken)) DesktopSpoken=null;
        foreach(var source in new[]{Recording.Mic,Recording.Desktop}) {
            foreach(var code in active.Select(c=>c.ToUpperInvariant()).Prepend("Auto")) {
                var input=new RadioButton { Content=code, ToolTip=code=="Auto" ? "Các tiếng đang bật" : SpeechCatalog.Current.Language(code.ToLowerInvariant()).Vi, IsChecked=code==((source==Recording.Mic ? Spoken : DesktopSpoken)?.ToUpperInvariant() ?? "Auto"), GroupName=source };
                input.Checked+=(_,_)=>{
                    var choice=code=="Auto" ? null : code.ToLowerInvariant();
                    if (source==Recording.Mic) Spoken=choice;
                    else DesktopSpoken=choice;
                    recording?.ChangeLanguage(source,choice);
                    UpdateTargets();
                };
                (source==Recording.Mic ? Inputs : DesktopInputs).Children.Add(input);
            }
        }
    }
    void ManageLanguages(object sender,RoutedEventArgs e)
    {
        if (recording!=null || busy) return;
        new LanguageWindow { Owner=this }.ShowDialog();
        speech?.Dispose(); speech=null;
        var active=SpeechCatalog.Current.Active(LocalData.Models);
        RebuildInputs(active);
        UpdateTargets();
        Status.Text=active.Length==0 ? "Chọn Tải ngôn ngữ để bắt đầu." : $"Đã bật {active.Length} ngôn ngữ";
    }
    void RefreshHistory()
    {
        History.Items.Clear();
        foreach (string path in Directory.GetDirectories(LocalData.Meetings).OrderDescending()) {
            var name=Path.GetFileName(path);
            if (!DateTime.TryParseExact(name.Split('_')[0],"yyyyMMdd-HHmmss",null,System.Globalization.DateTimeStyles.None,out var date)) continue;
            History.Items.Add(new ListBoxItem{Tag=path,Content=date.ToString("dd/MM/yyyy   HH:mm:ss")});
        }
    }
    string? Spoken {get;set;}
    string? DesktopSpoken {get;set;}
    readonly List<string> outputs=["en","vi"];
    void UpdateTargets()
    {
        var mic=CaptureMic.IsChecked==true ? Spoken?.ToUpperInvariant() ?? "Auto" : "Tắt";
        var pc=CaptureDesktop.IsChecked==true ? DesktopSpoken?.ToUpperInvariant() ?? "Auto" : "Tắt";
        var label=Source.SelectedIndex switch { 0=>mic, 2=>pc, _=>pc+"/"+mic };
        Pair.Content=label+"  →  "+(outputs.Count<=3 ? string.Join(" + ",outputs).ToUpperInvariant() : $"{outputs.Count} tiếng")+"  ⌄";
        Pair.ToolTip=$"Âm thanh máy · {pc}     Micro · {mic}";
        MicSettings.Visibility=ShowIf(Source.SelectedIndex!=2);
        DesktopSettings.Visibility=ShowIf(Source.SelectedIndex!=0);
        CaptureMic.Visibility=CaptureDesktop.Visibility=ShowIf(recording!=null);
    }
    void CaptureChanged(object sender,RoutedEventArgs e)
    {
        var button=(CheckBox)sender;
        recording?.SetCapture(button==CaptureMic ? Recording.Mic : Recording.Desktop,button.IsChecked==true);
        UpdateTargets();
        if (recording!=null && !paused) Status.Text=Listening;
    }
    void OpenLanguages(object sender,RoutedEventArgs e) => Languages.IsOpen=true;
    void FilterChanged(object sender,RoutedEventArgs e)
    {
        recording?.SetDenoise(Filter.IsChecked==true);
        if (recording!=null && !paused) Status.Text=Listening;
    }
    string Listening {
        get {
            bool mic=Source.SelectedIndex!=2 && CaptureMic.IsChecked==true;
            bool desktop=Source.SelectedIndex!=0 && CaptureDesktop.IsChecked==true;
            if (!mic && !desktop) return "Đã tắt thu âm tất cả nguồn";
            return "Đang nghe · "+(mic && desktop ? "Máy tính + micro" : mic ? "Micro" : "Máy tính")
                +(mic && DenoiseMicrophone ? " · Khử nhiễu mic" : "");
        }
    }
    void OnSourceChange(object sender,SelectionChangedEventArgs e) {
        if (Filter!=null && Privacy!=null) { UpdatePrivacy(); UpdateTargets(); }
    }
    internal bool DenoiseMicrophone => Source.SelectedIndex is 0 or 1 && Filter.IsChecked==true;
    void UpdatePrivacy()
    {
        Filter.IsEnabled=Source.SelectedIndex!=2;
        Privacy.Text=Source.SelectedIndex==0 ? "Thu micro mặc định của Windows. Chỉ ghi khi đã được đồng ý."
            : "Ghi toàn bộ âm thanh đầu ra mặc định, kể cả thông báo và ứng dụng khác. Nên dùng tai nghe.";
    }
    void Lock(bool value)
    {
        busy=value;
        PairHost.IsEnabled=!value;
        if (!value && closeRequested) { closeRequested=false; Dispatcher.InvokeAsync(Close); }
        Setup.IsEnabled=New.IsEnabled=History.IsEnabled=!value && recording==null;
        StartStop.IsEnabled=Pause.IsEnabled=Sample.IsEnabled=Target.IsEnabled=!value;
    }
    bool CheckTranslation()
    {
        if (LocalData.TranslationReady) return true;
        Download.Visibility=Visibility.Visible;
        Status.Text="Bấm Tải HY-MT để dùng bản dịch ngoại tuyến.";
        return false;
    }
    async void DownloadModel(object sender,RoutedEventArgs e)
    {
        if (busy || recording!=null) return;
        Lock(true);
        try {
            await LocalData.DownloadTranslation(new Progress<string>(msg=>Status.Text=msg),lifetime.Token);
            Download.Visibility=Visibility.Collapsed;
            Translate.IsChecked=true;
            Status.Text="Đã sẵn sàng dịch ngoại tuyến";
        } catch(Exception ex) {Status.Text=ex.Message;}
        finally {Lock(false);}
    }
    async void Test(object sender,RoutedEventArgs e)
    {
        if (busy) return;
        Lock(true);
        try {
            if (!CheckTranslation()) return;
            Status.Text="Đang nạp HY-MT…";
            var text=await translator.Translate("Can we start the meeting?","vi",lifetime.Token);
            Status.Text="Can we start the meeting?  →  "+text;
        } catch(Exception ex) {Status.Text=ex.Message;}
        finally {Lock(false);}
    }
    async void Record(object sender,RoutedEventArgs e)
    {
        if (busy) return;
        if (recording!=null) {await Finish(); return;}
        if (SpeechCatalog.Current.Active(LocalData.Models).Length==0) {ManageLanguages(sender,e); return;}
        if (Translate.IsChecked==true && !CheckTranslation()) return;
        Lock(true);
        try {
            Status.Text="Đang nạp TinyASR…";
            speech??=await Task.Run(()=>new Speech(LocalData.Models));
            if (closing || closeRequested) return;
            Reset();
            folder=Path.Combine(LocalData.Meetings,$"{DateTime.Now:yyyyMMdd-HHmmss}_{Guid.NewGuid():N}");
            Directory.CreateDirectory(folder);
            Save();
            if (saveFailed) return;
            var current=folder;
            recording=new Recording(folder,speech,Filter.IsChecked==true,
                turn=>Dispatcher.InvokeAsync(()=>AddTurn(turn)),
                msg=>Dispatcher.InvokeAsync(async ()=>{
                    if (current!=folder) return;
                    failure=msg;
                    if (!busy && recording!=null) await Finish();
                }));
            recording.ChangeLanguage(Recording.Mic,Spoken);
            recording.ChangeLanguage(Recording.Desktop,DesktopSpoken);
            recording.Start(Source.SelectedIndex!=2,Source.SelectedIndex!=0);
            UpdateTargets();
            LiveExport.Visibility=Visibility.Visible;
            Setup.Visibility=Intro.Visibility=Visibility.Collapsed;
            Heading.Text="Cuộc họp đang diễn ra";
            Status.Text=Listening;
            StartStop.Content="■  Dừng và lưu";
            Compose.Visibility=ShowIf(Translate.IsChecked==true);
            Pause.Visibility=Visibility.Visible;
            timer.Start();
        } catch(Exception ex) {
            if (recording!=null) {
                try {await recording.Stop();} catch {}
                recording=null;
            }
            Status.Text="Không thể bắt đầu. "+ex.Message;
        } finally {Lock(false);}
    }
    void TogglePause(object sender,RoutedEventArgs e)
    {
        if (busy || recording==null) return;
        try {
            if (!paused) recording.Pause();
            else recording.Resume(Source.SelectedIndex!=2,Source.SelectedIndex!=0);
        } catch(Exception ex) {Status.Text=ex.Message;return;}
        paused=!paused;
        Setup.Visibility=ShowIf(paused);
        Setup.IsEnabled=paused;
        Translate.IsEnabled=false;
        Download.IsEnabled=false;
        Status.Text=paused ? "Chọn lại nguồn âm thanh rồi bấm Tiếp tục." : Listening;
        Pause.Content=paused ? "Tiếp tục" : "Tạm dừng";
        Heading.Text=paused ? "Đã tạm dừng" : "Cuộc họp đang diễn ra";
    }
    async Task Finish()
    {
        if (busy || recording==null) return;
        Lock(true);
        timer.Stop();
        LiveExport.Visibility=Visibility.Collapsed;
        Status.Text="Đang chốt lời thoại và lưu…";
        Target.Visibility=Composer.Visibility=Visibility.Collapsed;
        Compose.Visibility=Visibility.Collapsed;
        Draft.Clear();
        Reply.Clear();
        draftRevision++;
        try {
            await recording.Stop();
            await Dispatcher.Yield(DispatcherPriority.Background);
            turns.RemoveAll(t=>!t.Final);
            await Task.WhenAll(pending);
            Save();
        } catch(Exception ex) {failure=ex.Message;}
        recording=null;
        panel?.Close();
        RefreshHistory();
        Heading.Text="Lịch sử cuộc họp";
        Setup.Visibility=Controls.Visibility=Visibility.Collapsed;
        Replay.Visibility=Visibility.Visible;
        Clock.Text="";
        if (!saveFailed) Status.Text=failure ?? $"Đã lưu trên máy · {turns.Count} lượt nói";
        Draw();
        Lock(false);
    }
    void AddTurn(Turn row)
    {
        turns.RemoveAll(t=>!t.Final && t.Source==row.Source);
        if (row.Text.Length==0) { Draw(); return; }
        turns.Add(row);
        turns.Sort((a,b)=>a.Start.CompareTo(b.Start));
        row.Outputs=outputs.ToArray();
        row.Target=row.Outputs.FirstOrDefault(lang=>lang!=row.Language) ?? row.Language;
        Draw();
        if (!row.Final) return;
        Save();
        if (Translate.IsChecked==true && row.Target!=null && row.Target!=row.Language) Queue(row);
    }
    string? ReplyTarget(long before=long.MaxValue) =>
        (Target.SelectedItem as ComboBoxItem)?.Tag as string ??
        turns.LastOrDefault(t=>t.Final && t.Start<=before && t.Language!="vi")?.Language;
    void Queue(Turn row)
    {
        pending.RemoveAll(t=>t.IsCompleted);
        pending.Add(TranslateRow(row));
    }
    async Task TranslateRow(Turn row)
    {
        try {
            var translations=new List<string>();
            foreach(var language in (row.Outputs ?? [row.Target!]).Where(lang=>lang!=row.Language)) {
                var text=await translator.Translate(row.Text,language,lifetime.Token);
                translations.Add(row.Outputs?.Length>1 ? language.ToUpperInvariant()+"  "+text : text);
                row.Translation=string.Join("\n",translations);
                Save();
                Draw();
            }
        } catch(Exception ex) {Status.Text="Đã giữ nguyên văn. "+ex.Message;}
    }
    void Save()
    {
        if (folder==null) return;
        try {
            var path=Path.Combine(folder,"transcript.json");
            File.WriteAllText(path+".tmp",JsonSerializer.Serialize(turns.Where(t=>t.Final),json));
            File.Move(path+".tmp",path,true);
            saveFailed=false;
        } catch(Exception ex) {
            saveFailed=true;
            Status.Text="Chưa lưu được bản chép. "+ex.Message;
        }
    }
    void Draw()
    {
        Rows.Children.Clear();
        foreach(var t in turns) {
            var box=new StackPanel {Margin=new Thickness(8,10,6,12)};
            var header=new DockPanel();
            if (recording==null && folder!=null && File.Exists(Path.Combine(folder,t.Source+".wav"))) {
                var listen=new Button {Content="▷  Nghe lại",Padding=new Thickness(9,3,9,3)};
                listen.Click+=(_,_)=>Play(t);
                DockPanel.SetDock(listen,Dock.Right); header.Children.Add(listen);
            }
            if (recording!=null && t.Final && t.Target==null && Translate.IsChecked==true) {
                foreach(var lang in new[]{"ja","en"}) {
                    var choose=new Button {Content=lang=="ja" ? "Tiếng Nhật" : "Tiếng Anh",Padding=new Thickness(8,3,8,3)};
                    choose.Click+=(_,_)=>{if(busy || recording==null)return; t.Target=lang; Save(); Draw(); Queue(t);};
                    DockPanel.SetDock(choose,Dock.Right); header.Children.Add(choose);
                }
            }
            header.Children.Add(new TextBlock {Text=t.Caption,FontSize=12,Foreground=Brushes.SlateBlue,FontWeight=FontWeights.SemiBold});
            box.Children.Add(header);
            if (recording==null || t.ShowOriginal) box.Children.Add(new TextBlock {Text=t.Text,TextWrapping=TextWrapping.Wrap,FontSize=16,Foreground=Brushes.DarkSlateGray,Margin=new Thickness(0,5,0,4)});
            if (t.Translation!=null) box.Children.Add(new TextBlock {Text=t.Translation,TextWrapping=TextWrapping.Wrap,FontSize=20,FontWeight=FontWeights.SemiBold,Foreground=t.Language=="vi" ? Brushes.Teal : Foreground});
            Rows.Children.Add(box);
            Rows.Children.Add(new Separator{Background=Brushes.Lavender});
        }
        panel?.Render(turns);
        if (Follow.IsChecked==true && recording!=null) Feed.ScrollToBottom();
    }
    void ResumeScroll(object sender,RoutedEventArgs e) {Feed?.ScrollToBottom();}
    void Scrolled(object sender,ScrollChangedEventArgs e)
    {
        if (e.VerticalChange<0 && e.ExtentHeightChange==0 && Feed.ScrollableHeight-Feed.VerticalOffset>24)
            Follow.IsChecked=false;
    }
    void FloatClick(object sender,RoutedEventArgs e) => OpenOverlay();
    internal void OpenOverlay()
    {
        if (panel!=null) {panel.Activate(); return;}
        var host=(Panel)PairHost.Parent;
        int index=host.Children.IndexOf(PairHost);
        host.Children.Remove(PairHost);
        panel=new Overlay(PairHost);
        panel.Closed+=(_,_)=>{
            ((Panel)PairHost.Parent).Children.Remove(PairHost);
            host.Children.Insert(index,PairHost);
            panel=null;
            if (!closing) { Show(); Activate(); }
        };
        panel.Show();
        panel.Render(turns);
        Hide();
    }
    internal void CheckOverlay()
    {
        Show();
        RebuildInputs(["en","vi"]);
        Languages.IsOpen=true;
        ((RadioButton)Inputs.Children[1]).IsChecked=true;
        ((RadioButton)DesktopInputs.Children[2]).IsChecked=true;
        if (Spoken!="en" || DesktopSpoken!="vi" || !Languages.IsOpen || !Pair.Content.ToString()!.Contains("VI/EN") ||
            !Pair.Content.ToString()!.Contains("EN + VI") || Outputs.Children.Count!=SpeechCatalog.Current.Languages.Length)
            throw new Exception("Caption picker failed");
        Languages.IsOpen=false;
        OpenOverlay();
        if(IsVisible || panel?.IsVisible!=true) throw new Exception("Overlay did not hide main");
        panel.Close();
        if(!IsVisible || PairHost.Parent==null) throw new Exception("Main not restored");
        Hide();
    }
    void ComposeClick(object sender,RoutedEventArgs e)
    {
        Composer.Visibility=ShowIf(!Composer.IsVisible);
        Target.Visibility=Composer.Visibility;
        if (Composer.IsVisible) Draft.Focus();
    }
    void DraftChanged(object sender,TextChangedEventArgs e) {draftRevision++; Reply?.Clear();}
    void DraftKey(object sender,System.Windows.Input.KeyEventArgs e)
    {
        if (e.Key!=System.Windows.Input.Key.Enter) return;
        e.Handled=true;
        DraftClick(sender,e);
    }
    void TargetChanged(object sender,SelectionChangedEventArgs e) {draftRevision++; Reply?.Clear();}
    async void DraftClick(object sender,RoutedEventArgs e)
    {
        if (busy || recording==null || string.IsNullOrWhiteSpace(Draft.Text)) return;
        var target=ReplyTarget();
        if (target==null) {Status.Text="Chọn ngôn ngữ cho câu trả lời.";return;}
        int revision=++draftRevision;
        Reply.Text="Đang dịch…";
        try {
            var translation=await translator.Translate(Draft.Text,target,lifetime.Token);
            if (revision==draftRevision) Reply.Text=translation;
        } catch(Exception ex) {if(revision==draftRevision) Reply.Text=ex.Message;}
    }
    void Copy(object sender,RoutedEventArgs e)
    {
        try {if (!string.IsNullOrWhiteSpace(Reply.Text)) Clipboard.SetText(Reply.Text);}
        catch(Exception ex) {Status.Text=ex.Message;}
    }
    void Reset()
    {
        StopAudio();
        panel?.Close();
        turns.Clear(); pending.Clear(); folder=null; failure=null;
        Translate.IsEnabled=Download.IsEnabled=true; Filter.Visibility=Visibility.Visible;
        CaptureMic.IsChecked=CaptureDesktop.IsChecked=true;
        UpdateTargets();
        paused=false; saveFailed=false; Follow.IsChecked=true;
        StartStop.Content="▶   Bắt đầu"; Pause.Content="Tạm dừng";
        Pause.Visibility=Replay.Visibility=Visibility.Collapsed;
        Setup.Visibility=Controls.Visibility=Intro.Visibility=Visibility.Visible;
        Heading.Text="Cuộc họp mới"; Status.Text="Sẵn sàng";
        History.SelectedIndex=-1;
        Draw();
    }
    bool CanLeave()
    {
        if (saveFailed) Save();
        return !saveFailed;
    }
    void NewMeeting(object sender,RoutedEventArgs e) {if(CanLeave())Reset();}
    void OpenHistory(object sender,SelectionChangedEventArgs e)
    {
        if (busy || recording!=null || History.SelectedItem is not ListBoxItem selected || !CanLeave()) return;
        StopAudio(); panel?.Close();
        folder=(string)selected.Tag;
        turns.Clear();
        try {
            var loaded=JsonSerializer.Deserialize<List<Turn>>(File.ReadAllText(Path.Combine(folder,"transcript.json"))) ?? [];
            turns.AddRange(loaded.Where(t=>t.Source is Recording.Mic or Recording.Desktop));
            Status.Text=$"{turns.Count} lượt nói · Lưu trên máy";
        } catch(Exception ex) {Status.Text=ex.Message;}
        Heading.Text=selected.Content.ToString();
        Controls.Visibility=Setup.Visibility=Intro.Visibility=Visibility.Collapsed;
        Replay.Visibility=Visibility.Visible;
        Draw(); Feed.ScrollToTop();
    }
    void PlayAll(object sender,RoutedEventArgs e)=>Play(null);
    void Play(Turn? turn)
    {
        StopAudio();
        if (recording!=null || folder==null) return;
        try {
            var tracks=new List<ISampleProvider>();
            foreach (var source in new[]{Recording.Mic,Recording.Desktop}) {
                if (turn!=null && turn.Source!=source) continue;
                string path=Path.Combine(folder,source+".wav");
                if (!File.Exists(path)) continue;
                var reader=new WaveFileReader(path);
                readers.Add(reader);
                if (turn!=null) reader.Position=Math.Min(reader.Length,turn.Start*2);
                var samples=reader.ToSampleProvider();
                tracks.Add(turn==null ? samples : new OffsetSampleProvider(samples){TakeSamples=(int)(turn.End-turn.Start)});
            }
            if (tracks.Count==0) {Status.Text="Không có âm thanh.";return;}
            playback=new WasapiOut();
            playback.Init(new MixingSampleProvider(tracks).ToWaveProvider());
            playback.Play();
        } catch(Exception ex) { StopAudio(); Status.Text=ex.Message; }
    }
    void StopPlay(object sender,RoutedEventArgs e)=>StopAudio();
    void StopAudio()
    {
        playback?.Stop(); playback?.Dispose(); playback=null;
        foreach(var reader in readers) reader.Dispose();
        readers.Clear();
    }
    void Export(object sender,RoutedEventArgs e)
    {
        var dialog=new SaveFileDialog{Filter="Văn bản|*.txt",FileName="Meeting Trans.txt"};
        if (dialog.ShowDialog()!=true) return;
        try {File.WriteAllLines(dialog.FileName,turns.Where(t=>t.Final).Select(t=>$"{t.Caption}\n{t.Text}\n{t.Translation}\n"));}
        catch(Exception ex) {Status.Text=ex.Message;}
    }
    void Delete(object sender,RoutedEventArgs e)
    {
        if (folder==null || recording!=null || MessageBox.Show(this,"Xóa lời thoại và bản ghi của phiên này?","Xóa cuộc họp",MessageBoxButton.YesNo)!=MessageBoxResult.Yes) return;
        try {
            StopAudio();
            if (File.GetAttributes(folder).HasFlag(FileAttributes.ReparsePoint)) throw new IOException("Không xóa thư mục liên kết.");
            foreach(var file in new[]{"transcript.json","transcript.json.tmp","Micro.wav","Máy tính.wav"}) File.Delete(Path.Combine(folder,file));
            Directory.Delete(folder,false);
            Reset(); RefreshHistory();
        } catch(Exception ex){Status.Text=ex.Message;}
    }
    async void OnClosing(object? sender,CancelEventArgs e)
    {
        if (closing) return;
        e.Cancel=true;
        if (busy) {closeRequested=true; if (recording==null) lifetime.Cancel(); return;}
        if (recording!=null) {
            if (MessageBox.Show(this,"Dừng, lưu và thoát?","Meeting Trans",MessageBoxButton.YesNo)!=MessageBoxResult.Yes) return;
            await Finish();
        }
        if (!CanLeave()) return;
        closing=true;
        lifetime.Cancel(); StopAudio(); panel?.Close(); speech?.Dispose(); translator.Dispose();
        await Dispatcher.Yield();
        Close();
    }
}
