param(
    [string]$SourceIpa = "C:\Users\Administrator\Downloads\天天象棋_4.2.7.ipa",
    [string]$Dylib     = "D:\codex\out\libXQAI.dylib",
    [string]$OutIpa    = "D:\codex\out\QQChess-injected.ipa"
)

$ErrorActionPreference = "Stop"
$work = "D:\codex\txqx\build"

if (Test-Path -LiteralPath $work) {
    Write-Host "复用已有解包目录，先清理 Payload"
}
New-Item -ItemType Directory -Force -Path $work | Out-Null

if (-not (Test-Path -LiteralPath "$work\Payload")) {
    Expand-Archive -LiteralPath $SourceIpa -DestinationPath $work -Force
}

$app = Join-Path $work "Payload\QQChess-mobile.app"
$bin = Join-Path $app "QQChess-mobile"
if (-not (Test-Path -LiteralPath $bin)) { throw "找不到主二进制: $bin" }
if (-not (Test-Path -LiteralPath $Dylib)) { throw "找不到 dylib: $Dylib" }

Write-Host "[1/4] 注入 LC_LOAD_DYLIB"
Push-Location "D:\codex\xq-assist"
node injector\inject_dylib.js $bin "@executable_path/Frameworks/libXQAI.dylib"
Pop-Location

Write-Host "[2/4] 放入 dylib"
$fw = Join-Path $app "Frameworks"
New-Item -ItemType Directory -Force -Path $fw | Out-Null
Copy-Item -LiteralPath $Dylib -Destination (Join-Path $fw "libXQAI.dylib") -Force

Write-Host "[3/4] 移除旧签名"
$sig = Join-Path $app "_CodeSignature"
if (Test-Path -LiteralPath $sig) { Move-Item -LiteralPath $sig -Destination "$sig.bak" -Force }

Write-Host "[4/4] 打包 ipa"
$outDir = Split-Path -Parent $OutIpa
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
if (Test-Path -LiteralPath $OutIpa) { Move-Item -LiteralPath $OutIpa -Destination "$OutIpa.bak" -Force }

$payload = Join-Path $work "Payload"
$zip = Join-Path $work "QQChess-injected.zip"
if (Test-Path -LiteralPath $zip) { Move-Item -LiteralPath $zip -Destination "$zip.bak" -Force }
Compress-Archive -Path $payload -DestinationPath $zip -Force
Move-Item -LiteralPath $zip -Destination $OutIpa -Force

Get-Item -LiteralPath $OutIpa | Select-Object FullName, Length
Write-Host ""
Write-Host "下一步：全能签导入 $OutIpa，用企业证书签名（勾选签名扩展/Frameworks）后安装。"
