#include <jni.h>
#include <stdlib.h>
#include "tinyasr.h"

typedef struct {
    tinyasr_models *models;
    tinyasr_session *session;
} Commands;

#define JNI(name) Java_com_olega20_leruazakup_VoiceInput_##name

JNIEXPORT jlong JNICALL JNI(openModel)(JNIEnv *env, jobject self, jstring model, jstring vad) {
    const char *path = (*env)->GetStringUTFChars(env, model, NULL);
    if (!path) return 0;
    const char *v = (*env)->GetStringUTFChars(env, vad, NULL);
    tinyasr_models *m = v ? tinyasr_load_file(path, v, NULL, 0) : NULL;
    if (v) (*env)->ReleaseStringUTFChars(env, vad, v);
    (*env)->ReleaseStringUTFChars(env, model, path);
    if (!m) return 0;
    tinyasr_set_threads(m, 2);
    Commands *c = calloc(1, sizeof(*c));
    if (c) {
        c->models = m;
        c->session = tinyasr_session_new(m, "ru", NULL, 4, 0, NULL, 0);
        if (c->session) return (jlong)c;
        free(c);
    }
    tinyasr_free(m);
    return 0;
}

JNIEXPORT jstring JNICALL JNI(push)(JNIEnv *env, jobject self, jlong handle, jshortArray samples, jint count) {
    Commands *c = (Commands *)handle;
    jshort raw[1600];
    float pcm[1600];
    if (count < 1 || count > 1600 || count > (*env)->GetArrayLength(env,samples)) return NULL;
    (*env)->GetShortArrayRegion(env, samples, 0, count, raw);
    for (int i = 0; i < count; ++i) pcm[i] = raw[i] / 32768.f;
    const char *events = tinyasr_session_push(c->session, pcm, count);
    return events ? (*env)->NewStringUTF(env, events) : NULL;
}

/* Only called by the audio worker, between pushes. Standard UTF-8 rather
 * than JNI modified UTF-8, and never hold a reference after set_context. */
JNIEXPORT void JNICALL JNI(setContext)(JNIEnv *env, jobject self, jlong handle, jbyteArray text) {
    Commands *c = (Commands *)handle;
    char title[4097];
    jsize n = (*env)->GetArrayLength(env, text);
    if (n < 0 || n > 4096) n = 0;
    if (n) (*env)->GetByteArrayRegion(env, text, 0, n, (jbyte *)title);
    if ((*env)->ExceptionCheck(env)) return;
    title[n] = '\0';
    tinyasr_session_set_context(c->session, title, NULL, NULL, 0.f);
}

JNIEXPORT void JNICALL JNI(closeModel)(JNIEnv *env, jobject self, jlong handle) {
    Commands *c = (Commands *)handle;
    tinyasr_session_free(c->session);
    tinyasr_free(c->models);
    free(c);
}
