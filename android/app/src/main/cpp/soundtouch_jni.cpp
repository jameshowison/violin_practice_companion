// JNI for SoundTouchNative.kt: one SoundTouch instance per handle, float
// samples, interleaved. Every call comes from ExoPlayer's playback thread, the
// one TimeStretchAudioProcessor runs on, so nothing here locks.
#include <jni.h>
#include <exception>
#include "SoundTouch.h"

using soundtouch::SoundTouch;

static inline SoundTouch *st(jlong h) { return reinterpret_cast<SoundTouch *>(h); }

#define JNI_FN(name) \
    Java_name_howison_violinPracticeCompanion_SoundTouchNative_##name

extern "C" {

JNIEXPORT jlong JNICALL JNI_FN(create)(JNIEnv *, jobject, jint sampleRate,
                                       jint channels, jfloat tempo) {
    try {
        auto *s = new SoundTouch();
        s->setSampleRate(static_cast<unsigned>(sampleRate));
        s->setChannels(static_cast<unsigned>(channels));
        // Tempo only: pitch and rate stay 1, so no resampling happens.
        s->setTempo(tempo);
        return reinterpret_cast<jlong>(s);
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
    st(h)->putSamples(p, static_cast<unsigned>(frames));
    env->ReleasePrimitiveArrayCritical(samples, p, JNI_ABORT);
}

JNIEXPORT jint JNICALL JNI_FN(receive)(JNIEnv *env, jobject, jlong h,
                                       jfloatArray out, jint maxFrames) {
    auto *p = static_cast<float *>(env->GetPrimitiveArrayCritical(out, nullptr));
    if (p == nullptr) return 0;
    unsigned got = st(h)->receiveSamples(p, static_cast<unsigned>(maxFrames));
    env->ReleasePrimitiveArrayCritical(out, p, 0);
    return static_cast<jint>(got);
}

JNIEXPORT jint JNICALL JNI_FN(available)(JNIEnv *, jobject, jlong h) {
    return static_cast<jint>(st(h)->numSamples());
}

JNIEXPORT jint JNICALL JNI_FN(unprocessed)(JNIEnv *, jobject, jlong h) {
    return static_cast<jint>(st(h)->numUnprocessedSamples());
}

JNIEXPORT void JNICALL JNI_FN(flush)(JNIEnv *, jobject, jlong h) {
    st(h)->flush();
}

JNIEXPORT void JNICALL JNI_FN(clear)(JNIEnv *, jobject, jlong h) {
    st(h)->clear();
}

}  // extern "C"
