#!/bin/zsh
# make-public-export.sh — 导出可公开发布的干净副本
#
# 用途：把项目代码导出到一个新目录（不含任何个人/内部内容），
#       在那里 git init 后推送到公开 GitHub 仓库。
# 用法：./scripts/make-public-export.sh /path/to/导出目录
#
# 排除内容说明：
#   HANDOFF.md                      内部交接文档（含个人背景与工作偏好）
#   backups/                        本机显示器 EDID 备份（含显示器序列号）
#   docs/competitive-*.md           内部竞品分析（发布策略不宜公开）
#   docs/copyright/                 软著登记材料（含个人登记计划）
#   build/ / .git / .DS_Store       本地产物

set -e

SRC="$(cd "$(cd "$(dirname "$0")" && pwd)/.." && pwd)"
DST="${1:-$SRC/RetinaAlchemy-public}"

mkdir -p "$DST"
rsync -a --delete --exclude '.git/' \
  --exclude '.git/' \
  --exclude 'build/' \
  --exclude '.DS_Store' \
  --exclude 'HANDOFF.md' \
  --exclude 'backups/' \
  --exclude 'docs/competitive-analysis-*.md' \
  --exclude 'docs/copyright/' \
  --exclude '.private-scan-patterns' \
  --exclude 'default.profraw' \
  --exclude 'ra-bridge.plist' \
  --exclude 'scripts/verify-helper.sh' \
  --exclude '*.profraw' \
  "$SRC/" "$DST/"

# 敏感词扫描：模式存于仓库外不可导出的 .private-scan-patterns（一行一词）
PATTERNS="$SRC/.private-scan-patterns"
if [ -f "$PATTERNS" ]; then
  LEAKS=$(grep -rlFf "$PATTERNS" "$DST" 2>/dev/null || true)
  if [ -n "$LEAKS" ]; then
    echo "⚠️  导出目录中仍发现疑似个人信息，请人工检查："
    echo "$LEAKS"
    exit 1
  fi
fi

echo "✅ 干净副本已导出到: $DST"
echo "后续步骤："
echo "  cd $DST"
echo "  git init && git add -A && git commit -m 'RetinaAlchemy v0.3.0'"
echo "  git remote add origin git@github.com:ChemistryBus/RetinaAlchemy.git"
echo "  git push -u origin main"
