module editor_files;

import editor_core;

import std.array : join;
import std.file : exists, readText;
static import std.file;
import std.path : absolutePath, baseName, buildNormalizedPath, dirName;

bool editorFileExists(string filename)
{
    return exists(filename);
}

string[] readEditorFileLines(string filename)
{
    auto lines = splitLines(readText(filename));
    return lines.length ? lines : [""];
}

void writeEditorFileLines(string filename, string[] lines)
{
    std.file.write(filename, lines.join("\n"));
}

string currentDirectory()
{
    return absolutePath(std.file.getcwd());
}

string normalizedDirectory(string directory)
{
    return buildNormalizedPath(directory);
}

string saveAsDirectoryForFile(string filename)
{
    return filename.length ? dirName(absolutePath(filename)) : currentDirectory();
}

string defaultSaveAsName(string filename)
{
    return filename.length ? baseName(filename) : "";
}
