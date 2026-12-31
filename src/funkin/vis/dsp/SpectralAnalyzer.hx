package funkin.vis.dsp;

import flixel.FlxG;
import flixel.math.FlxMath;
import funkin.vis._internal.html5.AnalyzerNode;
import funkin.vis.audioclip.frontends.LimeAudioClip;
import grig.audio.FFTVisualization;
import lime.media.AudioSource;

using grig.audio.lime.UInt8ArrayTools;

typedef Bar =
{
    var value:Float;
    var peak:Float;
}

typedef BarObject =
{
	var binLo:Int;
	var binHi:Int;
    var freqLo:Float;
    var freqHi:Float;
    var recentValues:RecentPeakFinder;
}

enum MathType
{
    Round;
    Floor;
    Ceil;
    Cast;
}

class SpectralAnalyzer
{
    public var minDb(default, set):Float = -70;
    public var maxDb(default, set):Float = -20;
    public var fftN(default, set):Int = 4096;
    public var minFreq:Float = 50;
    public var maxFreq:Float = 22000;
    // Awkwardly, we'll have to interfaces for now because there's too much platform specific stuff we need
    private var audioSource:AudioSource;
    private var audioClip:AudioClip;
	private var barCount:Int;
    private var maxDelta:Float;
    private var peakHold:Int;
    var fftN2:Int = 2048;
    #if web
    private var htmlAnalyzer:AnalyzerNode;
    private var bars:Array<BarObject> = [];
    #else
    private var fft:grig.audio.FFT;
	private var vis = new FFTVisualization();
    private var barHistories = new Array<RecentPeakFinder>();
    private var blackmanWindow = new Array<Float>();
    private var mixedBuffer:Array<Float> = [];
    #end

    static inline function clampInt(value:Int, min:Int, max:Int):Int
    {
        return value < min ? min : (value > max ? max : value);
    }

    private function freqToBin(freq:Float, mathType:MathType = Round):Int
    {
        var bin = freq * (fftN2 * 2) / audioClip.audioBuffer.sampleRate;
        return switch (mathType) {
            case Round: Math.round(bin);
            case Floor: Math.floor(bin);
            case Ceil: Math.ceil(bin);
            case Cast: Std.int(bin);
        }
    }

    function normalizedB(value:Float)
    {
        var maxValue = maxDb;
        var minValue = minDb;
        if (maxValue == minValue) {
            return 0.0;
        }

        return clamp((value - minValue) / (maxValue - minValue), 0, 1);
    }

    function calcBars(barCount:Int, peakHold:Int)
    {
        if (barCount < 1) barCount = 1;
        #if web
        bars = [];
        if (minFreq <= 0) minFreq = 1;
        if (maxFreq <= minFreq) maxFreq = minFreq * 2;

        var minLog = LogHelper.log10(minFreq);
        var maxLog = LogHelper.log10(maxFreq);
        var logStep = (maxLog - minLog) / barCount;

        for (i in 0...barCount)
        {
            var curFreq:Float = Math.pow(10, minLog + (logStep * i));

            var freqLo:Float = curFreq;
            var freqHi:Float = Math.pow(10, minLog + (logStep * (i + 1)));

            var binLo = freqToBin(freqLo, Floor);
            var binHi = freqToBin(freqHi);

            bars.push(
                {
                    binLo: binLo,
                    binHi: binHi,
                    freqLo: freqLo,
                    freqHi: freqHi,
                    recentValues: new RecentPeakFinder(peakHold)
                });
        }

        if (bars.length > 0 && bars[0].freqLo < minFreq)
        {
            bars[0].freqLo = minFreq;
            bars[0].binLo = freqToBin(minFreq, Floor);
        }

        if (bars.length > 0 && bars[bars.length - 1].freqHi > maxFreq)
        {
            bars[bars.length - 1].freqHi = maxFreq;
            bars[bars.length - 1].binHi = freqToBin(maxFreq, Floor);
        }

        var maxBin = fftN2;
        for (bar in bars)
        {
            bar.binLo = clampInt(bar.binLo, 0, maxBin);
            bar.binHi = clampInt(bar.binHi, 0, maxBin);
        }
        #else
        if (barCount > barHistories.length) {
            barHistories.resize(barCount);
        }
        for (i in 0...barCount) {
            if (barHistories[i] == null) barHistories[i] = new RecentPeakFinder(peakHold);
        }
        #end
    }

    function resizeBlackmanWindow(size:Int)
    {
        #if !web
        if (size <= 1 || blackmanWindow.length == size) return;
        blackmanWindow.resize(size);
        for (i in 0...size) {
            blackmanWindow[i] = calculateBlackmanWindow(i, size);
        }
        #end
    }

	public function new(audioSource:AudioSource, barCount:Int, maxDelta:Float = 0.01, peakHold:Int = 30)
	{
        this.audioSource = audioSource;
		this.audioClip = new LimeAudioClip(audioSource);
		this.barCount = barCount < 1 ? 1 : barCount;
        this.maxDelta = maxDelta;
        this.peakHold = peakHold;

        #if web
        htmlAnalyzer = new AnalyzerNode(audioClip);
        set_fftN(fftN);
        set_minDb(minDb);
        set_maxDb(maxDb);
        #else
        set_fftN(fftN);
        #end
	}

	public function getLevels(?levels:Array<Bar>):Array<Bar>
	{
        if(levels == null) levels = new Array<Bar>();
        #if web
        var amplitudes:Array<Float> = htmlAnalyzer.getFloatFrequencyData();
        var maxBin = amplitudes.length;

        for (i in 0...bars.length) {
            var bar = bars[i];
            var binLo = clampInt(bar.binLo, 0, maxBin);
            var binHi = clampInt(bar.binHi, 0, maxBin);

            var value:Float = minDb;
            for (j in (binLo + 1)...(binHi)) {
                value = Math.max(value, amplitudes[Std.int(j)]);
            }

            // this isn't for clamping, it's to get a value
            // between 0 and 1!
            value = normalizedB(value);

            var lastValue = bar.recentValues.lastValue;
            if (maxDelta > 0.0) {
                var delta = clamp(value - lastValue, -1 * maxDelta, maxDelta);
                value = lastValue + delta;
            }

            bar.recentValues.push(value);
            var recentPeak = bar.recentValues.peak;

            if(levels[i] != null)
            {
                levels[i].value = value;
                levels[i].peak = recentPeak;
            }
            else levels.push({value: value, peak: recentPeak});
        }

        return levels;
        #else
        var bitsPerSample = audioSource.buffer.bitsPerSample;
        var numOctets = Std.int(bitsPerSample / 8);
        if (bitsPerSample <= 0 || numOctets <= 0) {
            levels.resize(0);
            return levels;
        }
		var wantedLength = fftN * numOctets * audioSource.buffer.channels;
		var startFrame = audioClip.currentFrame;
        startFrame -= startFrame % numOctets;
		var segment = audioSource.buffer.data.subarray(startFrame, min(startFrame + wantedLength, audioSource.buffer.data.length));
		var signal = getSignal(segment, bitsPerSample);

		if (audioSource.buffer.channels > 1) {
			mixedBuffer.resize(Std.int(signal.length / audioSource.buffer.channels));
			for (i in 0...mixedBuffer.length) {
				mixedBuffer[i] = 0.0;
				for (c in 0...audioSource.buffer.channels) {
					mixedBuffer[i] += 0.7 * signal[i*audioSource.buffer.channels+c];
				}
                if (i < blackmanWindow.length) mixedBuffer[i] *= blackmanWindow[i];
			}
			signal = mixedBuffer;
		} else {
			for (i in 0...signal.length) {
				if (i < blackmanWindow.length) signal[i] *= blackmanWindow[i];
			}
		}

		var range = 16;
        var freqs = fft.calcFreq(signal);
		var bars = vis.makeLogGraph(freqs, barCount + 1, Math.floor(maxDb - minDb), range);

        if (bars.length - 1 > barHistories.length) {
            barHistories.resize(bars.length - 1);
        }


        levels.resize(bars.length-1);
        for (i in 0...bars.length-1) {

            if (barHistories[i] == null) barHistories[i] = new RecentPeakFinder(peakHold);
            var recentValues = barHistories[i];
            var value = bars[i] / range;

            // slew limiting
            var lastValue = recentValues.lastValue;
            if (maxDelta > 0.0) {
                var delta = clamp(value - lastValue, -1 * maxDelta, maxDelta);
                value = lastValue + delta;
            }
            recentValues.push(value);

            var recentPeak = recentValues.peak;

            if(levels[i] != null)
            {
                levels[i].value = value;
                levels[i].peak = recentPeak;
            }
            else levels[i] = {value: value, peak: recentPeak};
        }
        return levels;
        #end
	}

    // Prevents a memory leak by reusing array
    var _buffer:Array<Float> = [];
	function getSignal(data:lime.utils.UInt8Array, bitsPerSample:Int):Array<Float>
    {
        switch(bitsPerSample)
        {
            case 8:
                _buffer.resize(data.length);
                for (i in 0...data.length)
                    _buffer[i] = (data[i] - 128) / 128.0;

            case 16:
                _buffer.resize(Std.int(data.length / 2));
                for (i in 0..._buffer.length)
                    _buffer[i] = data.getInt16(i * 2) / 32767.0;

            case 24:
                _buffer.resize(Std.int(data.length / 3));
                for (i in 0..._buffer.length)
                    _buffer[i] = data.getInt24(i * 3) / 8388607.0;

            case 32:
                _buffer.resize(Std.int(data.length / 4));
                for (i in 0..._buffer.length)
                    _buffer[i] = data.getInt32(i * 4) / 2147483647.0;

            default:
                trace('Unknown integer audio format');
                _buffer.resize(0);
        }
        return _buffer.copy();
    }

    @:generic
    static inline function clamp<T:Float>(val:T, min:T, max:T):T
    {
        return val <= min ? min : val >= max ? max : val;
    }

    static function calculateBlackmanWindow(n:Int, fftN:Int)
    {
        if (fftN <= 1) return 0.0;
		return 0.42 - 0.50 * Math.cos(2 * Math.PI * n / (fftN - 1)) + 0.08 * Math.cos(4 * Math.PI * n / (fftN - 1));
    }

    @:generic
    static public inline function min<T:Float>(x:T, y:T):T
    {
        return x > y ? y : x;
    }

    function set_minDb(value:Float):Float
    {
        minDb = value;

        #if web
        if (htmlAnalyzer != null) htmlAnalyzer.minDecibels = value;
        #end

        return value;
    }

    function set_maxDb(value:Float):Float
    {
        maxDb = value;

        #if web
        if (htmlAnalyzer != null) htmlAnalyzer.maxDecibels = value;
        #end

        return value;
    }

    function set_fftN(value:Int):Int
    {
        if (value < 4) value = 4;
        var pow2 = FFT.nextPow2(value);
        if (pow2 < 4) pow2 = 4;
        fftN = pow2;
        fftN2 = Std.int(pow2 / 2);

        #if web
        if (htmlAnalyzer != null) htmlAnalyzer.fftSize = pow2;
        #else
        fft = new grig.audio.FFT(pow2);
        #end

        calcBars(barCount, peakHold);
        resizeBlackmanWindow(pow2);
        return pow2;
    }
}
