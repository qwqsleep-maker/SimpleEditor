# SimpleEditor / dedit

`dedit` 是一个 Windows 优先的 D 语言 CLI 代码编辑器 Demo。它运行在终端里，风格接近 nano，但加入了菜单栏、鼠标操作、语法高亮、自动换行、右侧滚动条和伪窗口文件打开/另存为等功能。

这个项目主要用于学习 D 语言、Windows Console API、终端 VT 渲染和小型编辑器架构。

## 功能

- 打开、新建、保存、另存为文本文件。
- 顶部终端菜单栏：文件、编辑、搜索、帮助。
- 终端伪窗口：
  - 打开文件
  - 另存为
  - 未保存修改三选项确认
  - 帮助
- 鼠标支持：
  - 点击定位光标
  - 滚轮滚动
  - 拖拽选择高亮
  - 点击/拖拽右侧滚动条快速滚动
- 编辑功能：
  - 插入、删除、回车换行
  - Tab 转 4 个空格
  - 中文输入与 UTF-8 字符边界删除
  - 自动换行
- 代码体验：
  - 行号
  - 当前行高亮
  - 状态栏与消息栏
  - 搜索
  - 多语言语法高亮
  - 彩虹括号

## 语法高亮

语法规则放在 `syntax/` 目录下，启动时加载 JSON 配置。

当前内置：

- D: `.d`
- Python: `.py`
- Java: `.java`
- C/C++: `.c`, `.h`, `.cpp`, `.hpp`, `.cc`, `.cxx`

高亮支持关键词、类型、内置符号、字符串、转义字符、数字、注释、TODO/FIXME/NOTE、函数调用、注解、常量、宏名、预处理和括号层级颜色。

未知扩展名会按纯文本显示。

## 环境要求

- Windows 10/11
- DMD / DUB
- Windows Terminal 或支持 VT escape sequence 的 Windows Console

项目优先适配 Windows。Linux/macOS 暂不作为第一目标。

## 构建

```powershell
dub build
```

生成可执行文件后可以运行：

```powershell
.\dedit.exe
```

打开指定文件：

```powershell
.\dedit.exe test.d
```

## 测试

```powershell
dub test
```

测试覆盖文本缓冲区、Unicode 边界、软换行、鼠标坐标映射、滚动条、菜单/弹窗命中、状态栏格式化、渲染 dump 和语法高亮等核心逻辑。

## 快捷键

| 快捷键 | 功能 |
| --- | --- |
| `Ctrl+S` | 保存；无文件名时打开“另存为”窗口 |
| `Ctrl+F` | 搜索 |
| `Ctrl+Q` | 退出；有未保存修改时弹出确认窗口 |
| `Esc` | 关闭菜单或弹窗 |
| 方向键 | 移动光标 |
| `PageUp` / `PageDown` | 翻页 |
| `Home` / `End` | 行首 / 行尾 |

## 调试渲染

可以开启渲染快照 dump，用来排查终端 UI 显示问题：

```powershell
$env:DEDIT_RENDER_DUMP="1"
.\dedit.exe test.d
```

程序会在当前目录生成 `dedit-render-dump.txt`，记录最终渲染网格、状态栏中间值和最后几行内容。

关闭：

```powershell
Remove-Item Env:DEDIT_RENDER_DUMP
```

## 项目结构

```text
source/
  app.d             程序入口与 Windows Terminal 启动辅助
  terminal.d        Windows Console/VT 输入输出层
  editor.d          编辑器主循环与状态协调
  editor_core.d     文本缓冲区、Unicode、软换行和坐标映射
  editor_ui.d       菜单、弹窗、滚动条和 UI 命中检测
  editor_render.d   渲染样式、状态栏、render dump
  editor_files.d    文件读写与路径辅助
  highlight.d       配置化语法高亮
syntax/
  d.json
  python.json
  java.json
  cpp.json
```

## 当前限制

- 这是轻量编辑器 Demo，不是完整 IDE。
- 语法高亮是轻量词法扫描，不接 LSP 或 Tree-sitter。
- 中文宽度采用实用估算，不实现完整 Unicode grapheme cluster 规范。
- 鼠标选择目前只做高亮显示，不接系统剪贴板。

