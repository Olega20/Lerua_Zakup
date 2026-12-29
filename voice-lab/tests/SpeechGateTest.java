package com.olega20.leruavoicelab;

public final class SpeechGateTest {
    static void check(boolean value, String message) { if (!value) throw new AssertionError(message); }
    public static void main(String[] args) {
        SpeechGate gate = new SpeechGate();
        check(gate.beginSpeech("one"), "speak");
        check(gate.requestMic(), "explicit request");
        check(!gate.beginSpeech("overlap"), "no speech while waiting for mic");
        check(gate.waitMillis(100) == -1 && !gate.beginCapture(100), "no capture during speech");
        check(!gate.endSpeech("stale", 100), "stale callback ignored");
        check(gate.endSpeech("one", 200), "done");
        check(gate.waitMillis(599) == 1 && !gate.beginCapture(599), "echo interval");
        check(gate.beginCapture(600), "capture after quiet interval");
        check(!gate.beginSpeech("overlap"), "no speech while capture active");
        gate.finishCapture();
        check(gate.beginSpeech("two"), "speech after capture");
        check(gate.requestMic(), "next mic request");
        gate.interrupt(1000);
        check(!gate.pending() && !gate.beginCapture(1400), "interruption never launches pending mic");
        check(gate.requestMic() && gate.beginCapture(1400), "new explicit click required");
        gate.finishCapture();
        check(gate.requestMic(), "request before cancel");
        gate.cancelPending();
        check(!gate.beginCapture(2000), "cancel never auto launches");
        System.out.println("SpeechGate 16 checks passed");
    }
}
