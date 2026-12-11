param(
    [string]$Prefix = "com.example.xq",
    [string]$Group  = ""
)

# 需要先安装 GitHub CLI 并登录: winget install GitHub.cli ; gh auth login
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    Write-Error "未找到 gh，先装 GitHub CLI 并 gh auth login"
    exit 1
}

$argsList = @("workflow", "run", "build-ipa", "-f", "bundle_prefix=$Prefix")
if ($Group -ne "") {
    $argsList += @("-f", "app_group=$Group")
}

gh @argsList
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Start-Sleep -Seconds 3
gh run list --workflow build-ipa --limit 1
Write-Host ""
Write-Host "构建完成后取 ipa:"
Write-Host "  gh run download --name XQAssist-unsigned"
