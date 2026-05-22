module app;

import editor;
import std.file : exists, getcwd, thisExePath;
import std.process : Config, environment, spawnProcess;
import std.stdio;

int main(string[] args)
{
    version (Windows)
    {
        if (relaunchInWindowsTerminal(args))
            return 0;
    }

    auto filename = args.length > 1 ? args[1] : "";

    try
    {
        auto app = new Editor(filename);
        return app.run();
    }
    catch (Exception ex)
    {
        stderr.writeln("dedit: ", ex.msg);
        return 1;
    }
}

version (Windows)
private bool relaunchInWindowsTerminal(string[] args)
{
    if (environment.get("WT_SESSION") !is null)
        return false;
    if (environment.get("DEDIT_WT_RELAUNCHED") !is null)
        return false;
    if (environment.get("DEDIT_NO_WT") !is null)
        return false;

    auto wtPath = findWindowsTerminal();
    if (!wtPath.length)
        return false;

    string[string] childEnv;
    childEnv["DEDIT_WT_RELAUNCHED"] = "1";

    auto exe = thisExePath();
    string[] command = [
        wtPath,
        "-w", "0",
        "new-tab",
        "--title", "dedit",
        "--startingDirectory", getcwd(),
        exe
    ];
    command ~= args[1 .. $];

    try
    {
        // Windows Terminal 会为子进程创建真实的 WT 会话；当前 cmd 只负责转发启动后退出。
        spawnProcess(command, childEnv, Config.detached);
        return true;
    }
    catch (Exception)
    {
        return false;
    }
}

version (Windows)
private string findWindowsTerminal()
{
    enum bundledPath = `D:\terminal\wt.exe`;
    if (exists(bundledPath))
        return bundledPath;
    return "wt.exe";
}
