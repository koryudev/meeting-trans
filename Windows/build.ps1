$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Set-Location $PSScriptRoot
$dist = Join-Path $PWD 'dist'
if (Test-Path $dist) { throw "Move the previous dist directory before rebuilding." }
$work = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item $work -ItemType Directory | Out-Null
$tiny = Join-Path $work 'tiny'
$revision = 'c2e03f26442ab2e4b9e14c3919a85eede2f86d84'
git init -q $tiny
git -C $tiny remote add origin https://github.com/dkaraush/tinyasr.git
git -C $tiny -c protocol.version=2 fetch --depth=1 --filter=blob:none origin $revision
git -C $tiny sparse-checkout set --cone src include
git -C $tiny checkout --detach FETCH_HEAD
if ((git -C $tiny rev-parse HEAD) -ne $revision) { throw 'Unexpected TinyASR revision' }
cargo rustc --manifest-path "$tiny/Cargo.toml" --release --offline --features c-api --lib --crate-type cdylib --target-dir "$work/target"
curl.exe -fsSL --retry 3 https://github.com/ggml-org/llama.cpp/releases/download/b13844/llama-b13844-bin-win-cpu-x64.zip -o "$work/llama.zip"
if ((Get-FileHash "$work/llama.zip").Hash -ne 'afcdf0b07663df5b8486758143a9304939f077851f4de97d06a8588f3ea35742') { throw 'Invalid llama.cpp checksum' }
Expand-Archive "$work/llama.zip" "$work/llama"
dotnet publish MeetingTrans.csproj -c Release -r win-x64 --self-contained true -o $dist -p:DebugType=None -p:DebugSymbols=false
Copy-Item "$work/target/release/tinyasr.dll",README.md $dist
Copy-Item licenses "$dist/licenses" -Recurse
Copy-Item "$tiny/LICENSE" "$dist/licenses/TinyASR.txt"
& "$PSScriptRoot/prepare-gipformer.ps1" -Work $work -Dest "$dist/Gipformer"
New-Item "$dist/runtime" -ItemType Directory | Out-Null
Copy-Item "$work/llama/*.dll","$work/llama/llama-server.exe","$work/llama/LICENSE*" "$dist/runtime"
& "$dist/runtime/llama-server.exe" --version
if (Get-ChildItem $dist -Recurse -Include *.tzf,*.onnx,*.gguf,tinylid.bin,tokens.txt) { throw 'Model packaged by mistake' }
$env:MEETING_TEST_MODELS = "$work/test-models"
$process = Start-Process "$dist/MeetingTrans.exe" -ArgumentList '--smoke' -WorkingDirectory $dist -PassThru
if (!$process.WaitForExit(60000)) { $process.Kill(); throw 'Smoke test timed out' }
if ($process.ExitCode -ne 0) {
    if (Test-Path "$dist/smoke-failure.txt") { Get-Content "$dist/smoke-failure.txt" }
    throw "Smoke test failed ($($process.ExitCode))"
}
Remove-Item Env:MEETING_TEST_MODELS
Remove-Item "$work/test-models" -Recurse
Write-Host 'Windows startup, Gipformer, pause detection, native DLL, audio conversion and microphone checks passed.'
