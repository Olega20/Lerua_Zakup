package com.olega20.leruavoicelab;

import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.res.Configuration;
import android.graphics.Color;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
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
    private TextToSpeech tts;
    private TextView prompt, stage, status, preview, response, history;
    private EditText input;
    private Button mic, submit, cancel, mode, speakToggle;
    private LinearLayout historySection;
    private SharedPreferences prefs;
    private int bg, fg, subdued;
    private static final class RetainedState {
        final VoiceSession session;
        final boolean calculator, speechEnabled, initialPromptSpoken;
        final String input, response, status;
        RetainedState(MainActivity activity) {
            session = activity.session; calculator = activity.calculator;
            speechEnabled = activity.speechEnabled; initialPromptSpoken = activity.initialPromptSpoken;
            input = activity.input.getText().toString(); response = activity.response.getText().toString();
            status = activity.activeRequest != 0 ? "Распознавание прервано. Нажмите микрофон повторно." : activity.status.getText().toString();
        }
    }
    @SuppressWarnings("deprecation") @Override public Object onRetainNonConfigurationInstance() { return new RetainedState(this); }

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        prefs = getSharedPreferences("voice_lab_local", MODE_PRIVATE);
        Object old = getLastNonConfigurationInstance();
        RetainedState retained = old instanceof RetainedState ? (RetainedState) old : null;
        if (retained != null) {
            session=retained.session; calculator=retained.calculator; speechEnabled=retained.speechEnabled;
            initialPromptSpoken=retained.initialPromptSpoken;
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
                    maybeSpeakInitialPrompt();
                } catch (RuntimeException ignored) { ttsReady = false; }
            }));
        } catch (RuntimeException ignored) { ttsReady = false; }
    }
    private void maybeSpeakInitialPrompt() {
        if (!initialPromptSpoken && ttsReady && speechEnabled && !destroyed && hasWindowFocus()) {
            initialPromptSpoken = true;
            say(calculator ? "Калькулятор. Назовите выражение." : session.prompt());
        }
    }
    @Override public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        if (focused) maybeSpeakInitialPrompt();
    }
    private void say(String text) {
        if (!speechEnabled || !ttsReady || tts == null || text == null || text.trim().isEmpty()) return;
        try { tts.speak(text, TextToSpeech.QUEUE_FLUSH, null, "voice-lab-" + System.nanoTime()); }
        catch (RuntimeException ignored) { ttsReady = false; }
    }
    private void toggleSpeech() {
        speechEnabled = !speechEnabled;
        if (!speechEnabled && tts != null) tts.stop();
        speakToggle.setText(speechEnabled ? "Звук: вкл" : "Звук: выкл");
        if (speechEnabled && !ttsReady) status.setText("Русский синтез речи пока недоступен. Текст остаётся на экране.");
    }
    private void selectOperation(String operation) {
        stopRecognition(); calculator = false; input.setText("");
        receive(operation);
    }
    private void toggleMode() {
        stopRecognition(); calculator = !calculator; response.setText(""); input.setText(""); updateView();
        say(calculator ? "Калькулятор. Назовите выражение." : session.prompt());
    }
    private void resetSession() {
        stopRecognition(); session = new VoiceSession(); calculator = false; input.setText(""); response.setText("");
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
        setListening(activeRequest != 0);
    }
    private void setListening(boolean active) {
        mic.setEnabled(!active); submit.setEnabled(!active); input.setEnabled(!active); cancel.setEnabled(active);
    }
    private void submitManual() {
        if (activeRequest != 0) return;
        String text = input.getText().toString().trim();
        if (text.isEmpty()) { status.setText("Введите текст или используйте микрофон."); return; }
        InputMethodManager manager = (InputMethodManager) getSystemService(INPUT_METHOD_SERVICE);
        if (manager != null) manager.hideSoftInputFromWindow(input.getWindowToken(), 0);
        input.setText(""); receive(text);
    }
    private void receive(String text) {
        if (destroyed || text == null || text.trim().isEmpty()) return;
        text = text.trim(); initialPromptSpoken = true;
        status.setText("Распознано/введено: " + text);
        try {
            if (calculator) {
                String result = VoiceSession.calculate(text);
                response.setText(result); appendHistory(text, result);
                say(result != null && result.startsWith("Ошибка") ? result : text + " равно " + result);
            } else {
                String answer = session.handle(text);
                response.setText(answer == null ? "" : answer);
                updateView(); say(answer == null || answer.trim().isEmpty() ? session.prompt() : answer);
            }
        } catch (RuntimeException error) { response.setText("Не удалось обработать ответ. Уточните или введите текст вручную."); }
    }
    private void appendHistory(String expression, String result) {
        if (result == null || result.trim().isEmpty()) return;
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

    @SuppressWarnings("deprecation") private void recognize() {
        if (activeRequest != 0 || destroyed) return;
        initialPromptSpoken = true;
        if (tts != null) tts.stop();
        Intent intent = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH);
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM);
        intent.putExtra(RecognizerIntent.EXTRA_LANGUAGE, "ru-RU");
        intent.putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1);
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
        activeRequest = 0; if (timeout != null) handler.removeCallbacks(timeout); timeout = null;
        if (!destroyed) setListening(false);
    }
    private void closeRecognizer(int request) { try { finishActivity(request); } catch (RuntimeException ignored) { } }
    private void stopRecognition() {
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
        String text = results == null || results.isEmpty() ? null : results.get(0);
        if (text == null || text.trim().isEmpty()) { status.setText("Речь не распознана. Попробуйте ещё раз."); return; }
        receive(text);
    }
    @Override protected void onDestroy() {
        destroyed = true;
        int request = activeRequest; clearRecognition(); if (request != 0) closeRecognizer(request);
        handler.removeCallbacksAndMessages(null);
        if (tts != null) { tts.stop(); tts.shutdown(); tts = null; }
        super.onDestroy();
    }
}
