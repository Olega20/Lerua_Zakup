param([Parameter(Mandatory)] [string]$Ndk, [string]$Apk = 'build/app/outputs/flutter-apk/app-debug.apk')
$ErrorActionPreference = 'Stop'
Set-Location "$PSScriptRoot/.."
$zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path $Apk))
try {
    foreach ($item in 'assets/tiny/en-ru-uk.tzf','assets/tiny/silero_vad.onnx',
                      'lib/arm64-v8a/libcommands.so','lib/armeabi-v7a/libcommands.so','lib/x86_64/libcommands.so','assets/tiny/LICENSE.txt','assets/tiny/Silero.txt') {
        $entry = $zip.GetEntry($item)
        if (!$entry) { throw "Missing $item" }
        $stream = $entry.Open()
        try { $actual = (Get-FileHash -InputStream $stream).Hash }
        finally { $stream.Dispose() }
        $source = 'android/app/src/main/' + $item.Replace('lib/','jniLibs/')
        if ($item.EndsWith('.tzf') -or $item.EndsWith('.onnx')) {
            $inputFile = [IO.File]::OpenRead((Resolve-Path "$source.gz"))
            $model = [IO.Compression.GZipStream]::new($inputFile,[IO.Compression.CompressionMode]::Decompress)
            try { $expected = (Get-FileHash -InputStream $model).Hash }
            finally { $model.Dispose() }
        } elseif ($item.EndsWith('.so')) {
            # Mirror Android Gradle Plugin's stripDebugDebugSymbols transformation.
            $out = 'build/voice-check.so'
            & "$Ndk/toolchains/llvm/prebuilt/windows-x86_64/bin/llvm-strip.exe" --strip-unneeded -o $out $source
            if ($LASTEXITCODE) {throw 'Cannot strip JNI library'}
            $expected = (Get-FileHash $out).Hash
        } else {
            $expected = (Get-FileHash $source).Hash
        }
        if ($actual -ne $expected) { throw "Unexpected contents of $item" }
        Write-Output "Verified $item"
    }
} finally { $zip.Dispose() }
