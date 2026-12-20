#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
README="$PROJECT_DIR/../../README.md"
REPOSITORY_ROOT="$(cd "$PROJECT_DIR/../../.." && pwd)"
ROOT_README="$REPOSITORY_ROOT/README.md"
ROOT_README_ZH="$REPOSITORY_ROOT/README_zh-CN.md"
CHANGELOG="$REPOSITORY_ROOT/CHANGELOG.md"
NOTICES="$PROJECT_DIR/../../THIRD_PARTY_NOTICES.md"
NATIVE_LOCK="$REPOSITORY_ROOT/ThirdParty/native-lock.json"
SOURCE_RELEASE_PROCESS="$REPOSITORY_ROOT/Docs/SOURCE_RELEASE_PROCESS.md"
COMPATIBILITY="$PROJECT_DIR/Docs/COMPATIBILITY.md"
PERFORMANCE="$PROJECT_DIR/Docs/PERFORMANCE.md"
PROJECT_YAML="$PROJECT_DIR/project.yml"

read_setting() {
  setting="$1"
  awk -v setting="$setting" '
    $1 == setting ":" {
      gsub(/["[:space:]]/, "", $2)
      print $2
      exit
    }
  ' "$PROJECT_YAML"
}

VERSION="$(read_setting MARKETING_VERSION)"
BUILD="$(read_setting CURRENT_PROJECT_VERSION)"
if [[ -z "$VERSION" || -z "$BUILD" ]]; then
  echo "Unable to read version metadata from $PROJECT_YAML" >&2
  exit 1
fi
READINESS="$REPOSITORY_ROOT/Docs/RELEASE_READINESS_${VERSION}.md"

assert_exact_line() {
  file="$1"
  expected="$2"
  if ! grep -Fqx -- "$expected" "$file"; then
    echo "Documentation metadata is stale: $file" >&2
    echo "Expected exact line: $expected" >&2
    exit 1
  fi
}

assert_contains() {
  file="$1"
  expected="$2"
  if ! grep -Fq -- "$expected" "$file"; then
    echo "Documentation metadata is stale: $file" >&2
    echo "Expected text: $expected" >&2
    exit 1
  fi
}

# A release may be described either before publication or after publication.
# Both forms must still name the exact source version/build from project.yml.
assert_contains_either() {
  file="$1"
  first="$2"
  second="$3"
  if ! grep -Fq -- "$first" "$file" && ! grep -Fq -- "$second" "$file"; then
    echo "Documentation metadata is stale: $file" >&2
    echo "Expected text: $first OR $second" >&2
    exit 1
  fi
}

assert_contains_either "$README" "- 当前发布候选：${VERSION}（Build ${BUILD}）" "- 当前稳定版本：${VERSION}（Build ${BUILD}）"
assert_exact_line "$COMPATIBILITY" "- 对照版本：${VERSION}（Build ${BUILD}）"
assert_exact_line "$PERFORMANCE" "- 对照版本：${VERSION}（Build ${BUILD}）"
assert_contains_either "$ROOT_README" "current release candidate is **${VERSION} (Build ${BUILD})**" "latest stable release is **${VERSION} (Build ${BUILD})**"
assert_contains_either "$ROOT_README_ZH" "当前发布候选为 **${VERSION}（Build ${BUILD}）**" "最新稳定版本为 **${VERSION}（Build ${BUILD}）**"
assert_contains "$CHANGELOG" "## [${VERSION}] - "
assert_contains "$NOTICES" "OKVideoMac ${VERSION} (Build ${BUILD})"
assert_exact_line "$PERFORMANCE" "- App 聚合搜索全局并发 20，Node、QuickJS 和标准 Android 分组各最多并发 20 个请求。"
assert_contains "$SOURCE_RELEASE_PROCESS" "OKVideoMac-${VERSION}.dmg"
assert_contains "$SOURCE_RELEASE_PROCESS" "OKVideoMac-${VERSION}-macOS-arm64.zip"
assert_contains "$SOURCE_RELEASE_PROCESS" "OKVideoMac-${VERSION}-build${BUILD}-SOURCE_RELEASE_INDEX.json"
assert_exact_line "$REPOSITORY_ROOT/Docs/RELEASE_NOTES_${VERSION}.md" "# OKVideoMac ${VERSION}（Build ${BUILD}）Release Notes"
assert_contains_either "$README" "目标 tag：\`v${VERSION}\`" "Tag：\`v${VERSION}\`"
assert_contains "$README" "OKVideoMac-${VERSION}-build${BUILD}-SOURCE_RELEASE_INDEX.json"
assert_contains "$COMPATIBILITY" "tag \`v${VERSION}\`"
assert_exact_line "$READINESS" "# OKVideoMac ${VERSION}（Build ${BUILD}）发布就绪记录"
if grep -Fqx -- "- 当前稳定版本：${VERSION}（Build ${BUILD}）" "$README"; then
  assert_exact_line "$REPOSITORY_ROOT/Docs/RELEASE_VALIDATION_${VERSION}.md" "# OKVideoMac ${VERSION}（Build ${BUILD}）正式发布验证记录"
fi

# Compare the provider tables by capability, independent of wording and row order.
PYTHONDONTWRITEBYTECODE=1 python3 - "$ROOT_README" "$ROOT_README_ZH" <<'PY'
from pathlib import Path
import sys

levels = {"Supported": "支持", "Selected": "部分兼容", "Partial": "部分支持", "Experimental": "实验性"}
capabilities = [
    ("Native Xtream", "Native Xtream", "Supported", "direct_source"),
    ("Modern FongMi JavaScript", "新版 FongMi JavaScript", "Selected", "Android Bridge"),
    ("Python Spider", "Python Spider", "Selected", "Android Bridge"),
    ("TVBox/FongMi `lives`", "TVBox/FongMi `lives`", "Selected", "HTTP(S)"),
    ("Dynamic live TV", "动态直播", "Selected", "liveContent"),
    ("Programme catch-up", "节目回放", "Selected", "Xtream"),
    ("Provider timeshift", "Provider 时移", "Selected", "timeshift"),
    ("Parser types 2 / 3", "Parser types 2 / 3", "Experimental", "Android JAR"),
    ("Parser type 4", "Parser type 4", "Selected", "type 0/1"),
]
for language, (path, heading) in enumerate(zip(sys.argv[1:], ("Provider and Spider support", "Provider / Spider 支持"))):
    section = Path(path).read_text(encoding="utf-8").partition("## " + heading + "\n")[2].split("\n## ", 1)[0]
    rows = [[cell.strip() for cell in line.strip("|").split("|")] for line in section.splitlines() if line.startswith("|")]
    for en, zh, level, detail in capabilities:
        label = (en, zh)[language]
        expected = (level, levels[level])[language]
        matches = [row for row in rows if row[0] == label]
        if len(matches) != 1 or len(matches[0]) != 3 or matches[0][1] != expected or detail not in matches[0][2]:
            raise SystemExit(f"{path}: check {label} against COMPATIBILITY.md (expected {expected}, {detail})")
PY

PYTHONDONTWRITEBYTECODE=1 python3 - "$PROJECT_DIR" "$VERSION" "$BUILD" <<'PY'
import pathlib
import plistlib
import re
import sys

root, version, build = sys.argv[1:]
root = pathlib.Path(root)
project = (root / "OKVideoMac.xcodeproj/project.pbxproj").read_text()
for key, expected in (("MARKETING_VERSION", version), ("CURRENT_PROJECT_VERSION", build)):
    values = re.findall(rf"\b{key}\s*=\s*([^;]+);", project)
    if not values or any(value.strip().strip('"') != expected for value in values):
        raise SystemExit(f"Xcode project {key} disagrees with project.yml: {values}")
info = plistlib.loads((root / "Supporting/Info.plist").read_bytes())
for key, expected in (("CFBundleShortVersionString", "$(MARKETING_VERSION)"),
                      ("CFBundleVersion", "$(CURRENT_PROJECT_VERSION)")):
    if info.get(key) != expected:
        raise SystemExit(f"Info.plist must use the shared build setting for {key}")
PY

PYTHONDONTWRITEBYTECODE=1 python3 - "$NATIVE_LOCK" "$VERSION" "$BUILD" <<'PY'
import json
import sys

path, version, build = sys.argv[1:]
with open(path, encoding="utf-8") as source:
    release = json.load(source).get("release")
expected = f"OKVideoMac {version} ({build})"
if release != expected:
    raise SystemExit(f"Native lock release metadata is stale: {release!r}; expected {expected!r}")
PY

STALE_PATTERN='当前尚未成功构建|当前尚无可运行 App|未构建/链接/播放|Swift/App 未经 Xcode 构建'
if grep -En "$STALE_PATTERN" "$README" "$COMPATIBILITY" "$PERFORMANCE"; then
  echo "Current-status documentation contains an obsolete build claim." >&2
  exit 1
fi

for historical_document in \
  "$PROJECT_DIR/Docs/MIGRATION_STATUS.md" \
  "$PROJECT_DIR/Docs/PLAYER_SPIKE.md"; do
  if ! grep -Fq -- '文档类型：历史' "$historical_document"; then
    echo "Historical document is missing its status banner: $historical_document" >&2
    exit 1
  fi
done

echo "Documentation status check passed: ${VERSION} (Build ${BUILD})"
