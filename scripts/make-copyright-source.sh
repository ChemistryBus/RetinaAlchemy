#!/bin/zsh
# make-copyright-source.sh — 生成软著登记用的"源程序鉴别材料"（v2，符合官方要求）
#
# 官方要求：连续前 30 页 + 连续后 30 页（每页 ≥50 行）；总页数不足 60 页
# 则提交全部源程序。程序中出现的软件名称、版本号应与其他申请文件一致。
#
# v2 增强：
#   - 材料头部标注软件全称与版本号（与申请表一致）
#   - 每行行号标记（期刊校样风格，便于核对"每页 ≥50 行"）
#   - 每 50 行一页的页码标记
#
# 用法: ./scripts/make-copyright-source.sh [输出文件]
#       默认输出 docs/copyright/源程序鉴别材料.txt

set -e
cd "$(dirname "$0")/.."
OUT="${1:-docs/copyright/源程序鉴别材料.txt}"
mkdir -p "$(dirname "$OUT")"

SW_NAME="RetinaAlchemy 显示器 HiDPI 解锁软件"
SW_VER="V1.0"
AUTHOR="${2:-【著作权人】}"   # 用法: ./make-copyright-source.sh [输出文件] [著作权人姓名]

# 收集源码（App Swift → C 头/桥接 → CLI 工具，连续完整）
TMP=$(mktemp)
{
  for f in app/Sources/RetinaAlchemy/*.swift \
           app/Sources/RetinaAlchemy/Core/*.swift \
           app/Sources/RetinaAlchemy/UI/*.swift \
           app/Sources/CAVService/include/*.h \
           tools/ra-bridge.m \
           tools/force-edid.m tools/dump-edid.m tools/list-modes.m tools/set-mode.m tools/gen-edid.swift; do
    [ -f "$f" ] || continue
    echo "// ====== $f ======"
    cat "$f"
    echo ""
  done
} > "$TMP"

TOTAL_LINES=$(grep -c "" "$TMP")
LINES_PER_PAGE=50
TOTAL_PAGES=$(( (TOTAL_LINES + LINES_PER_PAGE - 1) / LINES_PER_PAGE ))

# 组装：头部信息 + 正文（总页数 > 60 取前后各 30 页，否则全交）
BODY=$(mktemp)
if [ "$TOTAL_PAGES" -gt 60 ]; then
  {
    head -n $((30 * LINES_PER_PAGE)) "$TMP"
    echo "// ……（中间部分略）……"
    echo ""
    tail -n $((30 * LINES_PER_PAGE)) "$TMP"
  } > "$BODY"
else
  cp "$TMP" "$BODY"
fi
rm "$TMP"

# 输出：头部 + 行号标记 + 页码标记
{
  cat <<HEADER
// ============================================================
// 软件全称：${SW_NAME}
// 版本号：${SW_VER}
// 著作权人：${AUTHOR}
// 鉴别材料：源程序（连续完整提交）
// 开发完成日期：2026-11-08
// 注：行号为核对标记，每 50 行为一页
// ============================================================
HEADER
  awk -v lpp=$LINES_PER_PAGE -v total=$TOTAL_PAGES '
    { printf "%5d| %s\n", NR, $0 }
    NR % lpp == 0 { printf "\n—— 第 %d 页 / 共约 %d 页 ——\n\n", NR/lpp, total }
  ' "$BODY"
} > "$OUT"
rm "$BODY"

FINAL_LINES=$(grep -c "" "$OUT")
echo "✅ 源程序鉴别材料已生成: $OUT"
echo "   软件：${SW_NAME} ${SW_VER}｜源码 ${TOTAL_LINES} 行 ≈ ${TOTAL_PAGES} 页（不足 60 页 → 全部提交）"
echo "   输出含行号标记，共 ${FINAL_LINES} 行。转 PDF 时请保持等宽字体、每页 ≥50 行代码。"

# 同时输出无行号的干净合并版（供 make-copyright-pdf.swift 排版用）
TMP_PATH=$(mktemp)
{
  for f in app/Sources/RetinaAlchemy/*.swift \
           app/Sources/RetinaAlchemy/Core/*.swift \
           app/Sources/RetinaAlchemy/UI/*.swift \
           app/Sources/CAVService/include/*.h \
           tools/ra-bridge.m \
           tools/force-edid.m tools/dump-edid.m tools/list-modes.m tools/set-mode.m tools/gen-edid.swift; do
    [ -f "$f" ] || continue
    echo "// ====== $f ======"
    cat "$f"
    echo ""
  done
} > "$TMP_PATH"
if [ "$TOTAL_PAGES" -gt 60 ]; then
  {
    head -n $((30 * LINES_PER_PAGE)) "$TMP_PATH"
    echo "// ……（中间部分略）……"
    echo ""
    tail -n $((30 * LINES_PER_PAGE)) "$TMP_PATH"
  } > /tmp/ra-source-clean.txt
else
  cp "$TMP_PATH" /tmp/ra-source-clean.txt
fi
rm "$TMP_PATH"
echo "   干净合并版已备: /tmp/ra-source-clean.txt（PDF 排版输入）"
