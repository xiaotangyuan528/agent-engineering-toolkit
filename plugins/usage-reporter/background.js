// Windows Script Host (JScript). Only the sibling daily dispatcher may run.
// Batch mode has no console. Wait for the child so the task reports its exit code.
(function () {
    var probe = WScript.Arguments.length === 1 && WScript.Arguments(0) === "--check";
    if (WScript.Arguments.length && !probe) WScript.Quit(2);
    try {
        var fs = new ActiveXObject("Scripting.FileSystemObject");
        var shell = new ActiveXObject("WScript.Shell");
        var root = fs.GetParentFolderName(WScript.ScriptFullName);
        if (!fs.FileExists(fs.BuildPath(root, "dispatch.ps1"))) WScript.Quit(3);
        shell.CurrentDirectory = root;
        var powershell = fs.BuildPath(fs.GetSpecialFolder(1).Path, "WindowsPowerShell\\v1.0\\powershell.exe");
        var command = "Get-AppxPackage 'OpenAI.CodexPrimaryRuntime*' | Sort-Object Version -Descending | " +
            "ForEach-Object { Join-Path $_.InstallLocation 'dependencies\\native\\powershell\\pwsh.exe' } | " +
            "Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1";
        var run = probe ? "-Command 'exit 23'" : "-File (Join-Path $PWD.Path 'dispatch.ps1')";
        var args = "-NoProfile -NonInteractive";
        var line = '"' + powershell + '" ' + args + ' -Command "$p=' + command +
            '; if(!$p){exit 2}; & $p ' + args + ' ' + run + '; exit $LASTEXITCODE"';
        WScript.Quit(shell.Run(line, 0, true));
    } catch (error) {
        WScript.Quit(4);
    }
}());
