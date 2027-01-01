param([Parameter(Mandatory)] [string]$Source, [Parameter(Mandatory)] [string]$Ndk)
$ErrorActionPreference = 'Stop'
Set-Location "$PSScriptRoot/.."
$rev = '388ffb2eb7d3ba39d9c6b39272f2d6a47b1dc454'
if ((git -C $Source rev-parse HEAD) -ne $rev) { throw "Use https://github.com/dkaraush/tinyasr at $rev" }
git -C $Source diff --quiet HEAD -- src include Cargo.toml
if ($LASTEXITCODE) {throw 'Modified TinyASR'}
$main = 'android/app/src/main'
$assets = "$main/assets/tiny"
foreach ($file in 'en-ru-uk.tzf.gz','silero_vad.onnx.gz') {
    $out = "$assets/$file"
    if (!(Test-Path $out)) {
        curl.exe -fsSL "https://raw.githubusercontent.com/dkaraush/tinyasr/$rev/models/$file" -o $out
    }
    if ((git hash-object $out) -ne (git -C $Source rev-parse "HEAD:models/$file")) {throw "Invalid $file"}
}
# TinyASR can also commit mid-turn at punctuation or the context limit.
# In this pinned revision a nonzero ctx carries audio over such a cut.
# Suppress both the cut and all remaining fragments up to end_sentence.
$copy = 'build/tinyasr-commands'
New-Item -ItemType Directory -Force $copy | Out-Null
Copy-Item "$Source/src","$Source/include","$Source/Cargo.toml","$Source/LICENSE" $copy -Recurse -Force
$Source = (Resolve-Path $copy).Path
$session = "$Source/src/session.rs"
$code = Get-Content $session -Raw
$commit = 'self.ev.push(Event::Commit(words));'
if (!$code.Contains($commit)) {throw 'Unexpected TinyASR streaming API'}
$code.Replace($commit, "// Modified for Lerua Zakup: only whole turns.`n        if ctx == 0 && self.ctx_len == 0 { $commit }") | Set-Content $session -NoNewline
cargo build --manifest-path "$Source/Cargo.toml" --target aarch64-linux-android --release --features c-api
if ($LASTEXITCODE) {throw 'Cargo build failed'}
$libs = "$main/jniLibs/arm64-v8a"
New-Item -ItemType Directory -Force $libs | Out-Null
& "$Ndk/toolchains/llvm/prebuilt/windows-x86_64/bin/clang.exe" --target=aarch64-linux-android24 -shared -O2 "-I$Source/include" "$main/cpp/commands.c" "$Source/target/aarch64-linux-android/release/libtinyasr.a" -ldl -llog -lm '-Wl,-z,max-page-size=16384' '-Wl,--exclude-libs,ALL' '-Wl,--no-undefined' -s -o "$libs/libcommands.so"
if ($LASTEXITCODE) {throw 'JNI link failed'}
