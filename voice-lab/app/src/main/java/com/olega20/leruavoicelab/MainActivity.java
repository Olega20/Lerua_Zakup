package com.olega20.leruavoicelab;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.DialogInterface;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.res.Configuration;
import android.graphics.Color;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.media.AudioManager;
import android.media.AudioAttributes;
import android.speech.tts.UtteranceProgressListener;
import android.speech.RecognizerIntent;
import android.speech.tts.TextToSpeech;
import android.text.InputType;
import android.view.View;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputMethodManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;

/** Standalone local demonstration; no MoySklad access, credentials or recording. */
public final class MainActivity extends Activity {
    private static final Locale RUSSIAN = new Locale("ru", "RU");
    private static final int TIMEOUT_MS = 45000;
    private static final String HISTORY = "calculator_history";
    private final Handler handler = new Handler(Looper.getMainLooper());
    private VoiceSession session = new VoiceSession();
    private boolean calculator, speechEnabled = true, ttsReady, destroyed, initialPromptSpoken;
    private int activeRequest = 0, nextRequest = 12000;
    private Runnable timeout;
    private AlertDialog choiceDialog;
    private long choiceGeneration;
    private TextToSpeech tts;
    private final SpeechGate speechGate = new SpeechGate();
    private AudioManager audioManager;
    private final AudioManager.OnAudioFocusChangeListener focusListener = change -> handler.post(() -> {
        if (!destroyed && change < 0 && speechGate.speaking()) interruptSpeech();
    });
    private boolean ownsAudioFocus, resumed;
    private Runnable pendingMicTimeout, pendingMicLaunch, speechWatchdog;
    private String lastOwnPrompt, deferredSpeech;
    private TextView prompt, stage, status, preview, response, history;
    private EditText input;
    private Button mic, submit, cancel, mode, speakToggle;
    private LinearLayout historySection;
    private SharedPreferences prefs;
    private int bg, fg, subdued;
    private static final class RetainedState {
        final VoiceSession session;
        final boolean calculator, speechEnabled, initialPromptSpoken;
        final String input, response, status, lastOwnPrompt;
        RetainedState(MainActivity activity) {
            session = activity.session; calculator = activity.calculator;
            speechEnabled = activity.speechEnabled; initialPromptSpoken = activity.initialPromptSpoken; lastOwnPrompt=activity.lastOwnPrompt;
            input = activity.input.getText().toString(); response = activity.response.getText().toString();
            status = activity.activeRequest != 0 || activity.speechGate.pending() || activity.choiceDialog != null ? "Распознавание прервано. Нажмите микрофон повторно." : activity.status.getText().toString();
        }
    }
    @SuppressWarnings("deprecation") @Override public Object onRetainNonConfigurationInstance() { return new RetainedState(this); }

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        prefs = getSharedPreferences("voice_lab_local", MODE_PRIVATE);
        audioManager = (AudioManager) getSystemService(AUDIO_SERVICE);
        Object old = getLastNonConfigurationInstance();
        RetainedState retained = old instanceof RetainedState ? (RetainedState) old : null;
        if (retained != null) {
            session=retained.session; calculator=retained.calculator; speechEnabled=retained.speechEnabled;
            initialPromptSpoken=retained.initialPromptSpoken; lastOwnPrompt=retained.lastOwnPrompt;
        }
        boolean dark = (getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK)
                == Configuration.UI_MODE_NIGHT_YES;
        bg = Color.rgb(dark ? 21 : 248, dark ? 24 : 249, dark ? 29 : 252);
        fg = dark ? Color.rgb(237, 241, 247) : Color.rgb(22, 30, 45);
        subdued = dark ? Color.rgb(172, 186, 206) : Color.rgb(80, 95, 117);
        buildUi();
        updateView();
        if (retained != null) { input.setText(retained.input); response.setText(retained.response); status.setText(retained.status); }
        speakToggle.setText(speechEnabled ? "Звук: вкл" : "Звук: выкл");
        initTts();
    }

    private int dp(int value) { return Math.round(value * getResources().getDisplayMetrics().density); }
    private TextView label(String text, int sp, boolean strong) {
        TextView view = new TextView(this);
        view.setText(text); view.setTextSize(sp); view.setTextColor(strong ? fg : subdued);
        if (strong) view.setTypeface(null, android.graphics.Typeface.BOLD);
        view.setPadding(0, dp(4), 0, dp(4));
        return view;
    }
    private Button button(String text, View.OnClickListener action) {
        Button b = new Button(this); b.setText(text); b.setAllCaps(false);
        b.setMinHeight(dp(48)); b.setOnClickListener(action); return b;
    }
    private LinearLayout row() { LinearLayout row = new LinearLayout(this); row.setOrientation(LinearLayout.HORIZONTAL); return row; }
    private void equally(LinearLayout row, View view) {
        row.addView(view, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f));
    }
    private LinearLayout column() { LinearLayout v = new LinearLayout(this); v.setOrientation(LinearLayout.VERTICAL); return v; }
    private void buildUi() {
        ScrollView scroll = new ScrollView(this); scroll.setFillViewport(true); scroll.setBackgroundColor(bg);
        scroll.setOnApplyWindowInsetsListener((view, insets) -> {
            view.setPadding(insets.getSystemWindowInsetLeft(), insets.getSystemWindowInsetTop(),
                    insets.getSystemWindowInsetRight(), insets.getSystemWindowInsetBottom());
            return insets;
        });
        LinearLayout root = column(); root.setPadding(dp(14), dp(12), dp(14), dp(18));
        scroll.addView(root); setContentView(scroll);
        root.addView(label("Леруа • голосовая лаборатория", 22, true));
        root.addView(label("Тестовый режим. Только локальный черновик, не МойСклад.", 13, false));
        LinearLayout controls = row();
        mode = button("Калькулятор", v -> toggleMode());
        speakToggle = button("Звук: вкл", v -> toggleSpeech());
        equally(controls, mode); equally(controls, speakToggle); root.addView(controls);
        LinearLayout operations = row();
        equally(operations, button("Закупка", v -> selectOperation("закупка")));
        equally(operations, button("Инвентаризация", v -> selectOperation("инвентаризация"))); root.addView(operations);
        stage = label("", 13, false); root.addView(stage);
        prompt = label("", 18, true); root.addView(prompt);
        status = label("Нажмите микрофон или напишите ответ.", 14, false);
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE); root.addView(status);
        LinearLayout voiceActions = row();
        mic = button("🎙 Говорить", v -> recognize()); mic.setContentDescription("Начать распознавание речи");
        cancel = button("Отмена", v -> stopRecognition());
        equally(voiceActions, mic); equally(voiceActions, cancel); root.addView(voiceActions);
        input = new EditText(this); input.setTextColor(fg); input.setHintTextColor(subdued);
        input.setHint("Введите команду или ответ"); input.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES);
        input.setMaxLines(3); input.setImeOptions(EditorInfo.IME_ACTION_SEND);
        input.setOnEditorActionListener((v, action, event) -> { if (action == EditorInfo.IME_ACTION_SEND) { submitManual(); return true; } return false; });
        root.addView(input, new LinearLayout.LayoutParams(-1, -2));
        submit = button("Отправить текст", v -> submitManual()); root.addView(submit);
        response = label("", 16, false); response.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE); root.addView(response);
        preview = label("", 16, true); preview.setTextIsSelectable(true); root.addView(preview);
        Button reset = button("Новая сессия", v -> resetSession()); root.addView(reset);
        historySection = column(); historySection.addView(label("История калькулятора (на устройстве)", 15, true));
        history = label("", 15, false); history.setTextIsSelectable(true); historySection.addView(history);
        historySection.addView(button("Очистить историю", v -> { prefs.edit().remove(HISTORY).apply(); updateHistory(); }));
        root.addView(historySection);
    }

    private void initTts() {
        try {
            tts = new TextToSpeech(this, code -> handler.post(() -> {
                if (destroyed || tts == null || code != TextToSpeech.SUCCESS) return;
                try {
                    int result = tts.setLanguage(RUSSIAN);
                    ttsReady = result != TextToSpeech.LANG_MISSING_DATA && result != TextToSpeech.LANG_NOT_SUPPORTED;
                    tts.setAudioAttributes(new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ASSISTANCE_ACCESSIBILITY).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build());
                    tts.setOnUtteranceProgressListener(new UtteranceProgressListener() {
                        @Override public void onStart(String id) { }
                        @Override public void onDone(String id) { handler.post(() -> speechEnded(id)); }
                        @Override public void onError(String id) { handler.post(() -> speechEnded(id)); }
                        @Override public void onStop(String id, boolean interrupted) { handler.post(() -> speechEnded(id)); }
                    });
                    maybeSpeakInitialPrompt();
                } catch (RuntimeException ignored) { ttsReady = false; }
            }));
        } catch (RuntimeException ignored) { ttsReady = false; }
    }
    private void maybeSpeakInitialPrompt() {
        if (!initialPromptSpoken && ttsReady && speechEnabled && !destroyed && resumed && hasWindowFocus()) {
            initialPromptSpoken = true;
            say(calculator ? "Калькулятор. Назовите выражение." : session.prompt());
        }
    }
    @Override public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        if (focused) { flushDeferredSpeech(); maybeSpeakInitialPrompt(); }
        else if (speechGate.pending()) cancelPendingMic("Распознавание не запущено: окно неактивно.");
    }
    @Override protected void onResume() { super.onResume(); resumed = true; flushDeferredSpeech(); maybeSpeakInitialPrompt(); }
    @Override protected void onPause() {
        resumed = false;
        deferredSpeech = null;
        cancelPendingMic(null);
        if (speechGate.speaking()) interruptSpeech();
        super.onPause();
    }
    @SuppressWarnings("deprecation") private boolean acquireSpeechFocus() {
        if (ownsAudioFocus) return true;
        if (audioManager == null) return false;
        try { ownsAudioFocus = audioManager.requestAudioFocus(focusListener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN_TRANSIENT) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED; }
        catch (RuntimeException ignored) { ownsAudioFocus = false; }
        return ownsAudioFocus;
    }
    @SuppressWarnings("deprecation") private void releaseSpeechFocus() {
        if (!ownsAudioFocus) return;
        ownsAudioFocus = false;
        try { if (audioManager != null) audioManager.abandonAudioFocus(focusListener); } catch (RuntimeException ignored) { }
    }
    private void speechEnded(String id) {
        if (destroyed || !speechGate.endSpeech(id, SystemClock.elapsedRealtime())) return;
        if (speechWatchdog != null) handler.removeCallbacks(speechWatchdog);
        speechWatchdog = null;
        releaseSpeechFocus();
        maybeLaunchMic();
    }
    private void interruptSpeech() {
        boolean waiting = speechGate.pending();
        deferredSpeech = null;
        speechGate.interrupt(SystemClock.elapsedRealtime());
        clearPendingMicCallbacks();
        if (speechWatchdog != null) handler.removeCallbacks(speechWatchdog);
        speechWatchdog = null;
        try { if (tts != null) tts.stop(); } catch (RuntimeException ignored) { }
        releaseSpeechFocus();
        if (waiting && !destroyed) { setListening(activeRequest != 0); status.setText("Подсказка прервана. Нажмите микрофон повторно."); }
    }
    private boolean ownsVisibleWindowFocus() {
        return hasWindowFocus() || (choiceDialog != null && choiceDialog.isShowing() && choiceDialog.getWindow() != null && choiceDialog.getWindow().getDecorView().hasWindowFocus());
    }
    private void flushDeferredSpeech() {
        if (!resumed || !ownsVisibleWindowFocus() || destroyed || activeRequest != 0 || speechGate.pending()) return;
        String pending = deferredSpeech; deferredSpeech = null;
        if (pending != null) say(pending);
    }
    private void say(String text) {
        if (!speechEnabled || !ttsReady || tts == null || text == null || text.trim().isEmpty() || destroyed || activeRequest != 0 || speechGate.pending()) return;
        // Android may deliver activity result before onResume. Defer the answer
        // to the foreground; never play it during external recognition.
        if (!resumed || !ownsVisibleWindowFocus()) { deferredSpeech = text; return; }
        deferredSpeech = null;
        if (!acquireSpeechFocus()) return;
        String id = "voice-lab-" + System.nanoTime();
        if (!speechGate.beginSpeech(id)) { releaseSpeechFocus(); return; }
        if (speechWatchdog != null) handler.removeCallbacks(speechWatchdog);
        speechWatchdog = () -> {
            if (speechGate.speaking()) interruptSpeech(); // no completion proof: require a fresh click
        };
        handler.postDelayed(speechWatchdog, 30000L);
        try {
            if (tts.speak(text, TextToSpeech.QUEUE_FLUSH, null, id) == TextToSpeech.SUCCESS) lastOwnPrompt = text;
            else speechEnded(id);
        } catch (RuntimeException ignored) { ttsReady = false; speechEnded(id); }
    }
    private void toggleSpeech() {
        speechEnabled = !speechEnabled;
        if (!speechEnabled) interruptSpeech();
        speakToggle.setText(speechEnabled ? "Звук: вкл" : "Звук: выкл");
        if (speechEnabled && !ttsReady) status.setText("Русский синтез речи пока недоступен. Текст остаётся на экране.");
    }
    private void selectOperation(String operation) {
        dismissChoice(); stopRecognition(); calculator = false; input.setText("");
        receive(operation);
    }
    private void toggleMode() {
        dismissChoice(); stopRecognition(); calculator = !calculator; response.setText(""); input.setText(""); updateView();
        say(calculator ? "Калькулятор. Назовите выражение." : session.prompt());
    }
    private void resetSession() {
        dismissChoice(); stopRecognition(); session = new VoiceSession(); calculator = false; input.setText(""); response.setText("");
        status.setText("Новая локальная сессия."); updateView(); say(session.prompt());
    }
    private void updateView() {
        String phase;
        switch (session.stage()) {
            case "warehouse": phase = "выбор склада"; break;
            case "count": phase = "ввод количества"; break;
            case "paused": phase = "пауза"; break;
            case "preview": phase = "предпросмотр"; break;
            default: phase = "учебная сессия";
        }
        stage.setText(calculator ? "Режим: калькулятор" : "Режим: голосовые команды · " + phase);
        prompt.setText(calculator ? "Назовите выражение, например: 12 умножить на 3" : session.prompt());
        mode.setText(calculator ? "Команды" : "Калькулятор");
        input.setHint(calculator ? "Например: 12 × 3" : "Введите команду или ответ");
        preview.setText(calculator ? "" : session.preview());
        preview.setVisibility(calculator ? View.GONE : View.VISIBLE);
        historySection.setVisibility(calculator ? View.VISIBLE : View.GONE); updateHistory();
        setListening(activeRequest != 0 || speechGate.pending());
    }
    private void setListening(boolean active) {
        mic.setEnabled(!active); submit.setEnabled(!active); input.setEnabled(!active); cancel.setEnabled(active);
    }
    private void submitManual() {
        if (activeRequest != 0 || speechGate.pending() || choiceDialog != null) return;
        String text = input.getText().toString().trim();
        if (text.isEmpty()) { status.setText("Введите текст или используйте микрофон."); return; }
        InputMethodManager manager = (InputMethodManager) getSystemService(INPUT_METHOD_SERVICE);
        if (manager != null) manager.hideSoftInputFromWindow(input.getWindowToken(), 0);
        // Typed input is explicit: a single decimal dot is never treated as
        // a grouping ambiguity. Preserve manual syntax while normalizing
        // explicit grouping/spoken thousands through the parser helper.
        String canonical;
        try { canonical = VoiceNumbers.manual(text); }
        catch (RuntimeException error) { status.setText("Не удалось обработать текст. Исправьте его вручную."); return; }
        input.setText(""); receive(canonical);
    }
    private void receive(String text) {
        if (destroyed || text == null || text.trim().isEmpty()) return;
        text = text.trim(); initialPromptSpoken = true;
        status.setText("Распознано/введено: " + text);
        try {
            if (calculator) {
                String result = VoiceSession.calculate(text);
                response.setText(result);
                if (validCalculation(result)) { appendHistory(text, result); say(text + " равно " + result); }
                else say(result);
            } else {
                String answer = session.handle(text);
                response.setText(answer == null ? "" : answer);
                updateView(); say(answer == null || answer.trim().isEmpty() ? session.prompt() : answer);
            }
        } catch (RuntimeException error) { response.setText("Не удалось обработать ответ. Уточните или введите текст вручную."); }
    }
    private static boolean validCalculation(String result) {
        return result != null && result.trim().matches("[+-]?[0-9]+(?:[.,][0-9]+)?");
    }
    private void appendHistory(String expression, String result) {
        if (!validCalculation(result)) return;
        String old = prefs.getString(HISTORY, "");
        String line = expression.replace('\n', ' ') + " = " + result.replace('\n', ' ');
        String first = line.length() > 500 ? line.substring(0, 500) : line;
        String combined = old.isEmpty() ? first : first + "\n" + old;
        String[] lines = combined.split("\n", 51);
        StringBuilder saved = new StringBuilder();
        for (int i = 0; i < Math.min(50, lines.length); i++) {
            if (saved.length() > 11500) break;
            if (saved.length() != 0) saved.append('\n');
            saved.append(lines[i]);
        }
        prefs.edit().putString(HISTORY, saved.toString()).apply(); updateHistory();
    }
    private void updateHistory() {
        String value = prefs.getString(HISTORY, ""); history.setText(value.isEmpty() ? "Пока нет вычислений." : value);
    }

    private void recognize() {
        if (activeRequest != 0 || choiceDialog != null || destroyed || !resumed || !hasWindowFocus() || !speechGate.requestMic()) return;
        initialPromptSpoken = true;
        deferredSpeech = null;
        setListening(true);
        status.setText(speechGate.speaking() ? "Дождитесь окончания подсказки…" : "Подготовка микрофона…");
        pendingMicTimeout = () -> cancelPendingMic("Микрофон не запущен. Нажмите повторно после подсказки.");
        handler.postDelayed(pendingMicTimeout, 10000L);
        maybeLaunchMic();
    }
    private void clearPendingMicCallbacks() {
        if (pendingMicTimeout != null) handler.removeCallbacks(pendingMicTimeout);
        if (pendingMicLaunch != null) handler.removeCallbacks(pendingMicLaunch);
        pendingMicTimeout = null; pendingMicLaunch = null;
    }
    private void cancelPendingMic(String message) {
        boolean waiting = speechGate.pending();
        speechGate.cancelPending(); clearPendingMicCallbacks();
        if (waiting && !destroyed) {
            setListening(activeRequest != 0);
            status.setText(message == null ? "Распознавание не запущено. Нажмите микрофон снова." : message);
        }
    }
    private void maybeLaunchMic() {
        if (!speechGate.pending()) return;
        if (destroyed || !resumed || !hasWindowFocus() || choiceDialog != null) { cancelPendingMic(null); return; }
        long delay = speechGate.waitMillis(SystemClock.elapsedRealtime());
        if (delay < 0) return; // still speaking; completion listener is the only wake-up
        if (delay > 0) {
            if (pendingMicLaunch != null) handler.removeCallbacks(pendingMicLaunch);
            pendingMicLaunch = () -> { pendingMicLaunch = null; maybeLaunchMic(); };
            handler.postDelayed(pendingMicLaunch, delay);
            return;
        }
        if (!speechGate.beginCapture(SystemClock.elapsedRealtime())) return;
        clearPendingMicCallbacks(); releaseSpeechFocus(); launchRecognizer();
    }
    @SuppressWarnings("deprecation") private void launchRecognizer() {
        Intent intent = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM);
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE, "ru-RU");
        intent.putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 3);
        intent.putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, false);
        intent.putExtra(RecognizerIntent.EXTRA_PROMPT, calculator ? "Назовите выражение" : session.prompt());
        int request = nextRequest++; if (nextRequest > 32000) nextRequest = 12000;
        activeRequest = request; setListening(true); status.setText("Ожидаю распознавание…");
        timeout = () -> {
            if (activeRequest != request) return;
            clearRecognition(); closeRecognizer(request);
            status.setText("Время распознавания истекло. Попробуйте ещё раз или введите текст.");
        };
        handler.postDelayed(timeout, TIMEOUT_MS);
        try { startActivityForResult(intent, request); }
        catch (ActivityNotFoundException error) { clearRecognition(); status.setText("Системный распознаватель не установлен. Введите текст вручную."); }
        catch (SecurityException error) { clearRecognition(); status.setText("Нет разрешения на распознавание. Введите текст вручную."); }
        catch (RuntimeException error) { clearRecognition(); status.setText("Распознавание недоступно. Введите текст вручную."); }
    }
    private void clearRecognition() {
        activeRequest = 0; speechGate.finishCapture(); if (timeout != null) handler.removeCallbacks(timeout); timeout = null;
        if (!destroyed) setListening(false);
    }
    private void closeRecognizer(int request) { try { finishActivity(request); } catch (RuntimeException ignored) { } }
    private void stopRecognition() {
        deferredSpeech = null;
        cancelPendingMic("Распознавание отменено.");
        if (activeRequest == 0) return;
        int request = activeRequest; clearRecognition(); closeRecognizer(request);
        status.setText("Распознавание отменено.");
    }
    @SuppressWarnings("deprecation") @Override protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (activeRequest == 0 || requestCode != activeRequest || destroyed) return;
        clearRecognition();
        if (resultCode != RESULT_OK) {
            status.setText(resultCode == RESULT_CANCELED ? "Распознавание отменено." : "Не удалось распознать речь. Попробуйте текстовый ввод."); return;
        }
        ArrayList<String> results = data == null ? null : data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS);
        if (results == null || results.isEmpty()) { status.setText("Речь не распознана. Попробуйте ещё раз."); return; }
        handleRecognized(results);
    }

    private void handleRecognized(List<String> recognized) {
        LinkedHashSet<String> unique = new LinkedHashSet<>();
        List<String> variants;
        try { variants = VoiceSemantic.candidates(session, calculator, recognized, lastOwnPrompt); }
        catch (RuntimeException error) {
            status.setText("Не удалось обработать распознанный текст. Введите его вручную.");
            return;
        }
        if (variants != null) for (String value : variants) {
            if (value != null && !value.trim().isEmpty()) unique.add(value.trim());
        }
        if (unique.isEmpty()) {
            String retry = calculator ? "Назовите два числа и действие." : "warehouse".equals(session.stage()) ? "Скажите А или Б." : "count".equals(session.stage()) ? "Назовите количество товара или точное название." : session.prompt();
            status.setText(retry + " Можно ввести текст."); say(retry);
            return;
        }
        ArrayList<String> choices = new ArrayList<>(unique);
        if (calculator) {
            boolean hasValid = false;
            for (String value : choices) if (validCalculation(VoiceSession.calculate(value))) { hasValid = true; break; }
            if (!hasValid) {
                status.setText("Выражение не завершено или некорректно. Назовите два числа и действие или введите вручную.");
                say("Выражение не завершено или некорректно. Повторите.");
                return;
            }
        }
        if (choices.size() == 1) {
            String value = choices.get(0);
            if (calculator && !validCalculation(VoiceSession.calculate(value))) {
                status.setText("Выражение не распознано. Повторите или введите его вручную.");
                say("Выражение не распознано. Повторите.");
                return;
            }
            receive(value);
            return;
        }
        askInterpretation(choices);
    }

    // Preview only: evaluating calculator expressions is pure, and guided
    // suggestions display the current prompt without calling session.handle.
    private void askInterpretation(ArrayList<String> choices) {
        dismissChoice();
        final long generation = ++choiceGeneration;
        final VoiceSession originalSession = session;
        final boolean originalCalculator = calculator;
        final String originalStage = session.stage();
        final int[] selected = {-1};
        final boolean[] applied = {false};
        final boolean[] retry = {false};
        final String[] labels = new String[choices.size()];
        final boolean[] valid = new boolean[choices.size()];
        StringBuilder spoken = new StringBuilder("Есть несколько вариантов. Выберите правильный.");
        if (!originalCalculator) spoken.append(' ').append(originalSession.prompt());
        for (int i = 0; i < choices.size(); i++) {
            String value = choices.get(i);
            String result = originalCalculator ? VoiceSession.calculate(value) : null;
            valid[i] = !originalCalculator || validCalculation(result);
            labels[i] = originalCalculator ? value + " = " + result : value;
            spoken.append(" Вариант ").append(i + 1).append(": ").append(value);
            if (originalCalculator) spoken.append(valid[i] ? " равно " : ". ").append(result);
            spoken.append('.');
        }
        status.setText("Неоднозначное распознавание. Пока ничего не изменено.");
        final AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle("Уточните вариант")
                .setSingleChoiceItems(labels, -1, (window, which) -> {
                    selected[0] = which;
                    if (choiceDialog != null) choiceDialog.getButton(DialogInterface.BUTTON_POSITIVE).setEnabled(valid[which]);
                })
                .setPositiveButton("Применить", null)
                .setNegativeButton("Повторить", (window, which) -> retry[0] = true)
                .setNeutralButton("Отмена", null)
                .create();
        choiceDialog = dialog;
        dialog.setOnDismissListener(window -> {
            if (choiceDialog != dialog || generation != choiceGeneration) return;
            choiceDialog = null;
            if (destroyed) return;
            if (!applied[0]) {
                interruptSpeech();
                status.setText("Вариант не выбран. Черновик и история не изменены.");
                if (retry[0]) handler.postDelayed(() -> {
                    if (!destroyed && generation == choiceGeneration && session == originalSession && calculator == originalCalculator && originalStage.equals(session.stage())) {
                        if (resumed && hasWindowFocus()) recognize();
                        else status.setText("Повторите распознавание кнопкой микрофона.");
                    }
                }, 200L);
            }
        });
        dialog.show();
        if (dialog.getWindow() != null) dialog.getWindow().getDecorView().getViewTreeObserver().addOnWindowFocusChangeListener(focused -> {
            if (focused && choiceDialog == dialog && generation == choiceGeneration) flushDeferredSpeech();
        });
        Button apply = dialog.getButton(DialogInterface.BUTTON_POSITIVE);
        apply.setEnabled(false);
        apply.setOnClickListener(v -> {
            int index = selected[0];
            if (destroyed || choiceDialog != dialog || generation != choiceGeneration || session != originalSession || calculator != originalCalculator || !originalStage.equals(session.stage()) || index < 0 || !valid[index]) return;
            applied[0] = true;
            dialog.dismiss();
            receive(choices.get(index));
        });
        say(spoken.toString());
    }

    private void dismissChoice() {
        ++choiceGeneration;
        AlertDialog dialog = choiceDialog; choiceDialog = null;
        if (dialog != null) {
            interruptSpeech();
            dialog.dismiss();
        }
    }
    @Override protected void onDestroy() {
        destroyed = true;
        dismissChoice(); cancelPendingMic(null); interruptSpeech();
        int request = activeRequest; clearRecognition(); if (request != 0) closeRecognizer(request);
        handler.removeCallbacksAndMessages(null);
        if (tts != null) { tts.stop(); tts.shutdown(); tts = null; }
        super.onDestroy();
    }
}
