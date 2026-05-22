module editor_ui;

import editor_core;

import std.algorithm : max, min, sort;
import std.file : SpanMode, dirEntries;
import std.path : baseName, buildPath;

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

unittest
{
    assert(hitTestMenuBar(1, 0) == MenuId.file);
    assert(hitTestMenuBar(7, 0) == MenuId.edit);
    assert(hitTestMenuBar(13, 0) == MenuId.search);
    assert(hitTestMenuBar(19, 0) == MenuId.help);
    assert(hitTestMenuBar(1, 1) == MenuId.none);

    auto fileItems = dropdownItems(MenuId.file);
    assert(hitTestDropdown(fileItems, 1, 2) == "open");
    assert(hitTestDropdown(fileItems, 1, 4) == "save-as");
    assert(hitTestDropdown(fileItems, 20, 2) == "");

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
    foreach (offset; [cast(size_t) 0, 1, 25, 45, 89, 90])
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
}
