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
constexpr size_t kBands = 64;
constexpr size_t kGroup = 4;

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
    std::array<float, kBands / kGroup> _recent;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _setup = vDSP_create_fftsetup(kLog2Size, kFFTRadix2);
        _levels.fill(0);
        _recent.fill(0);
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

    // Rise proportionally once the signal has settled above unity gain.
    // Silence must not wind up the gain or erase an established reference.
    const float peak = *std::max_element(bands.begin(), bands.end());
    const bool active = peak > 1.0f / 256;
    if (active) {
        const float target = std::min(8.0f, 1.0f / peak);
        _gain = std::min(_gain + 1.35f * kInterval * std::max(1.0f, _gain), target);
    }
    const float attack = 1 - std::exp(-kInterval / 0.012f);
    const float release = 1 - std::exp(-kInterval / 0.020f);
    // Track recent energy at the coarsest SceneScript resolution. A new
    // accent in another frequency range can exceed 1 briefly even while
    // the global peak stays constant. Both ears use the same multiplier.
    const float rise = 1 - std::exp(-kInterval / 0.6f);
    const float fall = 1 - std::exp(-kInterval / 6.0f);
    for (size_t group = 0; group < _recent.size(); ++group) {
        const size_t first = group * kGroup;
        float local = 0;
        for (size_t i = first; i < first + kGroup; ++i)
            local = std::max({local, bands[i], bands[i + kBands]});
        float &history = _recent[group];
        const float ratio = local / std::max(0.001f, 1.25f * history);
        const float accent = std::min(5.0f, std::max(0.0f, ratio - 1));
        if (active) history += (local - history) * (local > history ? rise : fall);
        for (size_t i = first; i < first + kGroup; ++i) {
            const float pair = std::max(bands[i], bands[i + kBands]) * _gain;
            const float gain = _gain * (1 + accent * std::min(1.0f, std::max(0.0f, 2 * pair - 1)));
            for (size_t index : {i, i + kBands}) {
                const float delta = bands[index] * gain - _levels[index];
                _levels[index] += delta * (delta > 0 ? attack : release);
                values[index] = _levels[index];
            }
        }
    }
    return YES;
}

@end
