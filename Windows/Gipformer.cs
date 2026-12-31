using System.Diagnostics;
using System.IO;
using System.Text;

namespace MeetingTrans;

// One worker per recording, shared by both inputs. Only the ordered speech
// thread submits work. A late result can never overwrite a published turn.
sealed class Gipformer : IDisposable
{
    readonly string weights;
    readonly bool installed;
    public Gipformer(string? directory=null)
    {
        weights=directory ?? LocalData.Models;
        installed=SpeechCatalog.Gip.All(f=>SpeechCatalog.Current.Present(weights,f));
    }
    Process? worker;
    Task<string?>? pending;
    long retryAfter;

    public Task<string?>? Start(float[] samples)
    {
        if (!installed || pending is { IsCompleted: false } || Environment.TickCount64 < retryAfter ||
            samples.Length is < 1600 or > 400000) return null;
        return pending = Task.Run(() => {
            try { return Request(samples); }
            catch (Exception) {
                Stop();
                retryAfter = Environment.TickCount64 + 30_000;
                return null;
            }
        });
    }

    string Request(float[] samples)
    {
        if (worker == null) {
            var folder = Path.Combine(AppContext.BaseDirectory, "Gipformer");
            var info = new ProcessStartInfo(Path.Combine(folder, "meeting-gipformer.exe")) {
                WorkingDirectory = folder, UseShellExecute = false, CreateNoWindow = true,
                RedirectStandardInput = true, RedirectStandardOutput = true
            };
            info.ArgumentList.Add(weights);
            info.Environment["ORT_DYLIB_PATH"] = Path.Combine(folder, "onnxruntime.dll");
            worker = Process.Start(info) ?? throw new IOException("Không mở được Gipformer.");
        }
        var process = worker;
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        using var deadline = timeout.Token.Register(() => Kill(process));
        using var input = new BinaryWriter(process.StandardInput.BaseStream, Encoding.UTF8, leaveOpen:true);
        using var output = new BinaryReader(process.StandardOutput.BaseStream, Encoding.UTF8, leaveOpen:true);
        input.Write(samples.Length);
        input.Write(System.Runtime.InteropServices.MemoryMarshal.AsBytes(samples.AsSpan()));
        input.Flush();
        int length = output.ReadInt32();
        if (length is < 0 or > 16384) throw new InvalidDataException();
        byte[] text = output.ReadBytes(length);
        if (text.Length != length) throw new EndOfStreamException();
        return Encoding.UTF8.GetString(text).Trim();
    }

    static void Kill(Process process)
    {
        try { if (!process.HasExited) process.Kill(); }
        catch (InvalidOperationException) {}
        catch (System.ComponentModel.Win32Exception) {}
    }

    void Stop()
    {
        if (worker == null) return;
        Kill(worker);
        worker.Dispose();
        worker = null;
    }
    public void Dispose()
    {
        if (pending is { IsCompleted: false } job)
            _ = job.ContinueWith(_ => Stop(), TaskScheduler.Default);
        else Stop();
    }
}
