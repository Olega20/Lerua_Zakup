package com.olega20.leruavoicelab;

/** Main-thread half-duplex gate; all times use monotonic elapsed realtime. */
final class SpeechGate {
    static final long ECHO_GUARD_MS = 400;
    private String speaking;
    private long quietUntil;
    private boolean pending, capturing;
    boolean beginSpeech(String id) {
        if (pending || capturing) return false;
        speaking = id; return true;
    }
    boolean endSpeech(String id, long now) {
        if (speaking == null || !speaking.equals(id)) return false;
        speaking = null; quietUntil = Math.max(quietUntil, now + ECHO_GUARD_MS); return true;
    }
    void interrupt(long now) {
        speaking = null; pending = false; quietUntil = Math.max(quietUntil, now + ECHO_GUARD_MS);
    }
    boolean requestMic() {
        if (pending || capturing) return false;
        pending = true; return true;
    }
    long waitMillis(long now) {
        return !pending || speaking != null ? -1 : Math.max(0, quietUntil - now);
    }
    boolean beginCapture(long now) {
        if (waitMillis(now) != 0) return false;
        pending = false; capturing = true; return true;
    }
    void cancelPending() { pending = false; }
    void finishCapture() { capturing = false; }
    boolean pending() { return pending; }
    boolean speaking() { return speaking != null; }
}
