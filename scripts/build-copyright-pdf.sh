#!/bin/zsh
# build-copyright-pdf.sh <著作权人姓名> — 一键生成两份软著鉴别材料 PDF
set -e
cd "$(dirname "$0")/.."
AUTHOR="${1:?用法: build-copyright-pdf.sh 著作权人姓名}"
cd "$(pwd)"

# 1) 源程序：重出 txt（带署名头部）+ 干净版 + PDF
./scripts/make-copyright-source.sh "docs/copyright/源程序鉴别材料.txt" "$AUTHOR" >/dev/null
swift scripts/make-copyright-pdf.swift /tmp/ra-source-clean.txt \
  "docs/copyright/源程序鉴别材料.pdf" 50 \
  "RetinaAlchemy 显示器 HiDPI 解锁软件 V1.0 — 源程序鉴别材料" 1 "$AUTHOR" | tail -1

# 2) 说明书：署名占位替换为真实姓名 → 干净版 → PDF
python3 - "$AUTHOR" <<'PY_EOF'
import sys
author = sys.argv[1]
lines = []
for line in open('docs/copyright/软件说明书-draft.md'):
    if line.startswith('>'):
        continue
    line = line.replace('**著作权人**：【填写你的姓名，与申请表一致】',
                        f'**著作权人**：{author}')
    lines.append(line.rstrip('\n'))
out = []
for line in lines:
    l = line.replace('**', '')
    if l.startswith('#'):
        l = '【' + l.lstrip('# ') + '】'
    out.append(l)
open('/tmp/ra-doc-clean.txt', 'w').write('\n'.join(out))
PY_EOF
swift scripts/make-copyright-pdf.swift /tmp/ra-doc-clean.txt \
  "docs/copyright/软件说明书.pdf" 30 \
  "RetinaAlchemy 显示器 HiDPI 解锁软件 V1.0 — 软件说明书" 0 "$AUTHOR" | tail -1

echo "✅ 两份 PDF 已按署名「$AUTHOR」重新生成于 docs/copyright/"
