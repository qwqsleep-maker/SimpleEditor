module editor_render;

import editor_core;
import highlight;

import std.algorithm : canFind, max;
import std.array : Appender, appender, array, join, split;
import std.conv : to;
static import std.file;
import std.process : environment;
import std.range : repeat;
import std.string : format;

struct RenderDebugInfo
{
    int width;
    int height;
    int cursorX;
    int cursorY;
    size_t rowOffset;
    size_t colOffset;
    bool wordWrap;
    string filename;
    StatusBarDebug status;
}

struct StatusBarDebug
{
    string left;
    string right;
    string formatted;
    int contentWidth;
}

string styleFor(HighlightKind kind, bool selected, bool isCurrentLine)
{
    if (selected)
        return "\x1b[30;47m";

    return baseRowStyle(isCurrentLine) ~ foregroundFor(kind);
}

string baseRowStyle(bool isCurrentLine)
{
    return isCurrentLine ? "\x1b[49m\x1b[48;5;236m" : "\x1b[49m";
}

string foregroundFor(HighlightKind kind)
{
    final switch (kind)
    {
        case HighlightKind.keyword: return "\x1b[38;5;81m";
        case HighlightKind.typeName: return "\x1b[38;5;111m";
        case HighlightKind.builtin: return "\x1b[38;5;179m";
        case HighlightKind.stringLiteral: return "\x1b[38;5;114m";
        case HighlightKind.stringDelimiter: return "\x1b[38;5;151m";
        case HighlightKind.escapeSequence: return "\x1b[38;5;229m";
        case HighlightKind.number: return "\x1b[38;5;215m";
        case HighlightKind.comment: return "\x1b[38;5;244m";
        case HighlightKind.todo: return "\x1b[38;5;16m\x1b[48;5;220m";
        case HighlightKind.functionName: return "\x1b[38;5;117m";
        case HighlightKind.annotation: return "\x1b[38;5;205m";
        case HighlightKind.constant: return "\x1b[38;5;207m";
        case HighlightKind.macroName: return "\x1b[38;5;214m";
        case HighlightKind.operator: return "\x1b[38;5;250m";
        case HighlightKind.preprocessor: return "\x1b[38;5;177m";
        case HighlightKind.bracket0: return "\x1b[38;5;220m";
        case HighlightKind.bracket1: return "\x1b[38;5;81m";
        case HighlightKind.bracket2: return "\x1b[38;5;213m";
        case HighlightKind.bracket3: return "\x1b[38;5;114m";
        case HighlightKind.bracket4: return "\x1b[38;5;208m";
        case HighlightKind.bracket5: return "\x1b[38;5;147m";
        case HighlightKind.normal: return "\x1b[39m";
    }
}

string escapeVisibleChar(string bytes, dchar ch)
{
    if (ch == '\t')
        return "    ";
    return bytes;
}

string fitToWidthVisible(string text, int width)
{
    if (width <= 0)
        return "";

    auto buffer = appender!string();
    int used;
    foreach (dchar ch; text)
    {
        auto charWidth = displayWidth(ch);
        if (used + charWidth > width)
            break;
        buffer.put(ch);
        used += charWidth;
    }

    if (used < width)
        buffer.put(repeat(" ", width - used).array.join(""));
    return buffer.data;
}

string formatStatusBar(string left, string right, int width)
{
    if (width <= 0)
        return "";

    auto rightWidth = displayWidth(right);
    if (rightWidth >= width)
        return fitToWidthVisible(right, width);

    auto leftWidth = max(0, width - rightWidth - 1);
    auto leftPart = fitToWidthVisible(left, leftWidth);
    auto spaces = max(1, width - displayWidth(leftPart) - rightWidth);
    return leftPart ~ repeat(" ", spaces).array.join("") ~ right;
}

void clearToEol(ref Appender!string buffer)
{
    buffer.put("\x1b[0K");
}

bool shouldClearToEol(int renderedColumns, int textWidth)
{
    return renderedColumns < textWidth;
}

int bottomBarContentWidth(int width)
{
    return max(1, width - SCROLLBAR_WIDTH);
}

string bottomBarRightPadding(int width)
{
    if (width <= SCROLLBAR_WIDTH)
        return "";
    return repeat(" ", SCROLLBAR_WIDTH).array.join("");
}

string cursorTo(int x, int y)
{
    return format("\x1b[%d;%dH", y + 1, x + 1);
}

void dumpRenderIfEnabled(string vtBuffer, RenderDebugInfo info)
{
    if (environment.get("DEDIT_RENDER_DUMP") != "1")
        return;

    auto snapshot = renderDebugSnapshot(vtBuffer, info);
    std.file.write("dedit-render-dump.txt", snapshot);
}

string renderDebugSnapshot(string vtBuffer, RenderDebugInfo info)
{
    auto grid = renderDebugGrid(vtBuffer, info.width, info.height);
    auto output = appender!string();
    output.put(format(
        "size=%dx%d cursor=(%d,%d) rowOffset=%d colOffset=%d wordWrap=%s file=%s\n",
        info.width,
        info.height,
        info.cursorX,
        info.cursorY,
        info.rowOffset,
        info.colOffset,
        info.wordWrap ? "true" : "false",
        info.filename.length ? info.filename : "[No Name]"));
    output.put("\nSTATUS_DEBUG\n");
    output.put(format("statusContentWidth=%d\n", info.status.contentWidth));
    output.put(format("statusExpectedLine=%d messageExpectedLine=%d\n", max(1, info.height - 1), info.height));
    output.put(format("statusLeft(width=%d)=%s\n", displayWidth(info.status.left), info.status.left));
    output.put(format("statusRight(width=%d)=%s\n", displayWidth(info.status.right), info.status.right));
    output.put(format("statusFormatted(width=%d)=%s\n", displayWidth(info.status.formatted), info.status.formatted));
    output.put("\nSCREEN\n");
    foreach (i, line; grid)
        output.put(format("%02d|%s|\n", i + 1, line));

    output.put("\nLAST_LINES (editor-last/status/message)\n");
    auto start = grid.length > 3 ? grid.length - 3 : 0;
    foreach (i; start .. grid.length)
        output.put(format("%02d|%s|\n", i + 1, grid[i]));
    output.put("COL ");
    foreach (i; 1 .. info.width + 1)
        output.put(to!string(i % 10));
    output.put("\n");
    return output.data;
}

string[] renderDebugGrid(string vtBuffer, int width, int height)
{
    width = max(1, width);
    height = max(1, height);
    auto grid = new char[][](height, width);
    foreach (row; 0 .. height)
        foreach (col; 0 .. width)
            grid[row][col] = ' ';

    int x;
    int y;
    size_t i;
    while (i < vtBuffer.length)
    {
        auto ch = vtBuffer[i];
        if (ch == '\x1b' && i + 1 < vtBuffer.length && vtBuffer[i + 1] == '[')
        {
            i = consumeCsi(vtBuffer, i + 2, x, y);
            continue;
        }
        if (ch == '\r')
        {
            x = 0;
            ++i;
            continue;
        }
        if (ch == '\n')
        {
            y = max(0, y + 1);
            if (y >= height)
                y = height - 1;
            ++i;
            continue;
        }
        if (cast(ubyte) ch < 32)
        {
            ++i;
            continue;
        }

        auto next = nextCharBoundary(vtBuffer, i);
        auto visible = firstDchar(vtBuffer[i .. next]);
        if (y >= 0 && y < height && x >= 0 && x < width)
            grid[y][x] = visible < 128 ? cast(char) visible : '?';
        x = max(0, x + max(1, displayWidth(visible)));
        if (x >= width)
            x = width - 1;
        i = next;
    }

    string[] lines;
    foreach (row; grid)
        lines ~= row.idup;
    return lines;
}

private size_t consumeCsi(string text, size_t start, ref int x, ref int y)
{
    size_t i = start;
    while (i < text.length && !isCsiFinal(text[i]))
        ++i;
    if (i >= text.length)
        return text.length;

    auto command = text[i];
    auto params = text[start .. i];
    if (command == 'H' || command == 'f')
    {
        auto row = 1;
        auto col = 1;
        parseCursorPosition(params, row, col);
        y = max(0, row - 1);
        x = max(0, col - 1);
    }
    return i + 1;
}

private bool isCsiFinal(char ch)
{
    return ch >= '@' && ch <= '~';
}

private void parseCursorPosition(string params, ref int row, ref int col)
{
    if (!params.length)
        return;
    auto parts = params.split(";");
    if (parts.length > 0 && parts[0].length)
        row = to!int(parts[0]);
    if (parts.length > 1 && parts[1].length)
        col = to!int(parts[1]);
}

unittest
{
    assert(styleFor(HighlightKind.normal, false, false).canFind("\x1b[49m"));
    assert(styleFor(HighlightKind.keyword, false, true).canFind("\x1b[48;5;236m"));
    assert(styleFor(HighlightKind.normal, true, false) == "\x1b[30;47m");
    assert(!shouldClearToEol(3, 3));
    assert(!shouldClearToEol(2, 1));
    assert(shouldClearToEol(2, 3));
    assert(bottomBarContentWidth(80) == 79);
    assert(bottomBarContentWidth(1) == 1);
    assert(displayWidth(fitToWidthVisible("abc", bottomBarContentWidth(4))) == 3);
    assert(formatStatusBar(" demo.d", "Ln 1, Col 1", 30).canFind("demo.d"));
    assert(formatStatusBar(" demo.d", "Ln 1, Col 1", 30).canFind("Ln 1, Col 1"));
    assert(formatStatusBar(" very-long-file-name-that-would-hide-position.d", "Ln 7, Col 9", 20).canFind("Ln 7, Col 9"));
    assert(formatStatusBar(" abc", "Ln 12, Col 34", 8) == "Ln 12, C");
    assert(formatStatusBar(" abc", "Ln 1", 1).length == 1);
    assert(cursorTo(0, 28) == "\x1b[29;1H");
    assert(cursorTo(0, 29) == "\x1b[30;1H");
    auto debugGrid = renderDebugGrid("\x1b[2;5HHi", 10, 4);
    assert(debugGrid[1][4 .. 6] == "Hi");
    debugGrid = renderDebugGrid("A\r\nB", 4, 3);
    assert(debugGrid[0][0] == 'A' && debugGrid[1][0] == 'B');
    debugGrid = renderDebugGrid("\x1b[31mR\x1b[0m", 4, 2);
    assert(debugGrid[0][0] == 'R' && !debugGrid[0].canFind("[31m"));
    debugGrid = renderDebugGrid("\x1b[10;10HX", 3, 2);
    assert(!debugGrid[0].canFind("X") && !debugGrid[1].canFind("X"));
    auto snapshot = renderDebugSnapshot(
        "\x1b[2;1HOK",
        RenderDebugInfo(4, 2, 1, 1, 0, 0, false, "demo.d",
            StatusBarDebug(" left", "Ln 1, Col 1", " left Ln 1, Col 1", 20)));
    assert(snapshot.canFind("size=4x2") && snapshot.canFind("LAST_LINES"));
    assert(snapshot.canFind("STATUS_DEBUG") && snapshot.canFind("statusRight"));
    assert(snapshot.canFind("statusFormatted"));
}
