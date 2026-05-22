module editor;

import highlight;
import terminal;

import std.algorithm : canFind, max, min, sort;
import std.array : Appender, appender, array, join, split, replace;
import std.conv : to;
import std.file : SpanMode, dirEntries, exists, readText;
static import std.file;
import std.path : absolutePath, baseName, buildNormalizedPath, buildPath, dirName;
import std.process : environment;
import std.range : repeat;
import std.stdio;
import std.string : format, indexOf, representation, stripRight;
import std.uni : toLower;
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

struct ScrollbarMetrics
{
    bool visible;
    int x;
    int y;
    int height;
    int thumbTop;
    int thumbHeight;
    size_t totalRows;
    size_t viewportRows;
    size_t maxOffset;
}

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

enum MenuId
{
    none,
    file,
    edit,
    search,
    help
}

struct MenuItem
{
    string label;
    string action;
    int x;
    int y;
    int width;
}

struct MenuState
{
    MenuId active;
    MenuItem[] items;
}

struct OverlayState
{
    bool active;
    string kind;
    string directory;
    string[] entries;
    size_t offset;
    string pendingOpen;
    string inputText;
    string pendingAction;
    string confirmMessage;
}

struct Rect
{
    int x;
    int y;
    int width;
    int height;
}

final class Editor
{
    private Terminal terminal;
    private bool quitArmed;
    private bool requestedExit;
    private MenuState menu;
    private OverlayState overlay;
    private LanguageSpec[] syntaxSpecs;
    private StatusBarDebug lastStatusDebug;
    private bool scrollbarDragActive;
    private int scrollbarDragGrabOffset;
    EditorState state;

    this(string filename)
    {
        terminal = new Terminal();
        syntaxSpecs = loadSyntaxSpecs("syntax");
        state.filename = filename;
        state.lines = [""];
        state.statusMessage = "Ctrl+S 保存 | Ctrl+F 搜索 | Ctrl+Q 退出";

        if (filename.length)
            openFile(filename);
    }

    int run()
    {
        terminal.enter();
        scope (exit) terminal.restore();

        bool running = true;
        while (running)
        {
            refreshScreen();
            auto event = terminal.readEvent();

            final switch (event.kind)
            {
                case InputKind.key:
                    running = handleKey(event.key);
                    break;
                case InputKind.mouse:
                    handleMouse(event.mouse);
                    break;
                case InputKind.resize:
                    ensureCursorVisible();
                    break;
            }

            if (requestedExit)
                running = false;
        }

        return 0;
    }

    private void openFile(string filename)
    {
        if (!exists(filename))
        {
            state.filename = filename;
            state.lines = [""];
            resetView();
            state.statusMessage = "新文件: " ~ filename;
            return;
        }

        auto text = readText(filename);
        state.filename = filename;
        state.lines = splitLines(text);
        if (state.lines.length == 0)
            state.lines = [""];
        resetView();
        state.dirty = false;
        state.statusMessage = "已打开 " ~ filename;
    }

    private bool handleKey(KeyEvent key)
    {
        if (overlay.active)
        {
            handleOverlayKey(key);
            return true;
        }

        if (menu.active != MenuId.none)
        {
            if (key.code == KeyCode.escape)
                closeMenu();
            return true;
        }

        final switch (key.code)
        {
            case KeyCode.ctrlQ:
                requestQuit();
                return !requestedExit;

            case KeyCode.ctrlS:
                saveFile();
                break;

            case KeyCode.ctrlF:
                promptSearch();
                break;

            case KeyCode.arrowLeft:
            case KeyCode.arrowRight:
            case KeyCode.arrowUp:
            case KeyCode.arrowDown:
            case KeyCode.pageUp:
            case KeyCode.pageDown:
            case KeyCode.home:
            case KeyCode.end:
                moveCursor(key.code);
                clearSelection();
                break;

            case KeyCode.backspace:
                backspace();
                break;

            case KeyCode.deleteKey:
                deleteAtCursor();
                break;

            case KeyCode.enter:
                insertNewline();
                break;

            case KeyCode.tab:
                insertText("    ");
                break;

            case KeyCode.character:
                insertText(utf8FromDchar(key.ch));
                break;

            case KeyCode.escape:
            case KeyCode.unknown:
                break;
        }

        quitArmed = false;
        ensureCursorVisible();
        return true;
    }

    private void handleMouse(MouseEvent mouse)
    {
        if (overlay.active)
        {
            handleOverlayMouse(mouse);
            return;
        }

        if (mouse.kind == MouseKind.click && mouse.leftDown)
        {
            auto menuId = hitTestMenuBar(mouse.x, mouse.y);
            if (menuId != MenuId.none)
            {
                toggleMenu(menuId);
                return;
            }

            auto action = hitTestDropdown(menu.items, mouse.x, mouse.y);
            if (action.length)
            {
                closeMenu();
                executeMenuAction(action);
                return;
            }

            closeMenu();
        }

        if (mouse.kind == MouseKind.wheel)
        {
            scrollbarDragActive = false;
            scroll(mouse.wheel * 3);
            ensureCursorInViewAfterScroll();
            return;
        }

        if ((mouse.kind == MouseKind.click || mouse.kind == MouseKind.drag) && mouse.leftDown)
        {
            auto size = terminal.size();
            auto metrics = currentScrollbarMetrics(size.width, size.height);
            if (isScrollbarHit(metrics, mouse.x, mouse.y))
            {
                handleScrollbarMouse(mouse, metrics);
                return;
            }
        }
        else if (mouse.kind == MouseKind.click && !mouse.leftDown)
        {
            scrollbarDragActive = false;
        }

        auto point = mapScreenPoint(mouse.x, mouse.y);
        if (point.onStatus)
            return;

        if (mouse.kind == MouseKind.click)
        {
            if (!mouse.leftDown)
                return;

            scrollbarDragActive = false;
            moveCursorTo(point.row, point.col);
            clearSelection();
            return;
        }

        if (mouse.kind == MouseKind.drag && mouse.leftDown)
        {
            scrollbarDragActive = false;
            // 拖拽时用首次位置作为锚点，后续移动只更新另一端，渲染层负责规范化范围。
            if (!state.selection.active)
            {
                state.selection.active = true;
                state.selection.anchor = Position(state.cursorRow, state.cursorCol);
            }
            moveCursorTo(point.row, point.col);
            state.selection.cursor = Position(state.cursorRow, state.cursorCol);
        }
    }

    private void toggleMenu(MenuId id)
    {
        if (menu.active == id)
        {
            closeMenu();
            return;
        }

        menu.active = id;
        menu.items = dropdownItems(id);
        decorateMenuItems();
    }

    private void handleScrollbarMouse(MouseEvent mouse, ScrollbarMetrics metrics)
    {
        if (mouse.kind == MouseKind.click)
        {
            scrollbarDragActive = true;
            scrollbarDragGrabOffset = thumbGrabOffset(metrics, mouse.y);
        }
        else if (!scrollbarDragActive)
        {
            scrollbarDragActive = true;
            scrollbarDragGrabOffset = 0;
        }

        state.rowOffset = offsetForScrollbarY(metrics, mouse.y - scrollbarDragGrabOffset);
        ensureCursorInViewAfterScroll();
    }

    private void closeMenu()
    {
        menu.active = MenuId.none;
        menu.items = [];
    }

    private void executeMenuAction(string action)
    {
        switch (action)
        {
            case "new":
                newFile();
                break;
            case "open":
                openDirectoryOverlay();
                break;
            case "save":
                saveFile();
                break;
            case "save-as":
                saveFileAs();
                break;
            case "quit":
                requestQuit();
                break;
            case "clear-selection":
                clearSelection();
                state.statusMessage = "已清除选择";
                break;
            case "delete-char":
                deleteAtCursor();
                break;
            case "line-start":
                state.cursorCol = 0;
                ensureCursorVisible();
                break;
            case "line-end":
                state.cursorCol = currentLine.length;
                ensureCursorVisible();
                break;
            case "toggle-word-wrap":
                toggleWordWrap();
                break;
            case "find":
                promptSearch();
                break;
            case "help":
                openHelpOverlay();
                break;
            default:
                break;
        }
    }

    private void decorateMenuItems()
    {
        foreach (ref item; menu.items)
        {
            if (item.action == "toggle-word-wrap")
                item.label = (state.wordWrap ? "[x] " : "[ ] ") ~ "自动换行";
        }
    }

    private void toggleWordWrap()
    {
        state.wordWrap = !state.wordWrap;
        state.rowOffset = 0;
        state.colOffset = 0;
        ensureCursorVisible();
        state.statusMessage = state.wordWrap ? "已开启自动换行" : "已关闭自动换行";
    }

    private void newFile()
    {
        if (state.dirty)
        {
            openUnsavedConfirm("new", "当前文件有未保存修改，是否先保存？");
            return;
        }

        performNewFile();
    }

    private void performNewFile()
    {
        state.filename = "";
        state.lines = [""];
        state.dirty = false;
        resetView();
        state.statusMessage = "新建空文件";
    }

    private void requestQuit()
    {
        if (state.dirty)
        {
            openUnsavedConfirm("quit", "当前文件有未保存修改，退出前是否保存？");
            return;
        }

        requestedExit = true;
    }

    private void openUnsavedConfirm(string action, string message)
    {
        overlay.active = true;
        overlay.kind = "confirm";
        overlay.directory = "";
        overlay.entries = [];
        overlay.offset = 0;
        overlay.pendingOpen = "";
        overlay.inputText = "";
        overlay.pendingAction = action;
        overlay.confirmMessage = message;
        state.statusMessage = "请选择：保存 / 不保存 / 取消";
    }

    private void openDirectoryOverlay()
    {
        auto directory = absolutePath(std.file.getcwd());
        loadDirectoryOverlay(directory);
    }

    private void loadDirectoryOverlay(string directory)
    {
        try
        {
            overlay.active = true;
            overlay.kind = "open";
            overlay.directory = buildNormalizedPath(directory);
            overlay.entries = buildDirectoryEntries(overlay.directory);
            overlay.offset = 0;
            overlay.pendingOpen = "";
            overlay.inputText = "";
            overlay.pendingAction = "";
            overlay.confirmMessage = "";
            state.statusMessage = "点击目录进入，点击文件打开，Esc 关闭";
        }
        catch (Exception ex)
        {
            overlay.active = false;
            state.statusMessage = "无法读取目录: " ~ ex.msg;
        }
    }

    private void openHelpOverlay()
    {
        overlay.active = true;
        overlay.kind = "help";
        overlay.directory = "";
        overlay.offset = 0;
        overlay.pendingOpen = "";
        overlay.inputText = "";
        overlay.pendingAction = "";
        overlay.confirmMessage = "";
        overlay.entries = [
            "dedit - D 语言终端代码编辑器",
            "",
            "Ctrl+S 保存文件",
            "Ctrl+F 搜索文本",
            "Ctrl+Q 退出",
            "鼠标点击定位光标",
            "鼠标拖拽高亮选择",
            "鼠标滚轮滚动编辑区或文件列表",
            "",
            "Esc 关闭菜单或弹窗"
        ];
    }

    private void openSaveAsOverlay()
    {
        auto directory = state.filename.length
            ? dirName(absolutePath(state.filename))
            : absolutePath(std.file.getcwd());
        auto defaultName = state.filename.length ? baseName(state.filename) : "";
        loadSaveAsOverlay(directory, defaultName);
    }

    private void loadSaveAsOverlay(string directory, string inputText)
    {
        try
        {
            overlay.active = true;
            overlay.kind = "save-as";
            overlay.directory = buildNormalizedPath(directory);
            overlay.entries = buildDirectoryEntries(overlay.directory);
            overlay.offset = 0;
            overlay.pendingOpen = "";
            overlay.inputText = inputText;
            overlay.confirmMessage = "";
            state.statusMessage = "输入文件名后回车保存，点击文件可填入文件名";
        }
        catch (Exception ex)
        {
            overlay.active = false;
            state.statusMessage = "无法读取目录: " ~ ex.msg;
        }
    }

    private void handleOverlayKey(KeyEvent key)
    {
        if (key.code == KeyCode.escape)
        {
            overlay.active = false;
            overlay.pendingOpen = "";
            overlay.inputText = "";
            overlay.pendingAction = "";
            overlay.confirmMessage = "";
            state.statusMessage = "";
            return;
        }

        if (overlay.kind == "confirm")
            return;

        if (overlay.kind == "open" || overlay.kind == "save-as")
        {
            if (key.code == KeyCode.arrowUp)
                scrollOverlay(-1);
            else if (key.code == KeyCode.arrowDown)
                scrollOverlay(1);
            else if (key.code == KeyCode.pageUp)
                scrollOverlay(-10);
            else if (key.code == KeyCode.pageDown)
                scrollOverlay(10);
            else if (overlay.kind == "save-as")
                handleSaveAsKey(key);
        }
    }

    private void handleSaveAsKey(KeyEvent key)
    {
        final switch (key.code)
        {
            case KeyCode.enter:
                submitSaveAsOverlay();
                break;
            case KeyCode.backspace:
                if (overlay.inputText.length)
                    overlay.inputText = removePreviousUtf8Char(overlay.inputText);
                break;
            case KeyCode.character:
                if (key.ch >= 32)
                    overlay.inputText ~= utf8FromDchar(key.ch);
                break;
            case KeyCode.tab:
                break;
            case KeyCode.ctrlS:
            case KeyCode.ctrlQ:
            case KeyCode.ctrlF:
            case KeyCode.arrowLeft:
            case KeyCode.arrowRight:
            case KeyCode.arrowUp:
            case KeyCode.arrowDown:
            case KeyCode.pageUp:
            case KeyCode.pageDown:
            case KeyCode.home:
            case KeyCode.end:
            case KeyCode.deleteKey:
            case KeyCode.escape:
            case KeyCode.unknown:
                break;
        }
    }

    private void handleOverlayMouse(MouseEvent mouse)
    {
        auto size = terminal.size();
        auto rect = overlayRect(size.width, size.height);

        if (mouse.kind == MouseKind.wheel)
        {
            if (overlay.kind == "open" || overlay.kind == "save-as")
                scrollOverlay(mouse.wheel * 3);
            return;
        }

        if (mouse.kind != MouseKind.click || !mouse.leftDown)
            return;

        if (mouse.x < rect.x || mouse.x >= rect.x + rect.width ||
            mouse.y < rect.y || mouse.y >= rect.y + rect.height)
        {
            overlay.active = false;
            overlay.inputText = "";
            overlay.pendingAction = "";
            overlay.confirmMessage = "";
            return;
        }

        if (overlay.kind == "confirm")
        {
            auto choice = hitTestConfirmButton(confirmButtons(rect), mouse.x, mouse.y);
            if (choice.length)
                handleConfirmChoice(choice);
            return;
        }

        auto listTop = rect.y + 2;
        auto listHeight = overlayListHeight(overlay.kind, rect.height);
        if (mouse.y < listTop || mouse.y >= listTop + listHeight)
            return;

        auto index = overlay.offset + cast(size_t)(mouse.y - listTop);
        activateOverlayEntry(index);
    }

    private void activateOverlayEntry(size_t index)
    {
        if (index >= overlay.entries.length)
            return;

        if (overlay.kind == "help")
            return;

        auto entry = overlay.entries[index];
        string target;
        if (entry == "../")
            target = dirName(overlay.directory);
        else
        {
            auto name = entry;
            if (name.length && name[$ - 1] == '/')
                name = name[0 .. $ - 1];
            target = buildPath(overlay.directory, name);
        }

        try
        {
            if (entry == "../" || (entry.length && entry[$ - 1] == '/'))
            {
                if (overlay.kind == "save-as")
                    loadSaveAsOverlay(target, overlay.inputText);
                else
                    loadDirectoryOverlay(target);
                return;
            }

            if (overlay.kind == "save-as")
            {
                overlay.inputText = baseName(target);
                state.statusMessage = "已填入文件名，按 Enter 保存";
                return;
            }

            if (state.dirty)
            {
                openUnsavedConfirm("open:" ~ target, "当前文件有未保存修改，打开其他文件前是否保存？");
                return;
            }

            openFile(target);
            overlay.active = false;
            overlay.pendingOpen = "";
            overlay.inputText = "";
        }
        catch (Exception ex)
        {
            state.statusMessage = "打开失败: " ~ ex.msg;
        }
    }

    private void handleConfirmChoice(string choice)
    {
        switch (choice)
        {
            case "save":
                if (state.filename.length)
                    saveToPath(state.filename);
                else
                    openSaveAsOverlay();
                break;

            case "discard":
            {
                auto action = overlay.pendingAction;
                state.dirty = false;
                performPendingAction(action);
                break;
            }

            case "cancel":
                clearOverlay();
                state.statusMessage = "已取消";
                break;

            default:
                break;
        }
    }

    private void performPendingAction(string action)
    {
        clearOverlay();

        if (action == "new")
        {
            performNewFile();
            return;
        }

        if (action == "quit")
        {
            requestedExit = true;
            return;
        }

        if (isOpenAction(action))
        {
            openFile(openActionPath(action));
            return;
        }
    }

    private void clearOverlay()
    {
        overlay.active = false;
        overlay.kind = "";
        overlay.directory = "";
        overlay.entries = [];
        overlay.offset = 0;
        overlay.pendingOpen = "";
        overlay.inputText = "";
        overlay.pendingAction = "";
        overlay.confirmMessage = "";
    }

    private void scrollOverlay(int delta)
    {
        auto size = terminal.size();
        auto rect = overlayRect(size.width, size.height);
        auto listHeight = cast(size_t) overlayListHeight(overlay.kind, rect.height);
        overlay.offset = clampScrollOffset(overlay.offset, overlay.entries.length, listHeight, delta);
    }

    private void saveFile()
    {
        if (!state.filename.length)
        {
            saveFileAs();
            return;
        }

        saveToPath(state.filename);
    }

    private void saveFileAs()
    {
        overlay.pendingAction = "";
        openSaveAsOverlay();
    }

    private void submitSaveAsOverlay()
    {
        if (!overlay.inputText.length)
        {
            state.statusMessage = "请输入文件名";
            return;
        }

        auto filename = saveAsTargetPath(overlay.directory, overlay.inputText);
        if (saveToPath(filename))
        {
            overlay.active = false;
            overlay.inputText = "";
        }
    }

    private bool saveToPath(string filename)
    {
        try
        {
            std.file.write(filename, state.lines.join("\n"));
            state.filename = filename;
            state.dirty = false;
            quitArmed = false;
            state.statusMessage = "已保存 " ~ state.filename;
            if (overlay.pendingAction.length)
                performPendingAction(overlay.pendingAction);
            return true;
        }
        catch (Exception ex)
        {
            state.statusMessage = "保存失败: " ~ ex.msg;
            return false;
        }
    }

    private void promptSearch()
    {
        auto query = prompt("搜索: ");
        if (!query.length)
            return;

        auto found = findNext(query);
        if (found.active)
        {
            state.selection = found;
            state.cursorRow = found.cursor.row;
            state.cursorCol = found.cursor.col;
            state.statusMessage = "找到: " ~ query;
        }
        else
        {
            state.statusMessage = "未找到: " ~ query;
        }

        ensureCursorVisible();
    }

    private string prompt(string label)
    {
        string value;
        while (true)
        {
            state.statusMessage = label ~ value;
            refreshScreen();
            auto event = terminal.readEvent();
            if (event.kind != InputKind.key)
                continue;

            auto key = event.key;
            if (key.code == KeyCode.enter)
                return value;
            if (key.code == KeyCode.escape)
            {
                state.statusMessage = "";
                return "";
            }
            if (key.code == KeyCode.backspace && value.length)
            {
                value = removePreviousUtf8Char(value);
                continue;
            }
            if (key.code == KeyCode.character && key.ch >= 32)
                value ~= utf8FromDchar(key.ch);
        }
    }

    private Selection findNext(string query)
    {
        auto needle = asciiLower(query);
        if (!needle.length)
            return Selection.init;

        foreach (offset; 0 .. state.lines.length)
        {
            auto row = (state.cursorRow + offset) % state.lines.length;
            auto haystack = asciiLower(state.lines[row]);
            ptrdiff_t start = offset == 0 ? cast(ptrdiff_t) state.cursorCol : 0;
            auto pos = indexOf(haystack[start .. $], needle);
            if (pos >= 0)
            {
                auto col = cast(size_t)(start + pos);
                return Selection(true, Position(row, col), Position(row, col + query.length));
            }
        }

        return Selection.init;
    }

    private void moveCursor(KeyCode code)
    {
        switch (code)
        {
            case KeyCode.arrowLeft:
                if (state.cursorCol > 0)
                    state.cursorCol = previousCharBoundary(currentLine, state.cursorCol);
                else if (state.cursorRow > 0)
                {
                    --state.cursorRow;
                    state.cursorCol = currentLine.length;
                }
                break;

            case KeyCode.arrowRight:
                if (state.cursorCol < currentLine.length)
                    state.cursorCol = nextCharBoundary(currentLine, state.cursorCol);
                else if (state.cursorRow + 1 < state.lines.length)
                {
                    ++state.cursorRow;
                    state.cursorCol = 0;
                }
                break;

            case KeyCode.arrowUp:
                if (state.wordWrap)
                    moveWrappedCursorVertically(-1);
                else
                {
                    if (state.cursorRow > 0)
                        --state.cursorRow;
                    clampCursorCol();
                }
                break;

            case KeyCode.arrowDown:
                if (state.wordWrap)
                    moveWrappedCursorVertically(1);
                else
                {
                    if (state.cursorRow + 1 < state.lines.length)
                        ++state.cursorRow;
                    clampCursorCol();
                }
                break;

            case KeyCode.pageUp:
                if (state.wordWrap)
                    moveWrappedCursorVertically(-cast(int) visibleTextRows);
                else
                {
                    state.cursorRow = state.cursorRow > visibleTextRows
                        ? state.cursorRow - visibleTextRows
                        : 0;
                    clampCursorCol();
                }
                break;

            case KeyCode.pageDown:
                if (state.wordWrap)
                    moveWrappedCursorVertically(cast(int) visibleTextRows);
                else
                {
                    state.cursorRow = min(state.lines.length - 1, state.cursorRow + visibleTextRows);
                    clampCursorCol();
                }
                break;

            case KeyCode.home:
                state.cursorCol = 0;
                break;

            case KeyCode.end:
                state.cursorCol = currentLine.length;
                break;

            default:
                break;
        }
    }

    private void moveWrappedCursorVertically(int delta)
    {
        auto textWidth = wrapTextWidth();
        auto currentVisualRow = visualRowForPosition(state.lines, state.cursorRow, state.cursorCol, textWidth);
        auto targetVisualRow = delta < 0
            ? (currentVisualRow > cast(size_t)(-delta) ? currentVisualRow - cast(size_t)(-delta) : 0)
            : min(totalVisualRows(state.lines, textWidth) - 1, currentVisualRow + cast(size_t) delta);

        auto cursorDisplayCol = displayColumnOfByte(currentLine, state.cursorCol);
        auto desiredInSegment = cursorDisplayCol % textWidth;
        auto segment = visualSegmentForRow(state.lines, targetVisualRow, textWidth);
        state.cursorRow = segment.row;
        state.cursorCol = byteOffsetForDisplayColumn(state.lines[state.cursorRow], segment.startDisplayCol + desiredInSegment);
        clampCursorCol();
    }

    private void moveCursorTo(size_t row, size_t col)
    {
        state.cursorRow = min(row, state.lines.length - 1);
        state.cursorCol = min(col, state.lines[state.cursorRow].length);
        ensureCursorVisible();
    }

    private void insertText(string text)
    {
        insertTextInBuffer(state.lines, state.cursorRow, state.cursorCol, text);
        markDirty();
    }

    private void insertNewline()
    {
        insertNewlineInBuffer(state.lines, state.cursorRow, state.cursorCol);
        markDirty();
    }

    private void backspace()
    {
        if (backspaceInBuffer(state.lines, state.cursorRow, state.cursorCol))
            markDirty();
    }

    private void deleteAtCursor()
    {
        if (deleteInBuffer(state.lines, state.cursorRow, state.cursorCol))
            markDirty();
    }

    private void refreshScreen()
    {
        auto size = terminal.size();
        auto buffer = appender!string();
        buffer.put("\x1b[?25l\x1b[H");

        drawMenuBar(buffer, size.width);

        auto rows = editorRows(size.height);
        foreach (screenRow; 0 .. rows)
        {
            if (state.wordWrap)
            {
                auto textWidth = editorTextWidth(size.width);
                auto segment = visualSegmentForRow(state.lines, state.rowOffset + screenRow, cast(size_t) textWidth);
                if (segment.exists)
                    drawEditorRow(buffer, cast(int) screenRow, segment.row, size.width, segment);
                else
                    drawEmptyEditorRow(buffer);
            }
            else
            {
                auto fileRow = state.rowOffset + screenRow;
                auto segment = VisualSegment(fileRow < state.lines.length, fileRow, 0, state.colOffset);
                drawEditorRow(buffer, cast(int) screenRow, fileRow, size.width, segment);
            }
        }
        drawScrollbar(buffer, currentScrollbarMetrics(size.width, size.height));

        auto statusY = MENU_HEIGHT + rows;
        drawStatusBar(buffer, size.width, statusY);
        drawMessageBar(buffer, size.width, statusY + 1);
        drawDropdown(buffer, size.width);
        drawOverlay(buffer, size.width, size.height);

        auto textStart = gutterWidth();
        auto cursorDisplayCol = displayColumnOfByte(currentLine, state.cursorCol);
        int cursorY;
        int cursorX;
        if (state.wordWrap)
        {
            auto textWidth = cast(size_t) editorTextWidth(size.width);
            auto visualRow = visualRowForPosition(state.lines, state.cursorRow, state.cursorCol, textWidth);
            auto segment = visualSegmentForRow(state.lines, visualRow, textWidth);
            auto segmentStart = segment.exists ? segment.startDisplayCol : 0;
            cursorY = cast(int)(visualRow - state.rowOffset) + MENU_HEIGHT + 1;
            cursorX = cast(int)(cursorDisplayCol - segmentStart + textStart) + 1;
        }
        else
        {
            cursorY = cast(int)(state.cursorRow - state.rowOffset) + MENU_HEIGHT + 1;
            cursorX = cast(int)(cursorDisplayCol - state.colOffset + textStart) + 1;
        }
        cursorY = max(1, min(size.height - 1, cursorY));
        cursorX = max(1, min(size.width, cursorX));
        buffer.put(format("\x1b[%d;%dH\x1b[?25h", cursorY, cursorX));

        dumpRenderIfEnabled(buffer.data, RenderDebugInfo(
            size.width,
            size.height,
            cursorX,
            cursorY,
            state.rowOffset,
            state.colOffset,
            state.wordWrap,
            state.filename,
            lastStatusDebug));
        terminal.write(buffer.data);
    }

    private void drawEmptyEditorRow(ref Appender!string buffer)
    {
        buffer.put("\x1b[0m\x1b[2m~");
        clearToEol(buffer);
        buffer.put("\r\n");
    }

    private void drawMenuBar(ref Appender!string buffer, int width)
    {
        buffer.put("\x1b[0m\x1b[48;5;238m\x1b[37m");
        buffer.put(fitToWidthVisible(" 文件  编辑  搜索  帮助", width));
        buffer.put("\x1b[0m\r\n");
    }

    private void drawEditorRow(
        ref Appender!string buffer,
        int screenRow,
        size_t fileRow,
        int width,
        VisualSegment segment)
    {
        auto textStart = gutterWidth();
        auto textWidth = editorTextWidth(width);
        auto isCurrentLine = fileRow == state.cursorRow;

        buffer.put("\x1b[0m");
        if (!segment.exists || fileRow >= state.lines.length)
        {
            drawEmptyEditorRow(buffer);
            return;
        }

        auto numberText = segment.startDisplayCol == 0 ? to!string(fileRow + 1) : "|";
        auto number = format("%*s ", textStart - 1, numberText);
        buffer.put("\x1b[90m");
        buffer.put(number[0 .. min(number.length, cast(size_t) width)]);

        buffer.put(baseRowStyle(isCurrentLine));

        auto line = state.lines[fileRow];
        auto spans = highlightLine(line, detectLanguage(state.filename, syntaxSpecs));
        auto visibleStart = state.wordWrap ? segment.startByte : byteOffsetForDisplayColumn(line, segment.startDisplayCol);
        auto renderedColumns = drawHighlightedText(buffer, line, spans, fileRow, visibleStart, cast(int) textWidth, isCurrentLine);

        buffer.put(baseRowStyle(isCurrentLine));
        if (shouldClearToEol(renderedColumns, cast(int) textWidth))
            clearToEol(buffer);
        buffer.put("\x1b[0m\r\n");
    }

    private void drawScrollbar(ref Appender!string buffer, ScrollbarMetrics metrics)
    {
        if (!metrics.visible)
            return;

        foreach (row; 0 .. metrics.height)
        {
            auto y = metrics.y + row;
            auto isThumb = y >= metrics.thumbTop && y < metrics.thumbTop + metrics.thumbHeight;
            auto style = isThumb ? "\x1b[0m\x1b[48;5;245m\x1b[37m" : "\x1b[0m\x1b[38;5;238m";
            // 滚动条只有 1 列，轨道用 ASCII，避免 box drawing 字符在某些终端里宽度异常。
            auto glyph = isThumb ? "█" : "|";
            drawAt(buffer, metrics.x, y, style ~ glyph ~ "\x1b[0m");
        }
    }

    private int drawHighlightedText(
        ref Appender!string buffer,
        string line,
        HighlightSpan[] spans,
        size_t row,
        size_t start,
        int maxColumns,
        bool isCurrentLine)
    {
        return drawHighlightedTextCore(
            buffer, line, spans, state.selection, row, start, maxColumns, isCurrentLine);
    }

    private static int drawHighlightedTextCore(
        ref Appender!string buffer,
        string line,
        HighlightSpan[] spans,
        Selection selection,
        size_t row,
        size_t start,
        int maxColumns,
        bool isCurrentLine)
    {
        HighlightKind lastKind = HighlightKind.normal;
        bool lastSelected = false;
        buffer.put(styleFor(lastKind, false, isCurrentLine));

        size_t i = start;
        int usedColumns;
        while (i < line.length && usedColumns < maxColumns)
        {
            auto next = nextCharBoundary(line, i);
            auto ch = firstDchar(line[i .. next]);
            auto width = displayWidth(ch);
            if (usedColumns > 0 && usedColumns + width > maxColumns)
                break;

            auto kind = highlightAt(spans, i);
            auto selected = isSelected(selection, row, i);
            if (kind != lastKind || selected != lastSelected)
            {
                buffer.put(styleFor(kind, selected, isCurrentLine));
                lastKind = kind;
                lastSelected = selected;
            }
            buffer.put(escapeVisibleChar(line[i .. next], ch));
            usedColumns += width;
            i = next;
        }
        return usedColumns;
    }

    private void drawStatusBar(ref Appender!string buffer, int width, int y)
    {
        auto contentWidth = bottomBarContentWidth(width);
        auto name = state.filename.length ? baseName(state.filename) : "[No Name]";
        auto dirty = state.dirty ? " [+]" : "";
        auto left = format(" %s%s", name, dirty);
        auto right = format("Ln %d, Col %d", state.cursorRow + 1, displayColumnOfByte(currentLine, state.cursorCol) + 1);
        auto formatted = formatStatusBar(left, right, contentWidth);
        lastStatusDebug = StatusBarDebug(left, right, formatted, contentWidth);
        buffer.put(cursorTo(0, y));
        buffer.put("\x1b[0m\x1b[7m");
        buffer.put(formatted);
        buffer.put(bottomBarRightPadding(width));
        buffer.put("\x1b[0m\r\n");
    }

    private void drawMessageBar(ref Appender!string buffer, int width, int y)
    {
        auto contentWidth = bottomBarContentWidth(width);
        buffer.put(cursorTo(0, y));
        buffer.put("\x1b[0m");
        buffer.put(fitToWidthVisible(" " ~ state.statusMessage, contentWidth));
        buffer.put(bottomBarRightPadding(width));
    }

    private void drawDropdown(ref Appender!string buffer, int width)
    {
        if (menu.active == MenuId.none)
            return;

        foreach (item; menu.items)
        {
            if (item.y < 0 || item.y >= terminal.size().height)
                continue;
            buffer.put(format("\x1b[%d;%dH", item.y + 1, item.x + 1));
            buffer.put("\x1b[0m\x1b[48;5;250m\x1b[30m");
            buffer.put(fitToWidthVisible(" " ~ item.label, item.width));
            buffer.put("\x1b[0m");
        }
    }

    private void drawOverlay(ref Appender!string buffer, int width, int height)
    {
        if (!overlay.active)
            return;

        auto rect = overlayRect(width, height);
        string title;
        if (overlay.kind == "open")
            title = " 打开文件: " ~ overlay.directory;
        else if (overlay.kind == "save-as")
            title = " 另存为: " ~ overlay.directory;
        else if (overlay.kind == "confirm")
            title = " 未保存修改";
        else
            title = " 帮助";

        drawAt(buffer, rect.x, rect.y, "\x1b[0m\x1b[48;5;235m\x1b[37m" ~
            "+" ~ repeat("-", max(0, rect.width - 2)).array.join("") ~ "+");
        drawAt(buffer, rect.x, rect.y + 1, "\x1b[48;5;235m\x1b[37m|" ~
            fitToWidthVisible(title, rect.width - 2) ~ "|");

        if (overlay.kind == "confirm")
        {
            drawConfirmOverlay(buffer, rect);
            return;
        }

        auto listTop = rect.y + 2;
        auto listHeight = overlayListHeight(overlay.kind, rect.height);
        foreach (i; 0 .. listHeight)
        {
            auto index = overlay.offset + cast(size_t) i;
            auto text = index < overlay.entries.length ? overlay.entries[index] : "";
            auto selected = overlay.kind == "open" && text.length && text == overlay.pendingOpen;
            auto color = selected ? "\x1b[48;5;179m\x1b[30m" : "\x1b[48;5;236m\x1b[37m";
            drawAt(buffer, rect.x, listTop + i, color ~ "|" ~
                fitToWidthVisible(" " ~ text, rect.width - 2) ~ "|");
        }

        if (overlay.kind == "save-as")
        {
            auto input = " 文件名: " ~ overlay.inputText ~ "_";
            drawAt(buffer, rect.x, rect.y + rect.height - 3, "\x1b[48;5;238m\x1b[37m|" ~
                fitToWidthVisible(input, rect.width - 2) ~ "|");
        }

        auto hint = overlayHint(overlay.kind);
        drawAt(buffer, rect.x, rect.y + rect.height - 2, "\x1b[48;5;235m\x1b[37m|" ~
            fitToWidthVisible(hint, rect.width - 2) ~ "|");
        drawAt(buffer, rect.x, rect.y + rect.height - 1, "\x1b[48;5;235m\x1b[37m" ~
            "+" ~ repeat("-", max(0, rect.width - 2)).array.join("") ~ "+\x1b[0m");
    }

    private void drawConfirmOverlay(ref Appender!string buffer, Rect rect)
    {
        foreach (i; 2 .. rect.height - 1)
        {
            drawAt(buffer, rect.x, rect.y + i, "\x1b[48;5;236m\x1b[37m|" ~
                fitToWidthVisible("", rect.width - 2) ~ "|");
        }

        drawAt(buffer, rect.x, rect.y + 3, "\x1b[48;5;236m\x1b[37m|" ~
            fitToWidthVisible(" " ~ overlay.confirmMessage, rect.width - 2) ~ "|");

        foreach (button; confirmButtons(rect))
        {
            drawAt(buffer, button.x, button.y, "\x1b[48;5;250m\x1b[30m" ~
                fitToWidthVisible(" " ~ button.label, button.width) ~ "\x1b[0m");
        }

        drawAt(buffer, rect.x, rect.y + rect.height - 2, "\x1b[48;5;235m\x1b[37m|" ~
            fitToWidthVisible(" Esc 取消", rect.width - 2) ~ "|");
        drawAt(buffer, rect.x, rect.y + rect.height - 1, "\x1b[48;5;235m\x1b[37m" ~
            "+" ~ repeat("-", max(0, rect.width - 2)).array.join("") ~ "+\x1b[0m");
    }

    private void drawAt(ref Appender!string buffer, int x, int y, string text)
    {
        buffer.put(format("\x1b[%d;%dH%s", y + 1, x + 1, text));
    }

    private ScreenPoint mapScreenPoint(int x, int y)
    {
        auto size = terminal.size();
        auto textWidth = editorTextWidth(size.width);
        if (state.wordWrap)
        {
            return mapWrappedEditorScreenPointCore(
                x, y, size.height, gutterWidth(), state.lines,
                state.rowOffset, cast(size_t) textWidth);
        }
        return mapEditorScreenPointCore(
            x, y, size.height, gutterWidth(), cast(size_t) textWidth, state.lines,
            state.rowOffset, state.colOffset);
    }

    private ScrollbarMetrics currentScrollbarMetrics(int screenWidth, int screenHeight)
    {
        auto viewportRows = cast(size_t) editorRows(screenHeight);
        auto textWidth = cast(size_t) editorTextWidth(screenWidth);
        auto totalRows = state.wordWrap ? totalVisualRows(state.lines, textWidth) : max(cast(size_t) 1, state.lines.length);
        return scrollbarMetrics(totalRows, viewportRows, state.rowOffset, screenWidth, screenHeight);
    }

    private void scroll(int delta)
    {
        auto size = terminal.size();
        auto metrics = currentScrollbarMetrics(size.width, size.height);
        if (state.wordWrap)
        {
            if (delta < 0)
            {
                auto up = cast(size_t)(-delta);
                state.rowOffset = state.rowOffset > up ? state.rowOffset - up : 0;
            }
            else
            {
                state.rowOffset = min(metrics.maxOffset, state.rowOffset + cast(size_t) delta);
            }
            return;
        }

        if (delta < 0)
        {
            auto up = cast(size_t)(-delta);
            state.rowOffset = state.rowOffset > up ? state.rowOffset - up : 0;
        }
        else
        {
            state.rowOffset = min(metrics.maxOffset, state.rowOffset + cast(size_t) delta);
        }
    }

    private void ensureCursorVisible()
    {
        auto size = terminal.size();
        auto rows = cast(size_t) editorRows(size.height);
        auto textWidth = cast(size_t) editorTextWidth(size.width);
        auto cursorDisplayCol = displayColumnOfByte(currentLine, state.cursorCol);

        if (state.wordWrap)
        {
            auto visualRow = visualRowForPosition(state.lines, state.cursorRow, state.cursorCol, textWidth);
            if (visualRow < state.rowOffset)
                state.rowOffset = visualRow;
            if (visualRow >= state.rowOffset + rows)
                state.rowOffset = visualRow - rows + 1;
            state.colOffset = 0;
            return;
        }

        if (state.cursorRow < state.rowOffset)
            state.rowOffset = state.cursorRow;
        if (state.cursorRow >= state.rowOffset + rows)
            state.rowOffset = state.cursorRow - rows + 1;

        if (cursorDisplayCol < state.colOffset)
            state.colOffset = cursorDisplayCol;
        if (cursorDisplayCol >= state.colOffset + textWidth)
            state.colOffset = cursorDisplayCol - textWidth + 1;
    }

    private void ensureCursorInViewAfterScroll()
    {
        if (state.wordWrap)
        {
            auto size = terminal.size();
            auto rows = cast(size_t) editorRows(size.height);
            auto textWidth = cast(size_t) editorTextWidth(size.width);
            auto cursorVisualRow = visualRowForPosition(state.lines, state.cursorRow, state.cursorCol, textWidth);
            if (cursorVisualRow < state.rowOffset)
            {
                auto segment = visualSegmentForRow(state.lines, state.rowOffset, textWidth);
                state.cursorRow = segment.row;
                state.cursorCol = byteOffsetForDisplayColumn(state.lines[state.cursorRow], segment.startDisplayCol);
            }
            else if (cursorVisualRow >= state.rowOffset + rows)
            {
                auto segment = visualSegmentForRow(state.lines, state.rowOffset + rows - 1, textWidth);
                state.cursorRow = segment.row;
                state.cursorCol = byteOffsetForDisplayColumn(state.lines[state.cursorRow], segment.startDisplayCol);
            }
            clampCursorCol();
            return;
        }

        auto rows = cast(size_t) editorRows(terminal.size().height);
        if (state.cursorRow < state.rowOffset)
            state.cursorRow = state.rowOffset;
        if (state.cursorRow >= state.rowOffset + rows)
            state.cursorRow = min(state.lines.length - 1, state.rowOffset + rows - 1);
        clampCursorCol();
    }

    private size_t visibleTextRows()
    {
        return cast(size_t) editorRows(terminal.size().height);
    }

    private int editorRows(int screenHeight)
    {
        return max(1, screenHeight - MENU_HEIGHT - BOTTOM_BAR_HEIGHT);
    }

    private int editorTextWidth(int screenWidth)
    {
        return max(1, screenWidth - cast(int) gutterWidth() - SCROLLBAR_WIDTH);
    }

    private size_t gutterWidth()
    {
        auto digits = to!string(max(cast(size_t) 1, state.lines.length)).length;
        return max(cast(size_t) 4, digits + 2);
    }

    private size_t wrapTextWidth()
    {
        auto size = terminal.size();
        return cast(size_t) editorTextWidth(size.width);
    }

    private string currentLine()
    {
        return state.lines[state.cursorRow];
    }

    private void clampCursorCol()
    {
        state.cursorCol = clampToCharBoundary(currentLine, min(state.cursorCol, currentLine.length));
    }

    private void clearSelection()
    {
        state.selection.active = false;
    }

    private void markDirty()
    {
        state.dirty = true;
        clearSelection();
    }

    private void resetView()
    {
        state.cursorRow = 0;
        state.cursorCol = 0;
        state.rowOffset = 0;
        state.colOffset = 0;
        clearSelection();
        quitArmed = false;
    }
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

    // Mouse x is a display column, while cursorCol is a UTF-8 byte offset.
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

    // 自动换行时，屏幕行对应同一文件行的一个显示列分段。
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
        // 宽字符即使超过文本区宽度，也单独占一个软换行段，避免被渲染循环跳过。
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

MenuItem[] topMenuItems()
{
    return [
        MenuItem("文件", "file", 0, 0, 6),
        MenuItem("编辑", "edit", 6, 0, 6),
        MenuItem("搜索", "search", 12, 0, 6),
        MenuItem("帮助", "help", 18, 0, 6)
    ];
}

MenuId hitTestMenuBar(int x, int y)
{
    if (y != 0)
        return MenuId.none;

    foreach (item; topMenuItems())
    {
        if (x >= item.x && x < item.x + item.width)
        {
            switch (item.action)
            {
                case "file": return MenuId.file;
                case "edit": return MenuId.edit;
                case "search": return MenuId.search;
                case "help": return MenuId.help;
                default: return MenuId.none;
            }
        }
    }

    return MenuId.none;
}

MenuItem[] dropdownItems(MenuId id)
{
    int x;
    string[][] raw;

    final switch (id)
    {
        case MenuId.file:
            x = 0;
            raw = [["新建", "new"], ["打开", "open"], ["保存", "save"], ["另存为", "save-as"], ["退出", "quit"]];
            break;
        case MenuId.edit:
            x = 6;
            raw = [["清除选择", "clear-selection"], ["删除字符", "delete-char"], ["跳到行首", "line-start"], ["跳到行尾", "line-end"], ["自动换行", "toggle-word-wrap"]];
            break;
        case MenuId.search:
            x = 12;
            raw = [["查找", "find"]];
            break;
        case MenuId.help:
            x = 18;
            raw = [["快捷键", "help"]];
            break;
        case MenuId.none:
            return [];
    }

    MenuItem[] items;
    foreach (i, pair; raw)
        items ~= MenuItem(pair[0], pair[1], x, cast(int) i + 1, 16);
    return items;
}

string hitTestDropdown(MenuItem[] items, int x, int y)
{
    foreach (item; items)
        if (x >= item.x && x < item.x + item.width && y == item.y)
            return item.action;
    return "";
}

string[] buildDirectoryEntries(string path)
{
    string[] dirs = ["../"];
    string[] files;

    foreach (entry; dirEntries(path, SpanMode.shallow))
    {
        auto name = baseName(entry.name);
        if (!name.length)
            continue;

        if (entry.isDir)
            dirs ~= name ~ "/";
        else
            files ~= name;
    }

    sort(dirs[1 .. $]);
    sort(files);
    return dirs ~ files;
}

size_t clampScrollOffset(size_t offset, size_t itemCount, size_t pageSize, int delta)
{
    auto maxOffset = itemCount > pageSize ? itemCount - pageSize : 0;
    if (delta < 0)
    {
        auto up = cast(size_t)(-delta);
        offset = offset > up ? offset - up : 0;
    }
    else
    {
        offset = min(maxOffset, offset + cast(size_t) delta);
    }
    return min(offset, maxOffset);
}

ScrollbarMetrics scrollbarMetrics(
    size_t totalRows,
    size_t viewportRows,
    size_t currentOffset,
    int screenWidth,
    int screenHeight)
{
    ScrollbarMetrics metrics;
    metrics.visible = screenWidth > 0 && screenHeight > MENU_HEIGHT + BOTTOM_BAR_HEIGHT;
    metrics.x = max(0, screenWidth - 1);
    metrics.y = MENU_HEIGHT;
    metrics.height = max(1, screenHeight - MENU_HEIGHT - BOTTOM_BAR_HEIGHT);
    metrics.totalRows = max(cast(size_t) 1, totalRows);
    metrics.viewportRows = max(cast(size_t) 1, viewportRows);
    metrics.maxOffset = metrics.totalRows > metrics.viewportRows
        ? metrics.totalRows - metrics.viewportRows
        : 0;

    if (metrics.maxOffset == 0)
    {
        metrics.thumbTop = metrics.y;
        metrics.thumbHeight = metrics.height;
        return metrics;
    }

    auto proportionalHeight = cast(int)((metrics.viewportRows * cast(size_t) metrics.height) / metrics.totalRows);
    metrics.thumbHeight = max(1, min(metrics.height, proportionalHeight));
    auto available = max(0, metrics.height - metrics.thumbHeight);
    auto offset = min(currentOffset, metrics.maxOffset);
    metrics.thumbTop = metrics.y + cast(int)((offset * cast(size_t) available) / metrics.maxOffset);
    return metrics;
}

size_t offsetForScrollbarY(ScrollbarMetrics metrics, int y)
{
    if (!metrics.visible || metrics.maxOffset == 0)
        return 0;

    auto available = max(0, metrics.height - metrics.thumbHeight);
    if (available == 0)
        return 0;

    auto relativeY = min(available, max(0, y - metrics.y));
    return min(metrics.maxOffset, ceilDiv(cast(size_t) relativeY * metrics.maxOffset, cast(size_t) available));
}

size_t ceilDiv(size_t numerator, size_t denominator)
{
    return numerator == 0 ? 0 : (numerator - 1) / denominator + 1;
}

int thumbGrabOffset(ScrollbarMetrics metrics, int y)
{
    if (y >= metrics.thumbTop && y < metrics.thumbTop + metrics.thumbHeight)
        return y - metrics.thumbTop;
    return 0;
}

bool isScrollbarHit(ScrollbarMetrics metrics, int x, int y)
{
    return metrics.visible &&
        x == metrics.x &&
        y >= metrics.y &&
        y < metrics.y + metrics.height;
}

int scrollbarBottom(ScrollbarMetrics metrics)
{
    return metrics.y + metrics.height;
}

int overlayListHeight(string kind, int overlayHeight)
{
    return max(1, overlayHeight - (kind == "save-as" ? 5 : 4));
}

string overlayHint(string kind)
{
    if (kind == "open")
        return " Esc 关闭 | 滚轮滚动 | 点击目录/文件 ";
    if (kind == "save-as")
        return " Enter 保存 | Esc 取消 | 点击目录切换 | 点击文件填入文件名 ";
    return " Esc 关闭 ";
}

MenuItem[] confirmButtons(Rect rect)
{
    enum buttonWidth = 10;
    enum gap = 2;
    auto totalWidth = buttonWidth * 3 + gap * 2;
    auto x = rect.x + max(1, (rect.width - totalWidth) / 2);
    auto y = rect.y + rect.height - 3;
    return [
        MenuItem("保存", "save", x, y, buttonWidth),
        MenuItem("不保存", "discard", x + buttonWidth + gap, y, buttonWidth),
        MenuItem("取消", "cancel", x + (buttonWidth + gap) * 2, y, buttonWidth)
    ];
}

string hitTestConfirmButton(MenuItem[] buttons, int x, int y)
{
    foreach (button; buttons)
        if (x >= button.x && x < button.x + button.width && y == button.y)
            return button.action;
    return "";
}

bool isOpenAction(string action)
{
    return action.length > 5 && action[0 .. 5] == "open:";
}

string openActionPath(string action)
{
    return isOpenAction(action) ? action[5 .. $] : "";
}

string saveAsTargetPath(string directory, string filename)
{
    return buildPath(directory, filename);
}

Rect overlayRect(int screenWidth, int screenHeight)
{
    auto width = min(70, max(24, screenWidth - 4));
    auto height = min(18, max(8, screenHeight - 4));
    return Rect(max(0, (screenWidth - width) / 2), max(1, (screenHeight - height) / 2), width, height);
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

private bool isSelected(Selection selection, size_t row, size_t col)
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

private bool isSelected(Editor editor, size_t row, size_t col)
{
    return isSelected(editor.state.selection, row, col);
}

private bool positionLess(Position a, Position b)
{
    return a.row < b.row || (a.row == b.row && a.col < b.col);
}

private string styleFor(HighlightKind kind, bool selected, bool isCurrentLine)
{
    if (selected)
        return "\x1b[30;47m";

    return baseRowStyle(isCurrentLine) ~ foregroundFor(kind);
}

private string baseRowStyle(bool isCurrentLine)
{
    return isCurrentLine ? "\x1b[49m\x1b[48;5;236m" : "\x1b[49m";
}

private string foregroundFor(HighlightKind kind)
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

private string escapeVisibleChar(string bytes, dchar ch)
{
    if (ch == '\t')
        return "    ";
    return bytes;
}

private string fitToWidthVisible(string text, int width)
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

private string formatStatusBar(string left, string right, int width)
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

private int displayWidth(string text)
{
    int width;
    foreach (dchar ch; text)
        width += displayWidth(ch);
    return width;
}

private int displayWidth(dchar ch)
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

private void clearToEol(ref Appender!string buffer)
{
    buffer.put("\x1b[0K");
}

private bool shouldClearToEol(int renderedColumns, int textWidth)
{
    return renderedColumns < textWidth;
}

private int bottomBarContentWidth(int width)
{
    return max(1, width - SCROLLBAR_WIDTH);
}

private string bottomBarRightPadding(int width)
{
    if (width <= SCROLLBAR_WIDTH)
        return "";
    return repeat(" ", SCROLLBAR_WIDTH).array.join("");
}

private string cursorTo(int x, int y)
{
    return format("\x1b[%d;%dH", y + 1, x + 1);
}

private void dumpRenderIfEnabled(string vtBuffer, RenderDebugInfo info)
{
    if (environment.get("DEDIT_RENDER_DUMP") != "1")
        return;

    auto snapshot = renderDebugSnapshot(vtBuffer, info);
    std.file.write("dedit-render-dump.txt", snapshot);
}

private string renderDebugSnapshot(string vtBuffer, RenderDebugInfo info)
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

private string[] renderDebugGrid(string vtBuffer, int width, int height)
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
            y = min(height - 1, y + 1);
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
        x = min(width - 1, x + max(1, displayWidth(visible)));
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

private string asciiLower(string value)
{
    auto buffer = appender!string();
    foreach (ch; value)
    {
        if (ch >= 'A' && ch <= 'Z')
            buffer.put(cast(char)(ch + 32));
        else
            buffer.put(ch);
    }
    return buffer.data;
}

unittest
{
    auto lines = splitLines("a\r\nb\n");
    assert(lines == ["a", "b"]);

    size_t row;
    size_t col;
    string[] buffer = [""];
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

    row = 0;
    col = 0;
    buffer = [""];
    insertTextInBuffer(buffer, row, col, utf8FromDchar('你'));
    insertTextInBuffer(buffer, row, col, utf8FromDchar('好'));
    assert(buffer[0] == "你好");
    assert(col == "你好".length);
    assert(previousCharBoundary(buffer[0], col) == "你".length);
    assert(nextCharBoundary(buffer[0], 0) == "你".length);
    assert(backspaceInBuffer(buffer, row, col));
    assert(buffer[0] == "你" && col == "你".length);
    col = 0;
    assert(deleteInBuffer(buffer, row, col));
    assert(buffer[0] == "" && col == 0);
    assert(removePreviousUtf8Char("a你") == "a");
    assert(displayWidth("a你b") == 4);
    assert(displayColumnOfByte("a你b", "a你".length) == 3);
    assert(byteOffsetForDisplayColumn("a你b", 2) == 1);
    assert(byteOffsetForDisplayColumn("a你b", 3) == "a你".length);

    assert(hitTestMenuBar(1, 0) == MenuId.file);
    assert(hitTestMenuBar(7, 0) == MenuId.edit);
    assert(hitTestMenuBar(13, 0) == MenuId.search);
    assert(hitTestMenuBar(19, 0) == MenuId.help);
    assert(hitTestMenuBar(1, 1) == MenuId.none);

    auto fileItems = dropdownItems(MenuId.file);
    assert(hitTestDropdown(fileItems, 1, 2) == "open");
    assert(hitTestDropdown(fileItems, 1, 4) == "save-as");
    assert(hitTestDropdown(fileItems, 20, 2) == "");

    auto point = mapEditorScreenPointCore(7, 3, 20, 4, 15, ["alpha", "beta", "gamma"], 1, 2);
    assert(point.onText && point.row == 2 && point.col == 5);
    point = mapEditorScreenPointCore(1, 1, 20, 4, 15, ["alpha"], 0, 0);
    assert(point.onLineNumber && point.row == 0 && point.col == 0);
    point = mapEditorScreenPointCore(5, 18, 20, 4, 15, ["alpha"], 0, 0);
    assert(point.onStatus);
    point = mapEditorScreenPointCore(6, 1, 20, 4, 15, ["a你b"], 0, 0);
    assert(point.onText && point.col == 1);
    point = mapEditorScreenPointCore(7, 1, 20, 4, 15, ["a你b"], 0, 0);
    assert(point.onText && point.col == "a你".length);
    point = mapEditorScreenPointCore(19, 1, 20, 4, 15, ["alpha"], 0, 0);
    assert(point.onStatus && !point.onText);
    assert(visualLineCount("abcdef", 3) == 2);
    assert(visualLineCount("", 3) == 1);
    assert(totalVisualRows(["abcdef", "x"], 3) == 3);
    assert(visualRowForPosition(["abcdef"], 0, 4, 3) == 1);
    auto segment = visualSegmentForRow(["abcdef", "x"], 1, 3);
    assert(segment.exists && segment.row == 0 && segment.startDisplayCol == 3 && segment.startByte == 3);
    segment = visualSegmentForRow(["abc"], 10, 3);
    assert(!segment.exists);
    auto wrapped = wrapSegmentsForLine("你", 1);
    assert(wrapped.length == 1 && wrapped[0].startByte == 0);
    wrapped = wrapSegmentsForLine("a你b", 1);
    assert(wrapped.length == 3);
    assert(wrapped[0].startByte == 0);
    assert(wrapped[1].startByte == 1);
    assert(wrapped[2].startByte == "a你".length);
    point = mapWrappedEditorScreenPointCore(5, 2, 20, 4, ["abcdef"], 0, 3);
    assert(point.onText && point.row == 0 && point.col == 4);
    point = mapWrappedEditorScreenPointCore(5, 5, 20, 4, ["abc"], 10, 3);
    assert(point.onStatus && !point.onText);
    point = mapWrappedEditorScreenPointCore(7, 1, 20, 4, ["abcdef"], 0, 3);
    assert(point.onStatus && !point.onText);
    assert(clampScrollOffset(0, 20, 5, 3) == 3);
    assert(clampScrollOffset(3, 20, 5, -10) == 0);
    assert(clampScrollOffset(18, 20, 5, 10) == 15);
    auto scrollbar = scrollbarMetrics(5, 10, 0, 80, 13);
    assert(scrollbar.maxOffset == 0);
    assert(scrollbar.thumbTop == scrollbar.y && scrollbar.thumbHeight == scrollbar.height);
    assert(scrollbar.thumbTop + scrollbar.thumbHeight <= scrollbarBottom(scrollbar));
    assert(offsetForScrollbarY(scrollbar, scrollbar.y + scrollbar.height - 1) == 0);
    scrollbar = scrollbarMetrics(100, 10, 0, 80, 13);
    assert(scrollbar.visible && scrollbar.maxOffset == 90);
    assert(scrollbar.thumbTop + scrollbar.thumbHeight <= scrollbarBottom(scrollbar));
    assert(isScrollbarHit(scrollbar, 79, 1));
    assert(!isScrollbarHit(scrollbar, 78, 1));
    assert(isScrollbarHit(scrollbar, 79, scrollbarBottom(scrollbar) - 1));
    assert(!isScrollbarHit(scrollbar, 79, scrollbarBottom(scrollbar)));
    assert(offsetForScrollbarY(scrollbar, scrollbar.y) == 0);
    assert(offsetForScrollbarY(scrollbar, scrollbar.y + scrollbar.height - 1) == scrollbar.maxOffset);
    auto midOffset = offsetForScrollbarY(scrollbar, scrollbar.y + scrollbar.height / 2);
    assert(midOffset > 0 && midOffset < scrollbar.maxOffset);
    assert(ceilDiv(0, 5) == 0);
    assert(ceilDiv(1, 5) == 1);
    assert(ceilDiv(5, 5) == 1);
    assert(ceilDiv(6, 5) == 2);
    foreach (y; scrollbar.y .. scrollbarBottom(scrollbar))
    {
        auto offset = offsetForScrollbarY(scrollbar, y);
        auto displayed = scrollbarMetrics(100, 10, offset, 80, 13);
        assert(displayed.thumbTop >= y || offset == scrollbar.maxOffset);
        assert(displayed.thumbTop <= y + 1 || offset == scrollbar.maxOffset);
    }
    scrollbar = scrollbarMetrics(totalVisualRows(["abcdef"], 3), 1, 0, 80, 4);
    assert(scrollbar.totalRows == 2 && scrollbar.maxOffset == 1);
    scrollbar = scrollbarMetrics(100, 10, 90, 80, 13);
    assert(scrollbar.thumbTop + scrollbar.thumbHeight == scrollbarBottom(scrollbar));
    foreach (offset; [cast(size_t) 0, 10, 45, 90])
    {
        auto metrics = scrollbarMetrics(100, 10, offset, 80, 13);
        auto actual = offsetForScrollbarY(metrics, metrics.thumbTop);
        auto nextLine = offsetForScrollbarY(metrics, min(scrollbarBottom(metrics) - 1, metrics.thumbTop + 1));
        assert(actual <= offset);
        assert(offset <= nextLine || metrics.thumbTop + 1 >= scrollbarBottom(metrics));
    }
    auto grabbed = scrollbarMetrics(100, 10, 45, 80, 13);
    assert(thumbGrabOffset(grabbed, grabbed.thumbTop) == 0);
    if (grabbed.thumbHeight > 1)
        assert(thumbGrabOffset(grabbed, grabbed.thumbTop + 1) == 1);
    assert(thumbGrabOffset(grabbed, grabbed.thumbTop - 1) == 0);
    assert(overlayListHeight("open", 18) == 14);
    assert(overlayListHeight("save-as", 18) == 13);
    assert(saveAsTargetPath("work", "demo.d") == buildPath("work", "demo.d"));
    auto buttons = confirmButtons(Rect(10, 5, 50, 12));
    assert(hitTestConfirmButton(buttons, buttons[0].x, buttons[0].y) == "save");
    assert(hitTestConfirmButton(buttons, buttons[1].x, buttons[1].y) == "discard");
    assert(hitTestConfirmButton(buttons, buttons[2].x, buttons[2].y) == "cancel");
    assert(hitTestConfirmButton(buttons, buttons[2].x + buttons[2].width, buttons[2].y) == "");
    assert(isOpenAction("open:C:\\tmp\\demo.d"));
    assert(openActionPath("open:C:\\tmp\\demo.d") == "C:\\tmp\\demo.d");
    assert(!isOpenAction("new"));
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
        "Z",
        RenderDebugInfo(4, 2, 1, 1, 0, 0, false, "demo.d",
            StatusBarDebug(" left", "Ln 1, Col 1", " left Ln 1, Col 1", 20)));
    assert(snapshot.canFind("size=4x2") && snapshot.canFind("LAST_LINES"));
    assert(snapshot.canFind("STATUS_DEBUG") && snapshot.canFind("statusRight"));
    assert(snapshot.canFind("statusFormatted"));
    auto renderBuffer = appender!string();
    assert(Editor.drawHighlightedTextCore(renderBuffer, "abc", [], Selection.init, 0, 0, 3, false) == 3);
    renderBuffer = appender!string();
    assert(Editor.drawHighlightedTextCore(renderBuffer, "abc", [], Selection.init, 0, 0, 2, false) == 2);
    renderBuffer = appender!string();
    assert(Editor.drawHighlightedTextCore(renderBuffer, "你", [], Selection.init, 0, 0, 1, false) >= 1);

    auto entries = buildDirectoryEntries(".");
    assert(entries.length && entries[0] == "../");
    assert(entries.canFind("source/"));
    assert(entries.canFind("dub.json"));
    size_t sourceIndex = size_t.max;
    size_t dubIndex = size_t.max;
    foreach (i, entry; entries)
    {
        if (entry == "source/")
            sourceIndex = i;
        if (entry == "dub.json")
            dubIndex = i;
    }
    assert(sourceIndex < dubIndex);

    auto specs = loadSyntaxSpecs("syntax");
    assert(detectLanguage("main.d", specs).id == "d");
    assert(detectLanguage("app.py", specs).id == "python");
    assert(detectLanguage("Main.java", specs).id == "java");
    assert(detectLanguage("tool.cpp", specs).id == "cpp");
    assert(detectLanguage("tool.hpp", specs).id == "cpp");
    assert(detectLanguage("notes.txt", specs).id == "plain");

    auto dSpec = detectLanguage("main.d", specs);
    auto spans = highlightLine(`auto x = 42; // hi`, dSpec);
    assert(spans.canFind!(s => s.kind == HighlightKind.keyword));
    assert(spans.canFind!(s => s.kind == HighlightKind.number));
    assert(spans.canFind!(s => s.kind == HighlightKind.comment));
    spans = highlightLine(`/* block */ string s = "x";`, dSpec);
    assert(spans.canFind!(s => s.kind == HighlightKind.comment && s.start == 0));
    assert(spans.canFind!(s => s.kind == HighlightKind.stringLiteral));

    auto pySpec = detectLanguage("app.py", specs);
    spans = highlightLine(`def hello(): # 你好`, pySpec);
    assert(spans.canFind!(s => s.kind == HighlightKind.keyword));
    assert(spans.canFind!(s => s.kind == HighlightKind.comment));
    spans = highlightLine(`"""中文"""`, pySpec);
    assert(spans.canFind!(s => s.kind == HighlightKind.stringLiteral));

    auto javaSpec = detectLanguage("Main.java", specs);
    spans = highlightLine(`public class Main { String s; // hi }`, javaSpec);
    assert(spans.canFind!(s => s.kind == HighlightKind.keyword));
    assert(spans.canFind!(s => s.kind == HighlightKind.typeName));
    assert(spans.canFind!(s => s.kind == HighlightKind.comment));

    auto cppSpec = detectLanguage("main.cpp", specs);
    spans = highlightLine(`#include <iostream>`, cppSpec);
    assert(spans.canFind!(s => s.kind == HighlightKind.preprocessor));
    spans = highlightLine(`std::string s = "x"; // hi`, cppSpec);
    assert(spans.canFind!(s => s.kind == HighlightKind.typeName));
    assert(spans.canFind!(s => s.kind == HighlightKind.stringLiteral));
    assert(spans.canFind!(s => s.kind == HighlightKind.comment));

    auto sel = Selection(true, Position(0, 2), Position(1, 3));
    assert(isSelected(sel, 0, 2));
    assert(isSelected(sel, 1, 2));
    assert(!isSelected(sel, 1, 3));
}
