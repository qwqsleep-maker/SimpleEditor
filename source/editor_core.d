module editor_core;

import std.algorithm : max, min;
import std.array : replace, split;
import std.utf : encode;

enum MENU_HEIGHT = 1;
enum BOTTOM_BAR_HEIGHT = 2;
enum SCROLLBAR_WIDTH = 1;

struct Position
{
    size_t row;
    size_t col;
}

struct Selection
{
    bool active;
    Position anchor;
    Position cursor;
}

struct EditorState
{
    string filename;
    string[] lines;
    size_t cursorRow;
    size_t cursorCol;
    size_t rowOffset;
    size_t colOffset;
    bool dirty;
    bool wordWrap;
    string statusMessage;
    Selection selection;
}

struct ScreenPoint
{
    bool onText;
    bool onLineNumber;
    bool onStatus;
    size_t row;
    size_t col;
}

struct VisualSegment
{
    bool exists;
    size_t row;
    size_t startByte;
    size_t startDisplayCol;
}

string[] splitLines(string text)
{
    if (!text.length)
        return [""];

    auto normalized = text.replace("\r\n", "\n").replace("\r", "\n");
    auto lines = normalized.split("\n");
    if (lines.length && lines[$ - 1].length == 0)
        lines = lines[0 .. $ - 1];
    return lines.length ? lines : [""];
}

void insertTextInBuffer(ref string[] lines, ref size_t row, ref size_t col, string text)
{
    auto line = lines[row];
    col = clampToCharBoundary(line, col);
    lines[row] = line[0 .. col] ~ text ~ line[col .. $];
    col += text.length;
}

void insertNewlineInBuffer(ref string[] lines, ref size_t row, ref size_t col)
{
    auto line = lines[row];
    col = clampToCharBoundary(line, col);
    auto left = line[0 .. col];
    auto right = line[col .. $];
    lines[row] = left;
    lines = lines[0 .. row + 1] ~ right ~ lines[row + 1 .. $];
    ++row;
    col = 0;
}

bool backspaceInBuffer(ref string[] lines, ref size_t row, ref size_t col)
{
    if (col > 0)
    {
        auto line = lines[row];
        col = clampToCharBoundary(line, col);
        auto previous = previousCharBoundary(line, col);
        lines[row] = line[0 .. previous] ~ line[col .. $];
        col = previous;
        return true;
    }

    if (row == 0)
        return false;

    auto previousLength = lines[row - 1].length;
    lines[row - 1] ~= lines[row];
    lines = lines[0 .. row] ~ lines[row + 1 .. $];
    --row;
    col = previousLength;
    return true;
}

bool deleteInBuffer(ref string[] lines, ref size_t row, ref size_t col)
{
    auto line = lines[row];
    col = clampToCharBoundary(line, col);
    if (col < line.length)
    {
        auto next = nextCharBoundary(line, col);
        lines[row] = line[0 .. col] ~ line[next .. $];
        return true;
    }

    if (row + 1 >= lines.length)
        return false;

    lines[row] ~= lines[row + 1];
    lines = lines[0 .. row + 1] ~ lines[row + 2 .. $];
    return true;
}

ScreenPoint mapEditorScreenPointCore(
    int x,
    int y,
    int screenHeight,
    size_t gutterWidth,
    size_t textWidth,
    string[] lines,
    size_t rowOffset,
    size_t colOffset)
{
    if (y < MENU_HEIGHT)
    {
        ScreenPoint menuPoint;
        menuPoint.onStatus = true;
        return menuPoint;
    }

    auto textRows = max(1, screenHeight - MENU_HEIGHT - BOTTOM_BAR_HEIGHT);
    auto editorY = y - MENU_HEIGHT;

    ScreenPoint point;
    if (editorY >= textRows)
    {
        point.onStatus = true;
        return point;
    }

    point.row = min(lines.length - 1, rowOffset + cast(size_t) max(0, editorY));
    if (x < gutterWidth)
    {
        point.onLineNumber = true;
        point.col = 0;
        return point;
    }
    if (x >= cast(int)(gutterWidth + textWidth))
    {
        point.onStatus = true;
        return point;
    }

    // 鼠标 x 是显示列，cursorCol 仍是 UTF-8 字节偏移。
    point.onText = true;
    auto rawDisplayCol = colOffset + cast(size_t) max(0, x - cast(int) gutterWidth);
    point.col = byteOffsetForDisplayColumn(lines[point.row], rawDisplayCol);
    return point;
}

ScreenPoint mapWrappedEditorScreenPointCore(
    int x,
    int y,
    int screenHeight,
    size_t gutterWidth,
    string[] lines,
    size_t visualRowOffset,
    size_t textWidth)
{
    if (y < MENU_HEIGHT)
    {
        ScreenPoint menuPoint;
        menuPoint.onStatus = true;
        return menuPoint;
    }

    auto textRows = max(1, screenHeight - MENU_HEIGHT - BOTTOM_BAR_HEIGHT);
    auto editorY = y - MENU_HEIGHT;

    ScreenPoint point;
    if (editorY >= textRows)
    {
        point.onStatus = true;
        return point;
    }

    auto segment = visualSegmentForRow(lines, visualRowOffset + cast(size_t) max(0, editorY), textWidth);
    if (!segment.exists)
    {
        point.onStatus = true;
        return point;
    }

    point.row = segment.row;
    if (x < gutterWidth)
    {
        point.onLineNumber = true;
        point.col = 0;
        return point;
    }
    if (x >= cast(int)(gutterWidth + textWidth))
    {
        point.onStatus = true;
        return point;
    }

    // 软换行下，同一个文件行会被切成多个显示列分段。
    point.onText = true;
    auto rawDisplayCol = segment.startDisplayCol + cast(size_t) max(0, x - cast(int) gutterWidth);
    point.col = byteOffsetForDisplayColumn(lines[point.row], rawDisplayCol);
    return point;
}

size_t visualLineCount(string line, size_t textWidth)
{
    return wrapSegmentsForLine(line, textWidth).length;
}

size_t totalVisualRows(string[] lines, size_t textWidth)
{
    size_t total;
    foreach (line; lines)
        total += visualLineCount(line, textWidth);
    return max(cast(size_t) 1, total);
}

size_t visualRowForPosition(string[] lines, size_t row, size_t col, size_t textWidth)
{
    textWidth = max(cast(size_t) 1, textWidth);
    row = min(row, lines.length - 1);
    size_t visualRow;
    foreach (i; 0 .. row)
        visualRow += visualLineCount(lines[i], textWidth);

    col = clampToCharBoundary(lines[row], min(col, lines[row].length));
    auto segments = wrapSegmentsForLine(lines[row], textWidth);
    foreach (i, segment; segments)
    {
        auto nextStart = i + 1 < segments.length ? segments[i + 1].startByte : lines[row].length + 1;
        if (col < nextStart)
            return visualRow + i;
    }
    return visualRow + segments.length - 1;
}

VisualSegment visualSegmentForRow(string[] lines, size_t visualRow, size_t textWidth)
{
    textWidth = max(cast(size_t) 1, textWidth);
    foreach (row, line; lines)
    {
        auto segments = wrapSegmentsForLine(line, textWidth);
        if (visualRow < segments.length)
        {
            auto segment = segments[visualRow];
            segment.row = row;
            segment.exists = true;
            return segment;
        }
        visualRow -= segments.length;
    }

    return VisualSegment(false, 0, 0, 0);
}

VisualSegment[] wrapSegmentsForLine(string line, size_t textWidth)
{
    textWidth = max(cast(size_t) 1, textWidth);
    VisualSegment[] segments = [VisualSegment(true, 0, 0, 0)];
    if (!line.length)
        return segments;

    size_t segmentDisplayStart;
    size_t usedColumns;
    size_t i;
    while (i < line.length)
    {
        auto next = nextCharBoundary(line, i);
        auto charWidth = cast(size_t) max(1, displayWidth(firstDchar(line[i .. next])));
        // 宽字符即使超过文本区宽度，也单独成段，避免极窄窗口下被跳过。
        if (usedColumns > 0 && usedColumns + charWidth > textWidth)
        {
            segments ~= VisualSegment(true, 0, i, segmentDisplayStart + usedColumns);
            segmentDisplayStart += usedColumns;
            usedColumns = 0;
        }
        usedColumns += charWidth;
        i = next;
    }

    return segments;
}

string utf8FromDchar(dchar ch)
{
    char[4] buffer;
    auto length = encode(buffer, ch);
    return buffer[0 .. length].idup;
}

private bool isUtf8Continuation(char ch)
{
    return (cast(ubyte) ch & 0xC0) == 0x80;
}

size_t clampToCharBoundary(string text, size_t offset)
{
    offset = min(offset, text.length);
    while (offset > 0 && offset < text.length && isUtf8Continuation(text[offset]))
        --offset;
    return offset;
}

size_t previousCharBoundary(string text, size_t offset)
{
    offset = clampToCharBoundary(text, offset);
    if (offset == 0)
        return 0;
    --offset;
    while (offset > 0 && isUtf8Continuation(text[offset]))
        --offset;
    return offset;
}

size_t nextCharBoundary(string text, size_t offset)
{
    offset = clampToCharBoundary(text, offset);
    if (offset >= text.length)
        return text.length;
    ++offset;
    while (offset < text.length && isUtf8Continuation(text[offset]))
        ++offset;
    return offset;
}

string removePreviousUtf8Char(string text)
{
    if (!text.length)
        return text;
    auto end = clampToCharBoundary(text, text.length);
    auto start = previousCharBoundary(text, end);
    return text[0 .. start] ~ text[end .. $];
}

dchar firstDchar(string text)
{
    foreach (dchar ch; text)
        return ch;
    return 0;
}

size_t displayColumnOfByte(string text, size_t offset)
{
    offset = clampToCharBoundary(text, offset);
    size_t column;
    foreach (i, dchar ch; text)
    {
        if (i >= offset)
            break;
        column += displayWidth(ch);
    }
    return column;
}

size_t byteOffsetForDisplayColumn(string text, size_t targetColumn)
{
    size_t column;
    foreach (i, dchar ch; text)
    {
        auto width = cast(size_t) displayWidth(ch);
        if (targetColumn <= column)
            return i;
        if (targetColumn < column + width)
            return i;
        column += width;
    }
    return text.length;
}

bool isSelected(Selection selection, size_t row, size_t col)
{
    if (!selection.active)
        return false;

    auto a = selection.anchor;
    auto b = selection.cursor;
    if (positionLess(b, a))
    {
        auto tmp = a;
        a = b;
        b = tmp;
    }

    auto p = Position(row, col);
    return !positionLess(p, a) && positionLess(p, b);
}

bool positionLess(Position a, Position b)
{
    return a.row < b.row || (a.row == b.row && a.col < b.col);
}

int displayWidth(string text)
{
    int width;
    foreach (dchar ch; text)
        width += displayWidth(ch);
    return width;
}

int displayWidth(dchar ch)
{
    if (ch == '\t')
        return 4;
    if (ch < 32)
        return 0;
    if (ch < 128)
        return 1;
    return isWideDisplayChar(ch) ? 2 : 1;
}

private bool isWideDisplayChar(dchar ch)
{
    return
        (ch >= 0x1100 && ch <= 0x115F) ||
        (ch >= 0x2329 && ch <= 0x232A) ||
        (ch >= 0x2E80 && ch <= 0xA4CF) ||
        (ch >= 0xAC00 && ch <= 0xD7A3) ||
        (ch >= 0xF900 && ch <= 0xFAFF) ||
        (ch >= 0xFE10 && ch <= 0xFE19) ||
        (ch >= 0xFE30 && ch <= 0xFE6F) ||
        (ch >= 0xFF00 && ch <= 0xFF60) ||
        (ch >= 0xFFE0 && ch <= 0xFFE6) ||
        (ch >= 0x20000 && ch <= 0x3FFFD);
}

unittest
{
    auto lines = splitLines("a\r\nb\n");
    assert(lines == ["a", "b"]);

    string[] buffer = [""];
    size_t row;
    size_t col;
    insertTextInBuffer(buffer, row, col, "abc");
    assert(buffer == ["abc"] && row == 0 && col == 3);
    insertNewlineInBuffer(buffer, row, col);
    insertTextInBuffer(buffer, row, col, "d");
    assert(buffer == ["abc", "d"] && row == 1 && col == 1);
    assert(backspaceInBuffer(buffer, row, col));
    assert(buffer == ["abc", ""] && row == 1 && col == 0);
    assert(backspaceInBuffer(buffer, row, col));
    assert(buffer == ["abc"] && row == 0 && col == 3);
    assert(deleteInBuffer(buffer, row, col) == false);

    buffer = [""];
    row = 0;
    col = 0;
    auto ni = "\u4F60";
    auto hao = "\u597D";
    auto nihao = ni ~ hao;
    insertTextInBuffer(buffer, row, col, ni);
    insertTextInBuffer(buffer, row, col, hao);
    assert(buffer[0] == nihao);
    assert(col == nihao.length);
    assert(previousCharBoundary(buffer[0], col) == ni.length);
    assert(nextCharBoundary(buffer[0], 0) == ni.length);
    assert(backspaceInBuffer(buffer, row, col));
    assert(buffer[0] == ni && col == ni.length);
    col = 0;
    assert(deleteInBuffer(buffer, row, col));
    assert(buffer[0] == "" && col == 0);
    assert(removePreviousUtf8Char("a" ~ ni) == "a");
    assert(displayWidth("a" ~ ni ~ "b") == 4);
    assert(displayColumnOfByte("a" ~ ni ~ "b", ("a" ~ ni).length) == 3);
    assert(byteOffsetForDisplayColumn("a" ~ ni ~ "b", 2) == 1);
    assert(byteOffsetForDisplayColumn("a" ~ ni ~ "b", 3) == ("a" ~ ni).length);

    auto point = mapEditorScreenPointCore(7, 3, 20, 4, 15, ["alpha", "beta", "gamma"], 1, 2);
    assert(point.onText && point.row == 2 && point.col == 5);
    point = mapEditorScreenPointCore(1, 1, 20, 4, 15, ["alpha"], 0, 0);
    assert(point.onLineNumber && point.row == 0 && point.col == 0);
    point = mapEditorScreenPointCore(79, 1, 20, 4, 10, ["alpha"], 0, 0);
    assert(point.onStatus);
    point = mapEditorScreenPointCore(5, 1, 20, 4, 15, ["a" ~ ni ~ "b"], 0, 0);
    assert(point.onText && point.col == 1);
    point = mapEditorScreenPointCore(7, 1, 20, 4, 15, ["a" ~ ni ~ "b"], 0, 0);
    assert(point.onText && point.col == ("a" ~ ni).length);
    point = mapWrappedEditorScreenPointCore(5, 99, 20, 4, ["abcdef"], 0, 3);
    assert(point.onStatus && !point.onText);

    assert(visualLineCount("abcdef", 3) == 2);
    assert(visualLineCount("", 3) == 1);
    assert(totalVisualRows(["abcdef", "x"], 3) == 3);
    assert(visualRowForPosition(["abcdef"], 0, 4, 3) == 1);
    auto segment = visualSegmentForRow(["abcdef", "x"], 1, 3);
    assert(segment.exists && segment.row == 0 && segment.startDisplayCol == 3 && segment.startByte == 3);
    segment = visualSegmentForRow(["abc"], 3, 10);
    assert(!segment.exists);
    auto wrapped = wrapSegmentsForLine(ni, 1);
    assert(wrapped.length == 1 && wrapped[0].startByte == 0);
    wrapped = wrapSegmentsForLine("a" ~ ni ~ "b", 1);
    assert(wrapped.length == 3);
    assert(wrapped[0].startByte == 0);
    assert(wrapped[1].startByte == 1);
    assert(wrapped[2].startByte == ("a" ~ ni).length);
    point = mapWrappedEditorScreenPointCore(5, 1, 20, 4, ["abcdef"], 1, 3);
    assert(point.onText && point.row == 0 && point.col == 4);
    point = mapWrappedEditorScreenPointCore(5, 2, 20, 4, ["abc"], 3, 10);
    assert(point.onStatus && !point.onText);

    auto sel = Selection(true, Position(0, 2), Position(1, 3));
    assert(isSelected(sel, 0, 2));
    assert(isSelected(sel, 1, 2));
    assert(!isSelected(sel, 1, 3));
}
