param([Parameter(Mandatory)] [string]$Work, [Parameter(Mandatory)] [string]$Dest)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

function Get-VerifiedFile([string]$Url, [string]$File, [string]$Digest) {
    curl.exe -fsSL --proto '=https' --proto-redir '=https' --retry 3 $Url -o $File
    if ((Get-FileHash $File -Algorithm SHA256).Hash -ne $Digest) { throw "Invalid SHA-256 for $File" }
}

$engine = '4e2eb1ceeb73a647bd0df336229eafec93de76ae'
$revision = '130795a0ec4410b7b88c248db27506dd73e3971e'
$model = "https://huggingface.co/bkai-foundation-models/bkai-gipformer-rs/resolve/$revision/onnx-int8"
$src = Join-Path $Work 'bkai'
New-Item -ItemType Directory -Path $src,$Dest | Out-Null
Get-VerifiedFile "https://codeload.github.com/bkai-research/bkai-gipformer-rs/tar.gz/$engine" "$Work/bkai.tgz" 932afd3a301eda5c60ee9aa076f4a22f5741f3760f25950c493bd5a4a16d43b7
tar.exe -xzf "$Work/bkai.tgz" -C $src --strip-components=1
New-Item -ItemType Directory -Path "$src/ort/src/bin" | Out-Null
Copy-Item "$PSScriptRoot/../Scripts/GipformerWorker.rs" "$src/ort/src/bin/meeting-gipformer.rs"
cargo build --release --locked --manifest-path "$src/Cargo.toml" -p gipformer-ort --bin meeting-gipformer --target-dir "$Work/ort-target"
Copy-Item "$Work/ort-target/release/meeting-gipformer.exe","$src/LICENSE","$src/NOTICE" $Dest
Add-Content "$Dest/NOTICE" @"

Meeting Trans adds a local PCM pipe entry point to the BKAI Rust engine.
https://github.com/bkai-research/bkai-gipformer-rs/tree/$engine
BKAI Vietnamese INT8 weights, based on GipFormer 1.5 by G-Group AI Lab
https://huggingface.co/bkai-foundation-models/bkai-gipformer-rs/tree/$revision
Research and non-commercial use only (CC BY-NC 4.0).
"@

$ort = 'onnxruntime-win-x64-1.28.2'
Get-VerifiedFile "https://github.com/microsoft/onnxruntime/releases/download/v1.28.2/$ort.zip" "$Work/ort.zip" c4eedd29489d5feca21866d054638416f3655bf6b18851b3b6b85c8313e95c35
Expand-Archive "$Work/ort.zip" "$Work/ort"
Copy-Item "$Work/ort/$ort/lib/*.dll","$Work/ort/$ort/ThirdPartyNotices.txt" $Dest
Copy-Item "$Work/ort/$ort/LICENSE" "$Dest/ONNXRuntime-LICENSE"
New-Item "$Work/test-models" -ItemType Directory | Out-Null
Get-VerifiedFile "$model/tokens.txt" "$Work/test-models/tokens.txt" f536d03c2e95ebd2930cf0abec88e823bd17d3c1933da7ae6a82db3b80605e15
Get-VerifiedFile "$model/encoder.onnx" "$Work/test-models/encoder.onnx" 1b496ddb5e9a6b25b05820c567a75e54067988fd3925b6fbe69cd94d042ffa29
Get-VerifiedFile "$model/decoder.onnx" "$Work/test-models/decoder.onnx" ecd49517e26990ed6160a9963d1d86b383b8cf7afc754b6af06e838c1621ee63
Get-VerifiedFile "$model/joiner.onnx" "$Work/test-models/joiner.onnx" b513b1c6737d8f311cf7eb4b656dc16ee5ea1d1289e054540486e8b3906de0e4
