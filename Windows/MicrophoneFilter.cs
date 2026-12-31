using NAudio.Dsp;

namespace MeetingTrans;

// 16 kHz mono. 32 ms sine windows with 50% overlap, slow per-bin noise tracking.
// Only the live microphone track uses this before recording and recognition.
sealed class MicrophoneFilter
{
    public static MicrophoneFilter? ForTrack(bool microphone,bool enabled) => microphone && enabled ? new() : null;
    const int Size=512, Hop=Size/2;
    readonly float[] window=Enumerable.Range(0,Size).Select(i=>MathF.Sin(MathF.PI*(i+.5f)/Size)).ToArray();
    readonly float[] block=new float[Size], overlap=new float[Hop], noise=new float[Hop+1];
    readonly float[] gain=Enumerable.Repeat(1f,Hop+1).ToArray();
    readonly Complex[] bins=new Complex[Size];
    int pending, frames;
    float previous,high;
    bool primed;
    long remaining;
    public float[] Process(float[] pcm)
    {
        remaining+=pcm.Length;
        var result=Transform(pcm);
        if (!primed && result.Length>=Hop) { result=result[Hop..]; primed=true; }
        remaining-=result.Length;
        return result;
    }

    // Complete the last overlapping window, trimming both leading latency and trailing padding.
    public float[] Finish()
    {
        int count=checked((int)remaining);
        return Process(new float[Size])[..count];
    }

    float[] Transform(float[] pcm)
    {
        var output=new float[(pending+pcm.Length)/Hop*Hop];
        int offset=0;
        foreach (var x in pcm) {
            high=.964f*(high+x-previous);
            previous=x;
            block[Hop+pending++]=high;
            if (pending!=Hop) continue;
            for (int i=0;i<Size;i++) bins[i]=new Complex {X=block[i]*window[i]};
            FastFourierTransform.FFT(true,9,bins);
            for (int i=0;i<=Hop;i++) {
                float power=bins[i].X*bins[i].X+bins[i].Y*bins[i].Y;
                // Cap the initial estimate so a loud first word isn't learned as noise.
                if (frames==0) noise[i]=Math.Min(power,2e-7f);
                float speed=power<noise[i] ? .12f : power<noise[i]*3 ? .035f : .002f;
                noise[i]+=speed*(Math.Min(power,Math.Max(1e-8f,noise[i]*8))-noise[i]);
                float target=Math.Clamp(1-1.5f*noise[i]/(power+1e-14f),.22f,1f);
                gain[i]+=(target-gain[i])*(target>gain[i] ? .8f : .25f);
                bins[i].X*=gain[i]; bins[i].Y*=gain[i];
                if (i>0 && i<Hop) { bins[Size-i].X=bins[i].X; bins[Size-i].Y=-bins[i].Y; }
            }
            FastFourierTransform.FFT(false,9,bins);
            for (int i=0;i<Hop;i++) {
                output[offset++]=overlap[i]+bins[i].X*window[i];
                overlap[i]=bins[Hop+i].X*window[Hop+i];
                block[i]=block[i+Hop];
            }
            frames++; pending=0;
        }
        return output;
    }
}
