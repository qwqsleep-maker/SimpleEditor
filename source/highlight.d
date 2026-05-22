module highlight;

import std.algorithm : canFind, endsWith, startsWith;
import std.array : array;
import std.file : SpanMode, dirEntries, exists, readText;
import std.json : JSONValue, parseJSON;
import std.path : baseName, extension;
import std.string : indexOf, stripLeft, toLower;

enum HighlightKind
{
    normal,
    keyword,
    typeName,
    builtin,
    stringLiteral,
    stringDelimiter,
    escapeSequence,
    number,
    comment,
    todo,
    functionName,
    annotation,
    constant,
    macroName,
    operator,
    preprocessor,
    bracket0,
    bracket1,
    bracket2,
    bracket3,
    bracket4,
    bracket5
}

struct HighlightSpan
{
    size_t start;
    size_t length;
    HighlightKind kind;
}

struct LanguageSpec
{
    string id;
    string name;
    string[] extensions;
    string lineComment;
    string blockCommentStart;
    string blockCommentEnd;
    string[] stringDelimiters;
    string[] tripleStrings;
    string preprocessorPrefix;
    string[] keywords;
    string[] types;
    string[] builtins;
    string[] todoWords;
    string decoratorPrefix;
    bool functionCall;
    string constantPattern;
    string[] macroDefinitionKeywords;
}

LanguageSpec plainLanguage()
{
    return LanguageSpec("plain", "Plain Text");
}

LanguageSpec[] loadSyntaxSpecs(string directory)
{
    LanguageSpec[] specs;
    if (!exists(directory))
        return specs;

    foreach (entry; dirEntries(directory, SpanMode.shallow))
    {
        if (!entry.name.toLower.endsWith(".json"))
            continue;
        specs ~= parseLanguageSpec(readText(entry.name));
    }

    return specs;
}

LanguageSpec detectLanguage(string filename, LanguageSpec[] specs)
{
    auto ext = extension(filename).toLower;
    if (!ext.length)
        return plainLanguage();

    foreach (spec; specs)
        if (spec.extensions.canFind(ext))
            return spec;

    return plainLanguage();
}

HighlightSpan[] highlightLine(string line, LanguageSpec spec)
{
    HighlightSpan[] spans;
    if (spec.id == "plain")
        return spans;

    auto trimmed = line.stripLeft;
    auto leading = line.length - trimmed.length;
    if (spec.preprocessorPrefix.length && trimmed.startsWith(spec.preprocessorPrefix))
    {
        spans ~= HighlightSpan(leading, line.length - leading, HighlightKind.preprocessor);
        addMacroNameSpan(line, spans, spec);
        return spans;
    }

    size_t i;
    while (i < line.length)
    {
        if (startsAt(line, i, spec.lineComment))
        {
            spans ~= HighlightSpan(i, line.length - i, HighlightKind.comment);
            // TODO/FIXME 作为注释内部的细粒度 span 追加，渲染时会覆盖粗注释颜色。
            addTodoSpans(line, spans, i, line.length, spec);
            break;
        }

        if (startsAt(line, i, spec.blockCommentStart))
        {
            auto start = i;
            i += spec.blockCommentStart.length;
            auto close = indexOf(line[i .. $], spec.blockCommentEnd);
            if (close >= 0)
                i += cast(size_t) close + spec.blockCommentEnd.length;
            else
                i = line.length;
            spans ~= HighlightSpan(start, i - start, HighlightKind.comment);
            // 块注释同样允许局部强调 TODO 等标记。
            addTodoSpans(line, spans, start, i, spec);
            continue;
        }

        auto triple = tripleStringAt(line, i, spec);
        if (triple.length)
        {
            auto start = i;
            i += triple.length;
            auto close = indexOf(line[i .. $], triple);
            if (close >= 0)
                i += cast(size_t) close + triple.length;
            else
                i = line.length;
            spans ~= HighlightSpan(start, i - start, HighlightKind.stringLiteral);
            // 字符串先整体染色，再追加引号和转义序列，依赖 highlightAt 的后追加优先级。
            addStringDetailSpans(line, spans, start, i, triple);
            continue;
        }

        auto quote = stringDelimiterAt(line, i, spec);
        if (quote.length)
        {
            auto start = i;
            i += quote.length;
            while (i < line.length)
            {
                if (line[i] == '\\' && i + 1 < line.length)
                {
                    i += 2;
                    continue;
                }
                if (startsAt(line, i, quote))
                {
                    i += quote.length;
                    break;
                }
                ++i;
            }
            spans ~= HighlightSpan(start, i - start, HighlightKind.stringLiteral);
            // 引号和转义字符是字符串内部的更细 token。
            addStringDetailSpans(line, spans, start, i, quote);
            continue;
        }

        if (isDigit(line[i]))
        {
            auto start = i++;
            while (i < line.length && (isDigit(line[i]) || isAsciiAlpha(line[i]) || line[i] == '_' || line[i] == '.'))
                ++i;
            spans ~= HighlightSpan(start, i - start, HighlightKind.number);
            continue;
        }

        if (isIdentStart(line[i]))
        {
            auto start = i++;
            while (i < line.length && isIdentPart(line[i]))
                ++i;
            auto word = line[start .. i];
            auto kind = classifyIdentifier(word, spec);
            if (kind != HighlightKind.normal)
                spans ~= HighlightSpan(start, i - start, kind);
            else if (spec.functionCall && isFunctionCall(line, i))
                spans ~= HighlightSpan(start, i - start, HighlightKind.functionName);
            else if (isConstantIdentifier(word, spec))
                spans ~= HighlightSpan(start, i - start, HighlightKind.constant);
            continue;
        }

        if (spec.decoratorPrefix.length && startsAt(line, i, spec.decoratorPrefix))
        {
            auto start = i;
            i += spec.decoratorPrefix.length;
            while (i < line.length && isIdentPart(line[i]))
                ++i;
            if (i > start + spec.decoratorPrefix.length)
                spans ~= HighlightSpan(start, i - start, HighlightKind.annotation);
            continue;
        }

        if (isOperatorChar(line[i]))
        {
            spans ~= HighlightSpan(i, 1, HighlightKind.operator);
            ++i;
            continue;
        }

        ++i;
    }

    addBracketSpans(line, spans);
    return spans;
}

HighlightKind highlightAt(HighlightSpan[] spans, size_t index)
{
    foreach_reverse (span; spans)
        if (index >= span.start && index < span.start + span.length)
            return span.kind;
    return HighlightKind.normal;
}

void addBracketSpans(string line, ref HighlightSpan[] spans)
{
    int depth;
    foreach (i, ch; line)
    {
        if (!isBracket(ch) || isProtectedBySyntax(spans, i))
            continue;

        if (isClosingBracket(ch) && depth > 0)
            --depth;

        spans ~= HighlightSpan(i, 1, bracketKindForDepth(depth));

        if (isOpeningBracket(ch))
            ++depth;
    }
}

LanguageSpec parseLanguageSpec(string text)
{
    auto json = parseJSON(text);
    LanguageSpec spec;
    spec.id = getString(json, "id");
    spec.name = getString(json, "name");
    spec.extensions = getStringArray(json, "extensions");
    spec.lineComment = getString(json, "lineComment");
    spec.blockCommentStart = getString(json, "blockCommentStart");
    spec.blockCommentEnd = getString(json, "blockCommentEnd");
    spec.stringDelimiters = getStringArray(json, "stringDelimiters");
    spec.tripleStrings = getStringArray(json, "tripleStrings");
    spec.preprocessorPrefix = getString(json, "preprocessorPrefix");
    spec.keywords = getStringArray(json, "keywords");
    spec.types = getStringArray(json, "types");
    spec.builtins = getStringArray(json, "builtins");
    spec.todoWords = getStringArray(json, "todoWords");
    spec.decoratorPrefix = getString(json, "decoratorPrefix");
    spec.functionCall = getBool(json, "functionCall");
    spec.constantPattern = getString(json, "constantPattern");
    spec.macroDefinitionKeywords = getStringArray(json, "macroDefinitionKeywords");
    return spec;
}

private string getString(JSONValue json, string key)
{
    if (auto value = key in json.object)
        return value.str;
    return "";
}

private string[] getStringArray(JSONValue json, string key)
{
    string[] result;
    if (auto value = key in json.object)
        foreach (item; value.array)
            result ~= item.str;
    return result;
}

private bool getBool(JSONValue json, string key)
{
    if (auto value = key in json.object)
        return value.boolean;
    return false;
}

private HighlightKind classifyIdentifier(string word, LanguageSpec spec)
{
    if (spec.keywords.canFind(word))
        return HighlightKind.keyword;
    if (spec.types.canFind(word))
        return HighlightKind.typeName;
    if (spec.builtins.canFind(word))
        return HighlightKind.builtin;
    return HighlightKind.normal;
}

private void addStringDetailSpans(
    string line,
    ref HighlightSpan[] spans,
    size_t start,
    size_t end,
    string delimiter)
{
    // 这些 span 比 stringLiteral 更晚加入，因此能在字符串内部显示不同颜色。
    spans ~= HighlightSpan(start, delimiter.length, HighlightKind.stringDelimiter);
    if (end >= start + delimiter.length && end >= delimiter.length &&
        line[end - delimiter.length .. end] == delimiter &&
        end - delimiter.length > start)
    {
        spans ~= HighlightSpan(end - delimiter.length, delimiter.length, HighlightKind.stringDelimiter);
    }

    auto i = start + delimiter.length;
    auto contentEnd = end >= delimiter.length ? end - delimiter.length : end;
    while (i < contentEnd)
    {
        if (line[i] == '\\')
        {
            auto escapeEnd = scanEscapeSequence(line, i, contentEnd);
            spans ~= HighlightSpan(i, escapeEnd - i, HighlightKind.escapeSequence);
            i = escapeEnd;
            continue;
        }
        ++i;
    }
}

private size_t scanEscapeSequence(string line, size_t start, size_t limit)
{
    auto i = start + 1;
    if (i >= limit)
        return i;

    auto ch = line[i++];
    if ((ch == 'x' || ch == 'u' || ch == 'U') && i < limit)
    {
        auto maxDigits = ch == 'x' ? 2 : (ch == 'u' ? 4 : 8);
        auto count = 0;
        while (i < limit && count < maxDigits && isHexDigit(line[i]))
        {
            ++i;
            ++count;
        }
    }
    return i;
}

private void addTodoSpans(
    string line,
    ref HighlightSpan[] spans,
    size_t start,
    size_t end,
    LanguageSpec spec)
{
    foreach (word; spec.todoWords)
    {
        auto search = start;
        while (search < end)
        {
            auto found = indexOf(line[search .. end], word);
            if (found < 0)
                break;
            auto at = search + cast(size_t) found;
            spans ~= HighlightSpan(at, word.length, HighlightKind.todo);
            search = at + word.length;
        }
    }
}

private void addMacroNameSpan(string line, ref HighlightSpan[] spans, LanguageSpec spec)
{
    foreach (keyword; spec.macroDefinitionKeywords)
    {
        auto stripped = line.stripLeft;
        auto leading = line.length - stripped.length;
        if (!stripped.startsWith(keyword))
            continue;

        auto i = leading + keyword.length;
        while (i < line.length && isSpace(line[i]))
            ++i;
        auto start = i;
        // 只强调宏定义名，不解析后面的替换体，保持预处理扫描轻量。
        if (i < line.length && isIdentStart(line[i]))
        {
            ++i;
            while (i < line.length && isIdentPart(line[i]))
                ++i;
            spans ~= HighlightSpan(start, i - start, HighlightKind.macroName);
        }
    }
}

private bool isFunctionCall(string line, size_t index)
{
    while (index < line.length && isSpace(line[index]))
        ++index;
    return index < line.length && line[index] == '(';
}

private bool isConstantIdentifier(string word, LanguageSpec spec)
{
    if (spec.constantPattern != "upper")
        return false;
    bool hasLetter;
    foreach (ch; word)
    {
        if (ch >= 'A' && ch <= 'Z')
        {
            hasLetter = true;
            continue;
        }
        if (isDigit(ch) || ch == '_')
            continue;
        return false;
    }
    return hasLetter && word.length > 1;
}

private bool isProtectedBySyntax(HighlightSpan[] spans, size_t index)
{
    foreach (span; spans)
    {
        if (index < span.start || index >= span.start + span.length)
            continue;
        return span.kind == HighlightKind.comment ||
            span.kind == HighlightKind.stringLiteral ||
            span.kind == HighlightKind.preprocessor;
    }
    return false;
}

private HighlightKind bracketKindForDepth(int depth)
{
    final switch (depth % 6)
    {
        case 0: return HighlightKind.bracket0;
        case 1: return HighlightKind.bracket1;
        case 2: return HighlightKind.bracket2;
        case 3: return HighlightKind.bracket3;
        case 4: return HighlightKind.bracket4;
        case 5: return HighlightKind.bracket5;
    }
}

private bool isBracket(char ch)
{
    return isOpeningBracket(ch) || isClosingBracket(ch);
}

private bool isOpeningBracket(char ch)
{
    return ch == '(' || ch == '[' || ch == '{';
}

private bool isClosingBracket(char ch)
{
    return ch == ')' || ch == ']' || ch == '}';
}

private string tripleStringAt(string line, size_t index, LanguageSpec spec)
{
    foreach (delimiter; spec.tripleStrings)
        if (startsAt(line, index, delimiter))
            return delimiter;
    return "";
}

private string stringDelimiterAt(string line, size_t index, LanguageSpec spec)
{
    foreach (delimiter; spec.stringDelimiters)
        if (startsAt(line, index, delimiter))
            return delimiter;
    return "";
}

private bool startsAt(string text, size_t index, string needle)
{
    return needle.length &&
        index + needle.length <= text.length &&
        text[index .. index + needle.length] == needle;
}

private bool isIdentStart(char ch)
{
    return isAsciiAlpha(ch) || ch == '_';
}

private bool isIdentPart(char ch)
{
    return isIdentStart(ch) || isDigit(ch);
}

private bool isAsciiAlpha(char ch)
{
    return (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z');
}

private bool isDigit(char ch)
{
    return ch >= '0' && ch <= '9';
}

private bool isHexDigit(char ch)
{
    return isDigit(ch) ||
        (ch >= 'A' && ch <= 'F') ||
        (ch >= 'a' && ch <= 'f');
}

private bool isSpace(char ch)
{
    return ch == ' ' || ch == '\t';
}

private bool isOperatorChar(char ch)
{
    enum chars = "+-*/%=!<>|&^~?:.,;()[]{}";
    return chars.canFind(ch);
}

unittest
{
    auto py = parseLanguageSpec(`{
        "id":"python","name":"Python","extensions":[".py"],
        "lineComment":"#","blockCommentStart":"","blockCommentEnd":"",
        "stringDelimiters":["\"", "'"],"tripleStrings":["\"\"\"", "'''"],
        "preprocessorPrefix":"","keywords":["def","class","import"],
        "types":[],"builtins":["print"],
        "todoWords":["TODO","FIXME","NOTE"],"decoratorPrefix":"@",
        "functionCall":true,"constantPattern":"upper",
        "macroDefinitionKeywords":[]
    }`);
    assert(detectLanguage("x.py", [py]).id == "python");
    auto spans = highlightLine(`def f(): # 你好`, py);
    assert(spans.canFind!(s => s.kind == HighlightKind.keyword));
    assert(spans.canFind!(s => s.kind == HighlightKind.comment));
    spans = highlightLine(`"""hello"""`, py);
    assert(spans.canFind!(s => s.kind == HighlightKind.stringLiteral));

    spans = highlightLine(`foo({a: [1, 2]})`, py);
    assert(highlightAt(spans, 3) == HighlightKind.bracket0);
    assert(highlightAt(spans, 4) == HighlightKind.bracket1);
    assert(highlightAt(spans, 8) == HighlightKind.bracket2);
    assert(highlightAt(spans, 13) == HighlightKind.bracket2);
    assert(highlightAt(spans, 14) == HighlightKind.bracket1);
    assert(highlightAt(spans, 15) == HighlightKind.bracket0);

    spans = highlightLine(`s = "{" # }`, py);
    assert(!spans.canFind!(s => s.kind == HighlightKind.bracket0));

    HighlightSpan[] manual = [HighlightSpan(0, 1, HighlightKind.operator)];
    addBracketSpans(`(`, manual);
    assert(highlightAt(manual, 0) == HighlightKind.bracket0);

    spans = highlightLine(`)))`, py);
    assert(spans.canFind!(s => s.kind == HighlightKind.bracket0));

    spans = highlightLine(`"a\nb"`, py);
    assert(highlightAt(spans, 0) == HighlightKind.stringDelimiter);
    assert(spans.canFind!(s => s.kind == HighlightKind.escapeSequence));
    assert(highlightAt(spans, 1) == HighlightKind.stringLiteral);

    spans = highlightLine(`# TODO fix`, py);
    assert(spans.canFind!(s => s.kind == HighlightKind.todo));

    spans = highlightLine(`print(x); foo (x)`, py);
    assert(highlightAt(spans, 0) == HighlightKind.builtin);
    assert(spans.canFind!(s => s.kind == HighlightKind.functionName && s.start == 10));

    spans = highlightLine(`@dataclass`, py);
    assert(highlightAt(spans, 0) == HighlightKind.annotation);

    spans = highlightLine(`MAX_SIZE = 10`, py);
    assert(highlightAt(spans, 0) == HighlightKind.constant);

    auto cpp = parseLanguageSpec(`{
        "id":"cpp","name":"C++","extensions":[".cpp"],
        "lineComment":"//","blockCommentStart":"/*","blockCommentEnd":"*/",
        "stringDelimiters":["\"", "'"],"tripleStrings":[],
        "preprocessorPrefix":"#","keywords":[],"types":[],"builtins":[],
        "todoWords":["TODO"],"decoratorPrefix":"","functionCall":true,
        "constantPattern":"upper","macroDefinitionKeywords":["#define"]
    }`);
    spans = highlightLine(`#define LIMIT 10`, cpp);
    assert(spans.canFind!(s => s.kind == HighlightKind.macroName));
}
