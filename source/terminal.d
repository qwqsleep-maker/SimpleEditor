module terminal;

import std.utf : toUTF16;

version (Windows)
{
    import core.sys.windows.windows;
    import core.sys.windows.wincon;

    private enum WORD VK_BACK = 0x08;
    private enum WORD VK_TAB = 0x09;
    private enum WORD VK_RETURN = 0x0D;
    private enum WORD VK_ESCAPE = 0x1B;
    private enum WORD VK_PRIOR = 0x21;
    private enum WORD VK_NEXT = 0x22;
    private enum WORD VK_END = 0x23;
    private enum WORD VK_HOME = 0x24;
    private enum WORD VK_LEFT = 0x25;
    private enum WORD VK_UP = 0x26;
    private enum WORD VK_RIGHT = 0x27;
    private enum WORD VK_DOWN = 0x28;
    private enum WORD VK_DELETE = 0x2E;
}

enum KeyCode
{
    character,
    ctrlS,
    ctrlQ,
    ctrlF,
    arrowLeft,
    arrowRight,
    arrowUp,
    arrowDown,
    pageUp,
    pageDown,
    home,
    end,
    backspace,
    deleteKey,
    enter,
    escape,
    tab,
    unknown
}

enum MouseKind
{
    click,
    drag,
    wheel
}

enum InputKind
{
    key,
    mouse,
    resize
}

struct KeyEvent
{
    KeyCode code;
    dchar ch;
}

struct MouseEvent
{
    MouseKind kind;
    int x;
    int y;
    int wheel;
    bool leftDown;
}

struct InputEvent
{
    InputKind kind;
    KeyEvent key;
    MouseEvent mouse;

    static InputEvent fromKey(KeyEvent key)
    {
        InputEvent event;
        event.kind = InputKind.key;
        event.key = key;
        return event;
    }

    static InputEvent fromMouse(MouseEvent mouse)
    {
        InputEvent event;
        event.kind = InputKind.mouse;
        event.mouse = mouse;
        return event;
    }

    static InputEvent resize()
    {
        InputEvent event;
        event.kind = InputKind.resize;
        return event;
    }
}

struct TerminalSize
{
    int width;
    int height;
}

version (Windows)
{
    final class Terminal
    {
        private HANDLE input;
        private HANDLE output;
        private DWORD originalInputMode;
        private DWORD originalOutputMode;
        private bool active;

        this()
        {
            input = GetStdHandle(STD_INPUT_HANDLE);
            output = GetStdHandle(STD_OUTPUT_HANDLE);
            if (input == INVALID_HANDLE_VALUE || output == INVALID_HANDLE_VALUE)
                throw new Exception("failed to get console handles");

            if (!GetConsoleMode(input, &originalInputMode) ||
                !GetConsoleMode(output, &originalOutputMode))
                throw new Exception("dedit needs an interactive Windows console");
        }

        void enter()
        {
            // Disable cooked input/echo, enable mouse records, and turn off Quick Edit.
            DWORD inputMode = ENABLE_EXTENDED_FLAGS |
                ENABLE_WINDOW_INPUT |
                ENABLE_MOUSE_INPUT;

            DWORD outputMode = originalOutputMode |
                ENABLE_VIRTUAL_TERMINAL_PROCESSING |
                DISABLE_NEWLINE_AUTO_RETURN;
            // 编辑器每一屏都用显式坐标/换行重绘；关闭控制台自动右边界换行，
            // 避免正好写到最后一列的字符被后续清行/换行序列影响。
            outputMode &= ~ENABLE_WRAP_AT_EOL_OUTPUT;

            if (!SetConsoleMode(input, inputMode))
                throw new Exception("failed to switch console input mode");
            if (!SetConsoleMode(output, outputMode))
                throw new Exception("failed to enable VT output mode");

            active = true;
            write("\x1b[?25l\x1b[2J\x1b[H");
        }

        void restore()
        {
            if (!active)
                return;
            write("\x1b[0m\x1b[?25h\x1b[2J\x1b[H");
            SetConsoleMode(input, originalInputMode);
            SetConsoleMode(output, originalOutputMode);
            active = false;
        }

        TerminalSize size()
        {
            CONSOLE_SCREEN_BUFFER_INFO info;
            if (!GetConsoleScreenBufferInfo(output, &info))
                return TerminalSize(80, 24);

            return TerminalSize(
                info.srWindow.Right - info.srWindow.Left + 1,
                info.srWindow.Bottom - info.srWindow.Top + 1);
        }

        void write(string text)
        {
            if (!text.length)
                return;

            // D strings are UTF-8; Windows console output is safest through UTF-16.
            auto wide = text.toUTF16();
            DWORD written;
            WriteConsoleW(output, cast(PCVOID) wide.ptr, cast(DWORD) wide.length, &written, null);
        }

        InputEvent readEvent()
        {
            INPUT_RECORD record;
            DWORD count;

            while (true)
            {
                if (!ReadConsoleInput(input, &record, 1, &count) || count == 0)
                    continue;

                final switch (record.EventType)
                {
                    case KEY_EVENT:
                        auto key = record.KeyEvent;
                        if (!key.bKeyDown)
                            break;

                        auto mapped = mapKey(key);
                        if (mapped.code != KeyCode.unknown)
                            return InputEvent.fromKey(mapped);
                        break;

                    case MOUSE_EVENT:
                        auto mapped = mapMouse(record.MouseEvent);
                        if (mapped.kind != MouseKind.drag || mapped.leftDown)
                            return InputEvent.fromMouse(mapped);
                        break;

                    case WINDOW_BUFFER_SIZE_EVENT:
                        return InputEvent.resize();

                    case MENU_EVENT:
                    case FOCUS_EVENT:
                        break;
                }
            }
        }

        private KeyEvent mapKey(KEY_EVENT_RECORD key)
        {
            const vk = key.wVirtualKeyCode;
            const ctrl = (key.dwControlKeyState & (LEFT_CTRL_PRESSED | RIGHT_CTRL_PRESSED)) != 0;
            const ch = cast(dchar) key.UnicodeChar;

            if (ctrl && (vk == 'S' || vk == 's'))
                return KeyEvent(KeyCode.ctrlS, 0);
            if (ctrl && (vk == 'Q' || vk == 'q'))
                return KeyEvent(KeyCode.ctrlQ, 0);
            if (ctrl && (vk == 'F' || vk == 'f'))
                return KeyEvent(KeyCode.ctrlF, 0);

            switch (vk)
            {
                case VK_LEFT: return KeyEvent(KeyCode.arrowLeft, 0);
                case VK_RIGHT: return KeyEvent(KeyCode.arrowRight, 0);
                case VK_UP: return KeyEvent(KeyCode.arrowUp, 0);
                case VK_DOWN: return KeyEvent(KeyCode.arrowDown, 0);
                case VK_PRIOR: return KeyEvent(KeyCode.pageUp, 0);
                case VK_NEXT: return KeyEvent(KeyCode.pageDown, 0);
                case VK_HOME: return KeyEvent(KeyCode.home, 0);
                case VK_END: return KeyEvent(KeyCode.end, 0);
                case VK_BACK: return KeyEvent(KeyCode.backspace, 0);
                case VK_DELETE: return KeyEvent(KeyCode.deleteKey, 0);
                case VK_RETURN: return KeyEvent(KeyCode.enter, 0);
                case VK_ESCAPE: return KeyEvent(KeyCode.escape, 0);
                case VK_TAB: return KeyEvent(KeyCode.tab, 0);
                default:
                    if (!ctrl && ch >= 32)
                        return KeyEvent(KeyCode.character, ch);
                    return KeyEvent(KeyCode.unknown, 0);
            }
        }

        private MouseEvent mapMouse(MOUSE_EVENT_RECORD mouse)
        {
            auto leftDown = (mouse.dwButtonState & FROM_LEFT_1ST_BUTTON_PRESSED) != 0;
            auto x = cast(int) mouse.dwMousePosition.X;
            auto y = cast(int) mouse.dwMousePosition.Y;

            if ((mouse.dwEventFlags & MOUSE_WHEELED) != 0)
            {
                // Wheel delta lives in the high word; cast to signed before comparing.
                auto delta = cast(short) ((mouse.dwButtonState >> 16) & 0xffff);
                return MouseEvent(MouseKind.wheel, x, y, delta > 0 ? -1 : 1, leftDown);
            }

            if ((mouse.dwEventFlags & MOUSE_MOVED) != 0)
                return MouseEvent(MouseKind.drag, x, y, 0, leftDown);

            return MouseEvent(MouseKind.click, x, y, 0, leftDown);
        }
    }
}
else
{
    final class Terminal
    {
        this()
        {
            throw new Exception("dedit currently supports Windows console only");
        }
    }
}
