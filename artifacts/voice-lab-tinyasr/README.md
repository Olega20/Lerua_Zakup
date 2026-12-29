# Voice Lab 5 — experimental TinyASR
This standalone synthetic training app remains separate from the production Lerua app. GPL-3.0-or-later combined test work, with complete corresponding source and license in the adjacent TAR.GZ. Native Rust upstream pinned to 8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0; ARM64 only, no embedded models or INTERNET permission. Model import requires both official gzip files and checks their compressed/uncompressed SHA256. No production source, data, tokens, or signing key in corresponding source archive.

[APK](Lerua-Voice-Lab-5.apk) · [Corresponding source](Lerua-Voice-Lab-5-corresponding-source.tar.gz)

[ASR model](https://huggingface.co/TelegramMessenger/TinyASR/resolve/fd84d0d9d53869464859e521b7e783ddae89f056/models/en-ru-uk.tzf.gz) · [VAD model](https://huggingface.co/TelegramMessenger/TinyASR/resolve/fd84d0d9d53869464859e521b7e783ddae89f056/models/silero_vad.onnx.gz)
