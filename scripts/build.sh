#!/usr/bin/env bash
# 一键：生成工程 → Archive → 导出 ipa
# 用法: TEAM_ID=XXXXXXXXXX ./scripts/build.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [ -z "${TEAM_ID:-}" ]; then
  echo "缺少 TEAM_ID，先 export TEAM_ID=你的开发者团队ID" >&2
  exit 1
fi

command -v xcodegen >/dev/null || { echo "先安装 xcodegen: brew install xcodegen" >&2; exit 1; }

xcodegen generate

xcodebuild \
  -project XQAssist.xcodeproj \
  -scheme XQAssist \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath build/XQAssist.xcarchive \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  CODE_SIGN_STYLE=Automatic \
  archive

xcodebuild -exportArchive \
  -archivePath build/XQAssist.xcarchive \
  -exportOptionsPlist App/ExportOptions.plist \
  -exportPath build/ipa

echo "ipa 在: $ROOT/build/ipa/"
ls -lh build/ipa || true
