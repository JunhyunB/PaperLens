#!/bin/bash
# Publishes a new version: scripts/release.sh 0.0.6 "무엇이 바뀌었는지 한두 줄"
# Sets the app version, builds the DMG, commits and pushes, and creates the GitHub release
# with PaperLens-<version>.dmg and PaperLens.dmg (the README link and the in-app update
# prompt both use the fixed name). Running apps notice the new release at their next launch.
# To release while build/PaperLens.app is running: APP_OUT=<path>/PaperLens.app scripts/release.sh ...
# --latest: the numbers started again at 0.0.5 after 2.0.4, and GitHub would keep calling 2.0.4 the latest.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version> [notes]}"
NOTES="${2:-}"
if [[ -n "$(git status --porcelain)" ]]; then echo "커밋하지 않은 변경이 있습니다. 먼저 커밋하세요." >&2; exit 1; fi

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" macos/Info.plist
BUILD=$(( $(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" macos/Info.plist) + 1 ))
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" macos/Info.plist
scripts/make_dmg.sh

git add macos/Info.plist
git commit -q -m "Release $VERSION"
git push -q origin HEAD
gh release create "v$VERSION" "build/PaperLens-$VERSION.dmg" build/PaperLens.dmg --title "PaperLens $VERSION" --latest \
  --notes "${NOTES}

Install: open the DMG and drag PaperLens onto Applications (it replaces the old app; your library stays as it is).
If macOS blocks the first launch: System Settings > Privacy & Security > \"Open Anyway\".

설치: DMG를 열고 PaperLens를 Applications로 끌어 넣습니다 (기존 앱 덮어쓰기, 라이브러리는 그대로).
처음 열 때 macOS가 막으면 시스템 설정 > 개인정보 보호 및 보안 > \"그래도 열기\"."
echo "released v$VERSION"
