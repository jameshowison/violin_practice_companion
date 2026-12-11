// JNI for RubberBandNative (TimeStretchAudioProcessor.kt): one Rubber Band
// stretcher per handle, in real-time mode with the R3 engine and its short
// window, float samples, interleaved in and out.
//
// Real-time mode does no padding or delay compensation of its own, so this
// does what the library's docs ask (RubberBandStretcher.h,
// getPreferredStartPad): feed that many silent frames first, and drop the
// first getStartDelay() frames of output. After that, output frame k is
// input frame k * speed, which is what the processor's media clock assumes.
//
// Every call comes from ExoPlayer's playback thread, so nothing here locks.
#include <jni.h>
#include <algorithm>
#include <exception>
#include <memory>
#include <vector>

#include "rubberband/RubberBandStretcher.h"

using RubberBand::RubberBandStretcher;

namespace {

constexpr size_t kBlock = 1024;

struct Stretch {
    std::unique_ptr<RubberBandStretcher> rb;
    int channels = 0;
    std::vector<std::vector<float>> in, out;  // per channel, kBlock each
    std::vector<float> fifo;                  // interleaved output not yet taken
    size_t fifoRead = 0;
    size_t toDrop = 0;                        // start delay still to trim

    Stretch(int sampleRate, int ch, double speed) : channels(ch) {
        rb = std::make_unique<RubberBandStretcher>(
            static_cast<size_t>(sampleRate), static_cast<size_t>(ch),
            RubberBandStretcher::OptionProcessRealTime |
                RubberBandStretcher::OptionEngineFiner |
                RubberBandStretcher::OptionWindowShort,
            1.0 / speed, 1.0);
        rb->setMaxProcessSize(kBlock);
        in.assign(ch, std::vector<float>(kBlock));
        out.assign(ch, std::vector<float>(kBlock));
        prime();
    }

    // Silence in, and the delay that silence causes marked for trimming.
    void prime() {
        size_t pad = rb->getPreferredStartPad();
        toDrop = rb->getStartDelay();
        for (auto &c : in) std::fill(c.begin(), c.end(), 0.f);
        while (pad > 0) {
            size_t n = std::min(pad, kBlock);
            processBlock(n, false);
            pad -= n;
        }
    }

    void processBlock(size_t frames, bool final) {
        std::vector<const float *> ptrs(channels);
        for (int c = 0; c < channels; ++c) ptrs[c] = in[c].data();
        rb->process(ptrs.data(), frames, final);
        drain();
    }

    // Everything the stretcher has ready, into the FIFO, minus the delay.
    void drain() {
        std::vector<float *> ptrs(channels);
        for (int c = 0; c < channels; ++c) ptrs[c] = out[c].data();
        int avail;
        while ((avail = rb->available()) > 0) {
            size_t got = rb->retrieve(ptrs.data(), std::min<size_t>(avail, kBlock));
            if (got == 0) break;
            size_t skip = std::min(toDrop, got);
            toDrop -= skip;
            for (size_t i = skip; i < got; ++i)
                for (int c = 0; c < channels; ++c) fifo.push_back(out[c][i]);
        }
    }

    void put(const float *interleaved, size_t frames) {
        size_t done = 0;
        while (done < frames) {
            size_t n = std::min(frames - done, kBlock);
            for (size_t i = 0; i < n; ++i)
                for (int c = 0; c < channels; ++c)
                    in[c][i] = interleaved[(done + i) * channels + c];
            processBlock(n, false);
            done += n;
        }
    }

    // End of stream: push out what's left.
    void finish() {
        processBlock(0, true);
        while (rb->available() > 0) drain();
    }

    size_t available() const { return (fifo.size() - fifoRead) / channels; }

    size_t receive(float *outInterleaved, size_t maxFrames) {
        size_t frames = std::min(maxFrames, available());
        size_t count = frames * channels;
        std::copy_n(fifo.begin() + static_cast<long>(fifoRead), count, outInterleaved);
        fifoRead += count;
        if (fifoRead == fifo.size()) { fifo.clear(); fifoRead = 0; }
        return frames;
    }

    // A seek: forget everything and start again from silence.
    void clear() {
        rb->reset();
        fifo.clear();
        fifoRead = 0;
        prime();
    }
};

inline Stretch *st(jlong h) { return reinterpret_cast<Stretch *>(h); }

}  // namespace

#define JNI_FN(name) \
    Java_name_howison_violinPracticeCompanion_RubberBandNative_##name

extern "C" {

JNIEXPORT jlong JNICALL JNI_FN(create)(JNIEnv *, jobject, jint sampleRate,
                                       jint channels, jfloat speed) {
    try {
        return reinterpret_cast<jlong>(new Stretch(sampleRate, channels, speed));
    } catch (const std::exception &) {
        return 0;
    }
}

JNIEXPORT void JNICALL JNI_FN(destroy)(JNIEnv *, jobject, jlong h) {
    delete st(h);
}

JNIEXPORT void JNICALL JNI_FN(put)(JNIEnv *env, jobject, jlong h,
                                   jfloatArray samples, jint frames) {
    auto *p = static_cast<float *>(env->GetPrimitiveArrayCritical(samples, nullptr));
    if (p == nullptr) return;
    st(h)->put(p, static_cast<size_t>(frames));
    env->ReleasePrimitiveArrayCritical(samples, p, JNI_ABORT);
}

JNIEXPORT jint JNICALL JNI_FN(receive)(JNIEnv *env, jobject, jlong h,
                                       jfloatArray out, jint maxFrames) {
    auto *p = static_cast<float *>(env->GetPrimitiveArrayCritical(out, nullptr));
    if (p == nullptr) return 0;
    size_t got = st(h)->receive(p, static_cast<size_t>(maxFrames));
    env->ReleasePrimitiveArrayCritical(out, p, 0);
    return static_cast<jint>(got);
}

JNIEXPORT jint JNICALL JNI_FN(available)(JNIEnv *, jobject, jlong h) {
    return static_cast<jint>(st(h)->available());
}

JNIEXPORT void JNICALL JNI_FN(finish)(JNIEnv *, jobject, jlong h) {
    st(h)->finish();
}

JNIEXPORT void JNICALL JNI_FN(clear)(JNIEnv *, jobject, jlong h) {
    st(h)->clear();
}

}  // extern "C"
