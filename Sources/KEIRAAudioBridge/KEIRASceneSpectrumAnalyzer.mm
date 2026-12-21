// SPDX-License-Identifier: MIT
#import "KEIRASceneSpectrumAnalyzer.h"
#import <Accelerate/Accelerate.h>

#include <algorithm>
#include <array>
#include <cmath>

namespace {

constexpr vDSP_Length kLog2Size = 11;
constexpr size_t kSize = 1 << kLog2Size;
constexpr float kInterval = 1.0f / 30;

// The low half of the scene spectrum resolves individual 48 kHz FFT bins.
// Pool progressively wider bands above 750 Hz. Keep the same frequencies
// when the output device changes sample rate and never read past Nyquist.
void measure(FFTSetup setup, const float* input, double sampleRate, float* bands) {
    std::array<float, kSize> samples;
    float mean;
    vDSP_meanv(input, 1, &mean, kSize);
    const float offset = -mean;
    vDSP_vsadd(input, 1, &offset, samples.data(), 1, kSize);
    std::array<float, kSize / 2> real, imaginary;
    DSPSplitComplex split{real.data(), imaginary.data()};
    vDSP_ctoz(reinterpret_cast<const DSPComplex*>(samples.data()), 2, &split, 1, kSize / 2);
    vDSP_fft_zrip(setup, &split, 1, kLog2Size, FFT_FORWARD);

    // Skip the packed DC and Nyquist pair. vDSP's real transform doubles
    // the positive frequencies, so a full-scale sine has magnitude kSize.
    int edge = 0;
    int bin = 1;
    for (int band = 0; band < 64; ++band) {
        edge += band < 32 ? 1 : (8 << ((band - 32) / 8));
        const int end = std::min(int(kSize / 2), 1 + int((edge + 0.5) * 48000 / sampleRate));
        float peakSquared = 0;
        while (bin < end) {
            peakSquared = std::max(peakSquared, real[bin] * real[bin] + imaginary[bin] * imaginary[bin]);
            ++bin;
        }
        bands[band] = std::sqrt(std::sqrt(peakSquared) / kSize);
    }
}

}  // namespace

@implementation KEIRASceneSpectrumAnalyzer {
    FFTSetup _setup;
    float _gain;
    std::array<float, 128> _levels;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _setup = vDSP_create_fftsetup(kLog2Size, kFFTRadix2);
        _levels.fill(0);
    }
    return self;
}

- (void)dealloc {
    if (_setup) vDSP_destroy_fftsetup(_setup);
}

- (BOOL)analyzeLeft:(const float*)left
              right:(const float*)right
             frames:(NSUInteger)frames
         sampleRate:(double)sampleRate
             values:(float*)values
              count:(NSUInteger)count {
    if (!_setup || !left || !right || !values || frames != kSize || count < 128 ||
        !(sampleRate >= 8000 && sampleRate <= 768000)) return NO;
    std::array<float, 128> bands;
    measure(_setup, left, sampleRate, bands.data());
    measure(_setup, right, sampleRate, bands.data() + 64);

    // A single peak follower preserves stereo balance. The measured rise
    // is about two gain units per second. Hold in silence and cap gain so
    // rounding noise cannot turn into a full-scale pulse after a long pause.
    const float peak = *std::max_element(bands.begin(), bands.end());
    if (peak > 1.0f / 256) {
        const float target = std::min(8.0f, 1.0f / peak);
        _gain = std::min(_gain + 2 * kInterval, target);
    }
    const float attack = 1 - std::exp(-kInterval / 0.012f);
    const float release = 1 - std::exp(-kInterval / 0.020f);
    for (size_t i = 0; i < bands.size(); ++i) {
        const float delta = std::min(1.0f, bands[i] * _gain) - _levels[i];
        _levels[i] += delta * (delta > 0 ? attack : release);
        values[i] = _levels[i];
    }
    return YES;
}

@end
