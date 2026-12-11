param(
    [Parameter(Mandatory = $true)][string]$Token,
    [string]$RepoName = "xq-assist",
    [string]$Prefix   = "com.example.xq",
    [string]$Group    = "",
    [string]$OutDir   = "D:\codex\out"
)

# 用法：
#   .\scripts\push_and_build.ps1 -Token ghp_xxx -Prefix com.zhangsan.xq -Group group.com.zhangsan.xq
# Token 需要 repo 权限（classic PAT 勾 repo，或 fine-grained 勾 Contents + Actions + Workflows: write）

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

if ([string]::IsNullOrWhiteSpace($Group)) { $Group = "group.$Prefix" }

$H = @{
    Authorization           = "Bearer $Token"
    Accept                  = "application/vnd.github+json"
    "X-GitHub-Api-Version"  = "2022-11-28"
    "User-Agent"            = "xq-assist-builder"
}

Write-Host "[1/6] 读取账号"
$me = Invoke-RestMethod -Uri "https://api.github.com/user" -Headers $H
$Owner = $me.login
Write-Host "      owner = $Owner"

Write-Host "[2/6] 创建仓库 $RepoName"
try {
    $body = @{ name = $RepoName; private = $true; auto_init = $false } | ConvertTo-Json
    Invoke-RestMethod -Uri "https://api.github.com/user/repos" -Method Post -Headers $H `
        -Body $body -ContentType "application/json" | Out-Null
    Write-Host "      已创建"
} catch {
    Write-Host "      已存在或创建失败，继续使用现有仓库"
}

Write-Host "[3/6] 推送源码"
if (-not (Test-Path (Join-Path $Root ".git"))) {
    git init -b main | Out-Null
}
git add -A
git -c user.name="xq-assist" -c user.email="xq@local" commit -m "xq-assist" 2>$null | Out-Null
git remote remove origin 2>$null | Out-Null
git remote add origin "https://x-access-token:$Token@github.com/$Owner/$RepoName.git"
git push -u origin main --force
if ($LASTEXITCODE -ne 0) {
    Write-Host ""
    Write-Host "推送被拒。最常见原因：token 只有 repo 权限，没有 workflow 权限。"
    Write-Host "去 https://github.com/settings/tokens 勾上 repo + workflow 两个框，重新生成再跑。"
    exit 1
}
Write-Host "      已推送"

Write-Host "[4/6] 触发 build-ipa"
$dispatch = @{
    ref    = "main"
    inputs = @{
        bundle_prefix = $Prefix
        app_group     = $Group
    }
} | ConvertTo-Json -Depth 5

Invoke-RestMethod `
    -Uri "https://api.github.com/repos/$Owner/$RepoName/actions/workflows/build.yml/dispatches" `
    -Method Post -Headers $H -Body $dispatch -ContentType "application/json" | Out-Null

Write-Host "[5/6] 等待构建（最长 15 分钟）"
$run = $null
for ($i = 0; $i -lt 90; $i++) {
    Start-Sleep -Seconds 10
    $runs = Invoke-RestMethod -Uri "https://api.github.com/repos/$Owner/$RepoName/actions/runs?per_page=10" -Headers $H
    $run = $runs.workflow_runs | Where-Object { $_.name -eq "build-ipa" } | Select-Object -First 1
    if ($null -ne $run) {
        Write-Host "      status = $($run.status) / $($run.conclusion)"
        if ($run.status -eq "completed") { break }
    }
}

if ($null -eq $run -or $run.status -ne "completed") {
    Write-Error "构建未完成，去 https://github.com/$Owner/$RepoName/actions 查看"
    exit 1
}

if ($run.conclusion -ne "success") {
    Write-Error "构建失败：$($run.html_url)"
    exit 1
}

Write-Host "[6/6] 下载 ipa"
$arts = Invoke-RestMethod -Uri "https://api.github.com/repos/$Owner/$RepoName/actions/runs/$($run.id)/artifacts" -Headers $H
$art = $arts.artifacts | Where-Object { $_.name -eq "XQAssist-unsigned" } | Select-Object -First 1
if ($null -eq $art) { Write-Error "没找到 artifact"; exit 1 }

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$zip = Join-Path $OutDir "artifact.zip"

$head = & curl.exe -sS -D - -o NUL -H "Authorization: Bearer $Token" $art.archive_download_url
$loc = ($head | Select-String -Pattern '^location:' -CaseSensitive:$false).ToString()
$loc = $loc.Substring($loc.IndexOf(":") + 1).Trim()
if ([string]::IsNullOrWhiteSpace($loc)) { Write-Error "未拿到下载地址"; exit 1 }

& curl.exe -sS -L -o $zip $loc
Expand-Archive -Path $zip -DestinationPath $OutDir -Force
Remove-Item -LiteralPath $zip -Force

$ipa = Get-ChildItem -Path $OutDir -Filter *.ipa -Recurse | Select-Object -First 1
Write-Host ""
Write-Host "完成，ipa 路径："
Write-Host "  $($ipa.FullName)"
Write-Host ""
Write-Host "下一步：全能签导入这个 ipa + p12 + 两个 In-House profile，勾选签名扩展后安装。"
