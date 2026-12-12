// make-copyright-pdf.swift — 软著鉴别材料 PDF 生成器（v2：可读字号 + 长行折行续排）
// 用法: swift make-copyright-pdf.swift <input.txt> <output.pdf> <rowsPerPage> <title> [numbered]
//   numbered=1 时左侧边距绘制行号（源程序鉴材）；超长源码行折为续行（续行不带号）；
//   每页固定 rowsPerPage 个显示行（满足"每页不少于 N 行"）。
import Foundation
import CoreText
import CoreGraphics

guard CommandLine.arguments.count >= 5 else {
    print("用法: make-copyright-pdf <input.txt> <output.pdf> <rowsPerPage> <title> [numbered]")
    exit(1)
}
let inputPath = CommandLine.arguments[1]
let outputPath = CommandLine.arguments[2]
let rowsPerPage = Int(CommandLine.arguments[3]) ?? 50
let title = CommandLine.arguments[4]
let numbered = CommandLine.arguments.count > 5 && CommandLine.arguments[5] == "1"
let author = CommandLine.arguments.count > 6 ? CommandLine.arguments[6] : ""

let raw = try! String(contentsOfFile: inputPath, encoding: .utf8)
var lines = raw.components(separatedBy: "\n")
while lines.last == "" { lines.removeLast() }

// ---- 版面（A4）----
let pageW: CGFloat = 595.27, pageH: CGFloat = 841.89
let marginL: CGFloat = 36, marginR: CGFloat = 26
let headerY: CGFloat = pageH - 34
let contentTop = pageH - 54
let contentBottom: CGFloat = 40
let contentH = contentTop - contentBottom
let gutterW: CGFloat = numbered ? 46 : 0
let availW = pageW - marginL - gutterW - marginR

// 字号：源码 9pt / 文档 10.5pt（可读档）
let bodySize: CGFloat = numbered ? 9.0 : 10.5
let font = CTFontCreateWithName("Menlo" as CFString, bodySize, nil)
let gutterFont = CTFontCreateWithName("Menlo" as CFString, bodySize - 1.5, nil)
let gray = CGColor(gray: 0.32, alpha: 1)

func lineWidth(_ s: String, size: CGFloat) -> CGFloat {
    let f = CTFontCreateWithName("Menlo" as CFString, size, nil)
    let attr = NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): f])
    let line = CTLineCreateWithAttributedString(attr)
    return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
}

// ---- 展开为显示行（源码模式：长行折行，续行不带行号）----
struct DisplayRow {
    var text: String
    var lineNumber: Int?
}

var rows: [DisplayRow] = []
if numbered {
    let continuationIndent = "        "
    for (i, line) in lines.enumerated() {
        var rest = line.isEmpty ? " " : line
        var first = true
        while true {
            if lineWidth(rest, size: bodySize) <= availW {
                rows.append(DisplayRow(text: rest, lineNumber: first ? i + 1 : nil))
                break
            }
            var lo = 1, hi = rest.count, cut = 1
            while lo <= hi {
                let mid = (lo + hi) / 2
                let prefix = String(rest.prefix(mid))
                if lineWidth(prefix, size: bodySize) <= availW { cut = mid; lo = mid + 1 }
                else { hi = mid - 1 }
            }
            rows.append(DisplayRow(text: String(rest.prefix(cut)),
                                   lineNumber: first ? i + 1 : nil))
            rest = continuationIndent + String(rest.dropFirst(cut))
            first = false
        }
    }
} else {
    // 文档模式：按宽度手动折行（CJK 记 1，ASCII 记 0.6）
    let unitW = bodySize
    for line in lines {
        if line.isEmpty { rows.append(DisplayRow(text: "", lineNumber: nil)); continue }
        var cur = "", curW: CGFloat = 0
        for ch in line {
            let w: CGFloat = (ch.isASCII && ch != " ") ? unitW * 0.6 : unitW
            if curW + w > availW {
                rows.append(DisplayRow(text: cur, lineNumber: nil))
                cur = String(ch); curW = w
            } else {
                cur.append(ch); curW += w
            }
        }
        rows.append(DisplayRow(text: cur, lineNumber: nil))
    }
}

let totalPages = (rows.count + rowsPerPage - 1) / rowsPerPage

// ---- PDF 上下文 ----
let url = URL(fileURLWithPath: outputPath) as CFURL
var mediaBox = CGRect(x: 0, y: 0, width: pageW, height: pageH)
let ctx = CGContext(url as CFURL, mediaBox: &mediaBox, nil)!
let headerFont = CTFontCreateWithName("Menlo" as CFString, bodySize - 1.5, nil)

func drawString(_ s: String, x: CGFloat, y: CGFloat, font: CTFont, color: CGColor = CGColor(gray: 0, alpha: 1)) {
    let attr = NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color])
    let line = CTLineCreateWithAttributedString(attr)
    ctx.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(line, ctx)
}

func drawRight(_ s: String, rightX: CGFloat, y: CGFloat, font: CTFont, color: CGColor = CGColor(gray: 0, alpha: 1)) {
    let attr = NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color])
    let line = CTLineCreateWithAttributedString(attr)
    let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    ctx.textPosition = CGPoint(x: rightX - w, y: y)
    CTLineDraw(line, ctx)
}

let lineH = contentH / CGFloat(rowsPerPage)

for (pi, chunk) in stride(from: 0, to: max(rows.count, 1), by: rowsPerPage).enumerated() {
    ctx.beginPDFPage(nil)
    let headerText = author.isEmpty ? title : "著作权人：\(author)　·　\(title)"
    drawString(headerText, x: marginL + gutterW, y: headerY, font: headerFont, color: gray)
    drawRight("第 \(pi + 1) 页 / 共 \(totalPages) 页", rightX: pageW - marginR, y: headerY, font: headerFont, color: gray)

    let end = min(chunk + rowsPerPage, rows.count)
    for (i, idx) in (chunk..<end).enumerated() {
        let y = contentTop - CGFloat(i + 1) * lineH + lineH * 0.2
        if numbered, let num = rows[idx].lineNumber {
            drawRight(String(num), rightX: marginL + gutterW - 8, y: y, font: gutterFont, color: gray)
        }
        drawString(rows[idx].text, x: marginL + gutterW, y: y, font: font)
    }
    ctx.endPDFPage()
}
ctx.closePDF()
print("✅ PDF 已生成: \(outputPath)（\(totalPages) 页，每页 \(rowsPerPage) 行，字号 \(bodySize)pt\(numbered ? "，侧边行号（续行不带号）" : "")）")
