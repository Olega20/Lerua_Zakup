# Lerua Voice Lab (isolated test)
Separate Android application `com.olega20.leruavoicelab` with synthetic fixtures only. Does not update the work app. No MS credentials, network permissions, API or remote records. Android system voice recognition and TTS (Russian, available provider required; may use provider network). Manual text fallback. Text calculator history local, no sound recording.

This spike models sequential warehouse/product/count dialogue and calculator. Confirmed aliases are only within the synthetic catalog; generated suggestions should never auto-commit and modifiers/number attributes must not be discarded. The owner's full dictionary remains outside this repository. No production integration.

The `voice-lab-test` branch workflow is scoped only to this test app, and does not change primary workflows or main.
