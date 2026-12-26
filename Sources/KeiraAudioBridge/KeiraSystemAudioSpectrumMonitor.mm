#import "KeiraSystemAudioSpectrumMonitor.h"
#import "KeiraSceneSpectrumAnalyzer.h"

#import <Accelerate/Accelerate.h>
#import <CoreAudio/AudioHardware.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <mutex>
#include <vector>

namespace {

constexpr vDSP_Length kFFTLog2 = 10;
constexpr size_t kFFTSize = 1u << kFFTLog2;
constexpr size_t kRingCapacity = 48000;
constexpr double kSpectrumInterval = 1.0 / 60.0;

template <typename Value>
Value clampValue(Value value, Value minimum, Value maximum) {
    return std::max(minimum, std::min(maximum, value));
}

double monotonicSeconds() {
    using Clock = std::chrono::steady_clock;
    return std::chrono::duration<double>(Clock::now().time_since_epoch()).count();
}

AudioObjectPropertyAddress propertyAddress(AudioObjectPropertySelector selector) {
    return AudioObjectPropertyAddress{
        selector,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain,
    };
}

float wallpaperEngineLevel(float magnitudeSquared, int band) {
    float logarithmic = 0.0f;
    if (magnitudeSquared > 0.0f) {
        logarithmic = 0.35f * std::log10(magnitudeSquared);
    }
    const float shaped = logarithmic *
        (float)(2.0 - std::exp((1.0 - band / 63.0) - 0.5));
    return clampValue(shaped, 0.0f, 1.0f);
}

void computeBands(const std::array<float, kFFTSize>& input,
                  const std::array<float, kFFTSize>& window,
                  FFTSetup setup,
                  float* output) {
    std::array<float, kFFTSize> samples = input;
    float mean = 0.0f;
    vDSP_meanv(samples.data(), 1, &mean, kFFTSize);
    const float negativeMean = -mean;
    vDSP_vsadd(samples.data(), 1, &negativeMean, samples.data(), 1, kFFTSize);
    vDSP_vmul(samples.data(), 1, window.data(), 1, samples.data(), 1, kFFTSize);

    std::array<float, kFFTSize / 2> real{};
    std::array<float, kFFTSize / 2> imaginary{};
    DSPSplitComplex split{real.data(), imaginary.data()};
    vDSP_ctoz(reinterpret_cast<const DSPComplex*>(samples.data()),
              2,
              &split,
              1,
              kFFTSize / 2);
    vDSP_fft_zrip(setup, &split, 1, kFFTLog2, FFT_FORWARD);

    for (int band = 0; band < 64; ++band) {
        const int firstBin = band * 2 + 1;
        const int secondBin = firstBin + 1;
        float magnitudeSquared = 0.0f;
        for (int bin : {firstBin, secondBin}) {
            if (bin >= (int)kFFTSize / 2) continue;
            const float r = split.realp[bin];
            const float i = split.imagp[bin];
            magnitudeSquared = std::max(magnitudeSquared, r * r + i * i);
        }
        output[band] = wallpaperEngineLevel(magnitudeSquared, band);
    }
}

}  // namespace

@interface KeiraSystemAudioSpectrumMonitor ()
- (void)handleAudioBufferList:(const AudioBufferList*)audioList;
- (BOOL)startCapture;
- (void)stopCapture;
@end

static OSStatus KeiraSystemAudioIOProc(AudioObjectID,
                                      const AudioTimeStamp*,
                                      const AudioBufferList* inputData,
                                      const AudioTimeStamp*,
                                      AudioBufferList*,
                                      const AudioTimeStamp*,
                                      void* clientData) {
    if (clientData && inputData) {
        KeiraSystemAudioSpectrumMonitor* monitor =
            (__bridge KeiraSystemAudioSpectrumMonitor*)clientData;
        [monitor handleAudioBufferList:inputData];
    }
    return noErr;
}

@implementation KeiraSystemAudioSpectrumMonitor {
    std::mutex _mutex;
    std::vector<float> _leftRing;
    std::vector<float> _rightRing;
    size_t _writeIndex;
    size_t _sampleCount;
    double _lastSampleTime;
    double _lastSpectrumTime;
    std::array<float, 128> _latestSpectrum;
    std::mutex _sceneMutex;
    KeiraSceneSpectrumAnalyzer* _sceneAnalyzer;
    std::array<float, 128> _sceneSpectrum;
    double _lastSceneTime;
    std::array<float, kFFTSize> _window;
    FFTSetup _fftSetup;
    AudioStreamBasicDescription _tapFormat;
    AudioObjectID _tapID;
    AudioObjectID _aggregateID;
    AudioDeviceIOProcID _ioProcID;
    NSUInteger _consumerCount;
    BOOL _active;
    NSString* _lastErrorStorage;
}

+ (instancetype)sharedMonitor {
    static KeiraSystemAudioSpectrumMonitor* monitor;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        monitor = [[KeiraSystemAudioSpectrumMonitor alloc] init];
    });
    return monitor;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _leftRing.assign(kRingCapacity, 0.0f);
        _rightRing.assign(kRingCapacity, 0.0f);
        _writeIndex = 0;
        _sampleCount = 0;
        _lastSampleTime = -1000.0;
        _lastSpectrumTime = -1000.0;
        _latestSpectrum.fill(0.0f);
        _fftSetup = vDSP_create_fftsetup(kFFTLog2, kFFTRadix2);
        vDSP_hann_window(_window.data(), kFFTSize, vDSP_HANN_NORM);
        _tapID = kAudioObjectUnknown;
        _aggregateID = kAudioObjectUnknown;
        _ioProcID = nullptr;
        _consumerCount = 0;
        _active = NO;
    }
    return self;
}

- (void)dealloc {
    [self stopCapture];
    if (_fftSetup) vDSP_destroy_fftsetup(_fftSetup);
}

- (NSString*)lastError {
    std::lock_guard<std::mutex> lock(_mutex);
    return [_lastErrorStorage copy];
}

- (BOOL)beginConsuming {
    {
        std::lock_guard<std::mutex> lock(_mutex);
        ++_consumerCount;
        if (_active) return YES;
    }
    return [self startCapture];
}

- (void)endConsuming {
    BOOL shouldStop = NO;
    {
        std::lock_guard<std::mutex> lock(_mutex);
        if (_consumerCount > 0) --_consumerCount;
        shouldStop = _consumerCount == 0;
    }
    if (shouldStop) [self stopCapture];
}

- (void)setFailure:(NSString*)message status:(OSStatus)status {
    NSString* detail = status == noErr
        ? message
        : [NSString stringWithFormat:@"%@ (Core Audio status %d)", message, (int)status];
    {
        std::lock_guard<std::mutex> lock(_mutex);
        _lastErrorStorage = [detail copy];
    }
    [[NSUserDefaults standardUserDefaults]
        setBool:NO
         forKey:@"systemAudioCaptureAuthorizedHint"];
    NSLog(@"Keira system audio spectrum unavailable: %@. Allow Screen & System Audio Recording in System Settings, then restart the wallpaper.", detail);
}

- (BOOL)startCapture {
    if (@available(macOS 14.2, *)) {
        CATapDescription* description =
            [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:@[]];
        description.name = @"Keira Web Wallpaper System Audio";
        description.privateTap = YES;
        description.muteBehavior = CATapUnmuted;
        description.UUID = [NSUUID UUID];

        AudioObjectID tapID = kAudioObjectUnknown;
        OSStatus status = AudioHardwareCreateProcessTap(description, &tapID);
        if (status != noErr || tapID == kAudioObjectUnknown) {
            [self setFailure:@"Could not create the system-audio process tap" status:status];
            return NO;
        }

        CFStringRef tapUID = nullptr;
        auto address = propertyAddress(kAudioTapPropertyUID);
        UInt32 propertySize = sizeof(tapUID);
        status = AudioObjectGetPropertyData(
            tapID, &address, 0, nullptr, &propertySize, &tapUID);
        if (status != noErr || !tapUID) {
            AudioHardwareDestroyProcessTap(tapID);
            [self setFailure:@"Could not read the system-audio tap identifier" status:status];
            return NO;
        }

        AudioStreamBasicDescription format{};
        address = propertyAddress(kAudioTapPropertyFormat);
        propertySize = sizeof(format);
        status = AudioObjectGetPropertyData(
            tapID, &address, 0, nullptr, &propertySize, &format);
        if (status != noErr) {
            CFRelease(tapUID);
            AudioHardwareDestroyProcessTap(tapID);
            [self setFailure:@"Could not read the system-audio tap format" status:status];
            return NO;
        }

        NSString* aggregateUID = [NSString stringWithFormat:
            @"com.keiraengine.keira.system-audio.%@", description.UUID.UUIDString];
        NSDictionary* aggregateDescription = @{
            @(kAudioAggregateDeviceNameKey): @"Keira System Audio",
            @(kAudioAggregateDeviceUIDKey): aggregateUID,
            @(kAudioAggregateDeviceIsPrivateKey): @YES,
            @(kAudioAggregateDeviceTapListKey): @[@{
                @(kAudioSubTapUIDKey): (__bridge NSString*)tapUID,
            }],
        };

        AudioObjectID aggregateID = kAudioObjectUnknown;
        status = AudioHardwareCreateAggregateDevice(
            (__bridge CFDictionaryRef)aggregateDescription, &aggregateID);
        CFRelease(tapUID);
        if (status != noErr || aggregateID == kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID);
            [self setFailure:@"Could not create the private system-audio device" status:status];
            return NO;
        }

        AudioDeviceIOProcID ioProcID = nullptr;
        status = AudioDeviceCreateIOProcID(
            aggregateID, KeiraSystemAudioIOProc, (__bridge void*)self, &ioProcID);
        if (status != noErr || !ioProcID) {
            AudioHardwareDestroyAggregateDevice(aggregateID);
            AudioHardwareDestroyProcessTap(tapID);
            [self setFailure:@"Could not create the system-audio callback" status:status];
            return NO;
        }

        status = AudioDeviceStart(aggregateID, ioProcID);
        if (status != noErr) {
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID);
            AudioHardwareDestroyAggregateDevice(aggregateID);
            AudioHardwareDestroyProcessTap(tapID);
            [self setFailure:@"Could not start system-audio capture" status:status];
            return NO;
        }

        {
            std::lock_guard<std::mutex> lock(_mutex);
            _tapFormat = format;
            _tapID = tapID;
            _aggregateID = aggregateID;
            _ioProcID = ioProcID;
            _active = YES;
            _lastErrorStorage = nil;
        }
        [[NSUserDefaults standardUserDefaults]
            setBool:YES
             forKey:@"systemAudioCaptureAuthorizedHint"];
        return YES;
    }

    [self setFailure:@"System-audio capture requires macOS 14.2 or later" status:noErr];
    return NO;
}

- (void)stopCapture {
    AudioObjectID tapID = kAudioObjectUnknown;
    AudioObjectID aggregateID = kAudioObjectUnknown;
    AudioDeviceIOProcID ioProcID = nullptr;
    {
        std::lock_guard<std::mutex> sceneLock(_sceneMutex);
        _sceneAnalyzer = nil;
        std::lock_guard<std::mutex> lock(_mutex);
        tapID = _tapID;
        aggregateID = _aggregateID;
        ioProcID = _ioProcID;
        _tapID = kAudioObjectUnknown;
        _aggregateID = kAudioObjectUnknown;
        _ioProcID = nullptr;
        _active = NO;
        _sampleCount = 0;
        _writeIndex = 0;
        _latestSpectrum.fill(0.0f);
    }
    if (aggregateID != kAudioObjectUnknown && ioProcID) {
        AudioDeviceStop(aggregateID, ioProcID);
        AudioDeviceDestroyIOProcID(aggregateID, ioProcID);
    }
    if (aggregateID != kAudioObjectUnknown) {
        AudioHardwareDestroyAggregateDevice(aggregateID);
    }
    if (tapID != kAudioObjectUnknown) {
        if (@available(macOS 14.2, *)) {
            AudioHardwareDestroyProcessTap(tapID);
        }
    }
}

- (void)handleAudioBufferList:(const AudioBufferList*)audioList {
    if (!audioList || audioList->mNumberBuffers == 0) return;
    std::unique_lock<std::mutex> lock(_mutex, std::try_to_lock);
    if (!lock.owns_lock() || !_active || _tapFormat.mFormatID != kAudioFormatLinearPCM) {
        return;
    }

    const UInt32 bits = _tapFormat.mBitsPerChannel ?: 32;
    const UInt32 bytesPerSample = std::max<UInt32>(1, bits / 8);
    const bool isFloat = (_tapFormat.mFormatFlags & kAudioFormatFlagIsFloat) != 0;
    const bool isSigned = (_tapFormat.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0;
    const bool nonInterleaved =
        (_tapFormat.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0;

    auto readSample = [&](const void* data, size_t index) -> float {
        if (!data) return 0.0f;
        if (isFloat && bits == 32) {
            return clampValue(reinterpret_cast<const float*>(data)[index], -1.0f, 1.0f);
        }
        if (isFloat && bits == 64) {
            return clampValue((float)reinterpret_cast<const double*>(data)[index], -1.0f, 1.0f);
        }
        if (isSigned && bits == 16) {
            return (float)reinterpret_cast<const int16_t*>(data)[index] / 32768.0f;
        }
        if (isSigned && bits == 32) {
            return (float)((double)reinterpret_cast<const int32_t*>(data)[index] / 2147483648.0);
        }
        if (!isSigned && bits == 8) {
            return ((float)reinterpret_cast<const uint8_t*>(data)[index] - 128.0f) / 128.0f;
        }
        return 0.0f;
    };

    auto append = [&](float left, float right) {
        _leftRing[_writeIndex] = clampValue(left, -1.0f, 1.0f);
        _rightRing[_writeIndex] = clampValue(right, -1.0f, 1.0f);
        _writeIndex = (_writeIndex + 1) % kRingCapacity;
        _sampleCount = std::min(_sampleCount + 1, kRingCapacity);
    };

    if (nonInterleaved) {
        size_t frames = SIZE_MAX;
        for (UInt32 bufferIndex = 0; bufferIndex < audioList->mNumberBuffers; ++bufferIndex) {
            const AudioBuffer& buffer = audioList->mBuffers[bufferIndex];
            const UInt32 channels = std::max<UInt32>(1, buffer.mNumberChannels);
            frames = std::min(frames,
                              (size_t)buffer.mDataByteSize / (bytesPerSample * channels));
        }
        if (frames == SIZE_MAX) frames = 0;
        for (size_t frame = 0; frame < frames; ++frame) {
            float channels[2] = {0.0f, 0.0f};
            UInt32 found = 0;
            for (UInt32 bufferIndex = 0;
                 bufferIndex < audioList->mNumberBuffers && found < 2;
                 ++bufferIndex) {
                const AudioBuffer& buffer = audioList->mBuffers[bufferIndex];
                const UInt32 count = std::max<UInt32>(1, buffer.mNumberChannels);
                for (UInt32 channel = 0; channel < count && found < 2; ++channel) {
                    channels[found++] = readSample(buffer.mData, frame * count + channel);
                }
            }
            append(channels[0], found > 1 ? channels[1] : channels[0]);
        }
    } else {
        const AudioBuffer& buffer = audioList->mBuffers[0];
        const UInt32 channels = std::max<UInt32>(
            1, buffer.mNumberChannels ?: _tapFormat.mChannelsPerFrame);
        const size_t frames =
            (size_t)buffer.mDataByteSize / (bytesPerSample * channels);
        for (size_t frame = 0; frame < frames; ++frame) {
            const float left = readSample(buffer.mData, frame * channels);
            const float right = channels > 1
                ? readSample(buffer.mData, frame * channels + 1)
                : left;
            append(left, right);
        }
    }
    _lastSampleTime = monotonicSeconds();
}

- (BOOL)copyLatestSceneSpectrum:(float*)values count:(NSUInteger)count {
    if (!values || count < 128) return NO;
    // Serialize multiple displays, keeping all DSP off the tap callback
    // and outside the ring-buffer lock. The Web cache remains independent.
    std::lock_guard<std::mutex> sceneLock(_sceneMutex);
    const double now = monotonicSeconds();
    std::array<float, 2048> left, right;
    double sampleRate;
    {
        std::lock_guard<std::mutex> lock(_mutex);
        if (!_active || _sampleCount < left.size() || now - _lastSampleTime > 0.75) {
            _sceneAnalyzer = nil;
            std::fill(values, values + 128, 0.0f);
            return _active;
        }
        // Scene delivery polls at 33 ms. Do not miss every other update
        // when a poll lands just before a 1/30 second boundary.
        if (_sceneAnalyzer && now - _lastSceneTime < 0.033) {
            std::copy(_sceneSpectrum.begin(), _sceneSpectrum.end(), values);
            return YES;
        }
        sampleRate = _tapFormat.mSampleRate;
        const size_t start = (_writeIndex + kRingCapacity - left.size()) % kRingCapacity;
        const size_t span = std::min(left.size(), kRingCapacity - start);
        std::copy_n(_leftRing.data() + start, span, left.data());
        std::copy_n(_rightRing.data() + start, span, right.data());
        std::copy_n(_leftRing.data(), left.size() - span, left.data() + span);
        std::copy_n(_rightRing.data(), right.size() - span, right.data() + span);
    }
    if (!_sceneAnalyzer || now - _lastSceneTime > 0.75) {
        _sceneAnalyzer = [[KeiraSceneSpectrumAnalyzer alloc] init];
    }
    if (![_sceneAnalyzer analyzeLeft:left.data() right:right.data() frames:left.size()
                          sampleRate:sampleRate values:_sceneSpectrum.data() count:_sceneSpectrum.size()]) {
        _sceneAnalyzer = nil;
        std::fill(values, values + 128, 0.0f);
        return NO;
    }
    _lastSceneTime = now;
    std::copy(_sceneSpectrum.begin(), _sceneSpectrum.end(), values);
    return YES;
}

- (BOOL)copyLatestSpectrum:(float*)values count:(NSUInteger)count {
    if (!values || count < 128 || !_fftSetup) return NO;
    std::array<float, kFFTSize> left{};
    std::array<float, kFFTSize> right{};
    const double now = monotonicSeconds();
    {
        std::lock_guard<std::mutex> lock(_mutex);
        if (!_active) {
            std::fill(values, values + 128, 0.0f);
            return NO;
        }
        if (now - _lastSpectrumTime < kSpectrumInterval) {
            std::copy(_latestSpectrum.begin(), _latestSpectrum.end(), values);
            return YES;
        }
        if (_sampleCount < kFFTSize || now - _lastSampleTime > 0.75) {
            _latestSpectrum.fill(0.0f);
            _lastSpectrumTime = now;
            std::copy(_latestSpectrum.begin(), _latestSpectrum.end(), values);
            return YES;
        }
        const size_t start =
            (_writeIndex + kRingCapacity - kFFTSize) % kRingCapacity;
        for (size_t index = 0; index < kFFTSize; ++index) {
            left[index] = _leftRing[(start + index) % kRingCapacity];
            right[index] = _rightRing[(start + index) % kRingCapacity];
        }
    }

    std::array<float, 128> spectrum{};
    computeBands(left, _window, _fftSetup, spectrum.data());
    computeBands(right, _window, _fftSetup, spectrum.data() + 64);
    {
        std::lock_guard<std::mutex> lock(_mutex);
        _latestSpectrum = spectrum;
        _lastSpectrumTime = now;
    }
    std::copy(spectrum.begin(), spectrum.end(), values);
    return YES;
}

@end
