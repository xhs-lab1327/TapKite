// AnswerTable.swift — 回答里的 Markdown 表格
import Cocoa

/// 回答里的表格：真的表格（NSTextTable，只有 TextKit 1 排得出来；回答正文都是 TextKit 1）。
/// NSTextTable 自带的自动布局不看内容、各列平分，所以列宽自己分，而且排版时拿到当时能用的宽度才算：
/// 放得下就按每列内容的宽度（不撑满整行）；放不下时，比平均宽度窄的列保持一行不折，
/// 剩下的宽度按内容多少分给长的列（各列折出来的行数差不多），格子里折行。
final class AnswerTable: NSTextTable {
    /// 每列内容不折行时的宽度（tableParagraphs 量好）
    var natural: [CGFloat] = []
    private let rows: Int
    private var fittedFor: CGFloat = -1
    private var widths: [CGFloat] = []
    /// 用到的格子（弱引用：格子强引用着表格，反过来会循环）
    private let cells = NSHashTable<NSTextTableBlock>.weakObjects()
    static let cellPadX: CGFloat = 7
    static let tablePadX: CGFloat = 3
    /// 长的列最窄（约 4 个字）
    static let minFlexWidth: CGFloat = 56

    init(columns: Int, rows: Int) {
        self.rows = rows
        super.init()
        numberOfColumns = columns
        layoutAlgorithm = .fixedLayoutAlgorithm
        collapsesBorders = true
        backgroundColor = AnswerMarkdown.blockBackground
        setWidth(5, type: .absoluteValueType, for: .margin, edge: .minY)
        setWidth(5, type: .absoluteValueType, for: .margin, edge: .maxY)
        setWidth(Self.tablePadX, type: .absoluteValueType, for: .padding, edge: .minX)
        setWidth(Self.tablePadX, type: .absoluteValueType, for: .padding, edge: .maxX)
        setWidth(4, type: .absoluteValueType, for: .padding, edge: .minY)
        setWidth(4, type: .absoluteValueType, for: .padding, edge: .maxY)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 第 row 行第 column 列的格子；表头下面一条细线，行与行之间更淡的细线
    func cell(row: Int, column: Int) -> NSTextTableBlock {
        let b = NSTextTableBlock(table: self, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        b.setWidth(Self.cellPadX, type: .absoluteValueType, for: .padding, edge: .minX)
        b.setWidth(Self.cellPadX, type: .absoluteValueType, for: .padding, edge: .maxX)
        b.setWidth(4, type: .absoluteValueType, for: .padding, edge: .minY)
        b.setWidth(4, type: .absoluteValueType, for: .padding, edge: .maxY)
        if row == 0 && rows > 1 {
            b.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
            b.setBorderColor(.separatorColor, for: .maxY)
        } else if row < rows - 1 {
            b.setWidth(0.5, type: .absoluteValueType, for: .border, edge: .maxY)
            b.setBorderColor(NSColor.separatorColor.withAlphaComponent(0.5), for: .maxY)
        }
        cells.add(b)
        return b
    }

    override func rect(for block: NSTextTableBlock, layoutAt startingPoint: NSPoint, in rect: NSRect,
                       textContainer: NSTextContainer, characterRange: NSRange) -> NSRect {
        cells.add(block)   // 段落样式被复制过的话，实际排版用的可能是另一份格子
        fit(rect.width)
        if block.startingColumn < widths.count {
            block.setValue(widths[block.startingColumn], type: .absoluteValueType, for: .width)
        }
        return super.rect(for: block, layoutAt: startingPoint, in: rect, textContainer: textContainer, characterRange: characterRange)
    }

    /// 按总宽分列宽，写到所有格子上（固定布局排一格时会读同一行别的格子的宽度，只改这一格会排乱）
    private func fit(_ total: CGFloat) {
        guard total != fittedFor, !natural.isEmpty else { return }
        fittedFor = total
        widths = Self.columnWidths(natural: natural,
                                   available: total - 2 * Self.tablePadX - 2 * Self.cellPadX * CGFloat(natural.count))
        for b in cells.allObjects where b.startingColumn < widths.count {
            b.setValue(widths[b.startingColumn], type: .absoluteValueType, for: .width)
        }
    }

    /// 列宽：放得下按内容。放不下时，窄于平均的列保持内容宽（反复算：去掉它们以后平均会变大），
    /// 其余的按内容宽按比例分剩下的，每列至少 minFlexWidth（内容本来更窄的按内容）；保底挤超了，从宽的列里按比例扣回来
    static func columnWidths(natural: [CGFloat], available: CGFloat) -> [CGFloat] {
        let n = natural.count
        let avail = max(0, available)
        if natural.reduce(0, +) <= avail { return natural }
        var fixed = Set<Int>()
        while true {
            let flex = (0..<n).filter { !fixed.contains($0) }
            guard !flex.isEmpty else { break }
            let fair = (avail - fixed.reduce(0) { $0 + natural[$1] }) / CGFloat(flex.count)
            let small = flex.filter { natural[$0] <= fair }
            if small.isEmpty { break }
            fixed.formUnion(small)
        }
        let flex = (0..<n).filter { !fixed.contains($0) }
        let rest = avail - fixed.reduce(0) { $0 + natural[$1] }
        let flexSum = max(1, flex.reduce(0) { $0 + natural[$1] })
        let floorW = { (i: Int) in min(natural[i], minFlexWidth) }
        var w = natural
        for i in flex { w[i] = max(floorW(i), floor(rest * natural[i] / flexSum)) }
        let over = w.reduce(0, +) - avail
        if over > 0 {
            let give = flex.reduce(0) { $0 + (w[$1] - floorW($1)) }
            if give > 0 { for i in flex { w[i] = max(floorW(i), w[i] - ceil(over * (w[i] - floorW(i)) / give)) } }
        }
        return w
    }
}
