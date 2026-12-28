if (!('ConversationUiSmoke' -as [type])) {
    Add-Type @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

public static class ConversationUiSmoke {
    private delegate bool WindowVisitor(IntPtr window, IntPtr state);
    [StructLayout(LayoutKind.Sequential)]
    private struct WindowRect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")]
    private static extern bool EnumWindows(WindowVisitor visitor, IntPtr state);
    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr window, StringBuilder name, int capacity);
    [DllImport("user32.dll")]
    public static extern IntPtr GetDlgItem(IntPtr window, int id);
    [DllImport("user32.dll")]
    public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")]
    public static extern bool IsWindowEnabled(IntPtr window);
    [DllImport("user32.dll")]
    public static extern IntPtr GetWindow(IntPtr window, uint command);
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool GetWindowRect(IntPtr window, out WindowRect rect);
    [DllImport("user32.dll")]
    public static extern bool PrintWindow(IntPtr window, IntPtr destination, uint flags);
    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr SendMessageTimeoutW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam,
                                                      uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern IntPtr SendMessageText(IntPtr window, uint message, IntPtr wParam, StringBuilder text,
                                                   uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool PostMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);

    public static IntPtr FindWindowForProcess(uint processId) {
        return FindWindowForProcess(processId, "Conversation.Daemon.Desktop");
    }

    public static IntPtr FindWindowForProcess(uint processId, string className) {
        IntPtr found = IntPtr.Zero;
        EnumWindows((window, state) => {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner != processId) return true;
            var name = new StringBuilder(128);
            GetClassName(window, name, name.Capacity);
            if (name.ToString() != className) return true;
            found = window;
            return false;
        }, IntPtr.Zero);
        return found;
    }

    public static int Send(IntPtr window, uint message, IntPtr wParam, IntPtr lParam) {
        IntPtr result;
        IntPtr ok = SendMessageTimeoutW(window, message, wParam, lParam, 0x0002, 2000, out result);
        if (ok == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
        return result.ToInt32();
    }

    public static string ReadText(IntPtr window) {
        var text = new StringBuilder(512);
        IntPtr result;
        IntPtr ok = SendMessageText(window, 0x000D, new IntPtr(text.Capacity), text, 0x0002, 2000, out result);
        if (ok == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
        return text.ToString();
    }

    public static string ReadComboItem(IntPtr window, int index) {
        var itemIndex = new IntPtr(index);
        int length = Send(window, 0x0149, itemIndex, IntPtr.Zero);
        if (length < 0 || length > 4096) throw new ArgumentOutOfRangeException(nameof(index));
        var text = new StringBuilder(length + 1);
        IntPtr result;
        IntPtr ok = SendMessageText(window, 0x0148, itemIndex, text, 0x0002, 2000, out result);
        if (ok == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
        if (result.ToInt32() != length) throw new InvalidOperationException("The combo item changed during the test.");
        return text.ToString();
    }

    public static int[] WindowSize(IntPtr window) {
        WindowRect rect;
        if (!GetWindowRect(window, out rect)) throw new Win32Exception(Marshal.GetLastWin32Error());
        return new[] { rect.Right - rect.Left, rect.Bottom - rect.Top };
    }
}
'@
}

$ui = [ConversationUiSmoke]
$commandMessage = 0x0111
$systemCommandMessage = 0x0112
$closeMessage = 0x0010
$trayMessage = 0x8001
$trayDoubleClick = (1 -shl 16) -bor 0x0203
$exitCommand = 202
$startId = 102
$loginId = 103
$tokenId = 104
$replyModelId = 110
$replyEffortId = 111
$replyFastId = 112
$memoryModelId = 120
$memoryEffortId = 121
$memoryFastId = 122
$saveId = 131

function Assert-Equal($Actual, $Expected, [string]$Label) {
    if ($Actual -ne $Expected) { throw "$Label expected '$Expected', received '$Actual'." }
}

function Wait-WindowState([Diagnostics.Process]$Process, [string]$Label, [scriptblock]$Satisfied) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt 25 -and !$Process.HasExited) {
        if (& $Satisfied) { return }
        Start-Sleep -Milliseconds 100
    }
    if ($Process.HasExited) { throw "The offline app exited with code $($Process.ExitCode) while waiting for $Label." }
    throw "Timed out waiting for $Label."
}

function Get-Control([IntPtr]$Window, [int]$Id) {
    $control = $ui::GetDlgItem($Window, $Id)
    if ($control -eq [IntPtr]::Zero) { throw "Control $Id is missing." }
    return $control
}

function Test-Enabled([IntPtr]$Window, [int]$Id) {
    return $ui::IsWindowEnabled((Get-Control $Window $Id))
}

function Read-Combo([IntPtr]$Window, [int]$Id) {
    return $ui::Send((Get-Control $Window $Id), 0x0147, 0, 0)
}

function Read-Check([IntPtr]$Window, [int]$Id) {
    return $ui::Send((Get-Control $Window $Id), 0x00F0, 0, 0)
}

function Read-ControlText([IntPtr]$Window, [int]$Id) {
    return $ui::ReadText((Get-Control $Window $Id))
}

function Select-Combo([IntPtr]$Window, [int]$Id, [int]$Index) {
    Assert-Equal (Test-Enabled $Window $Id) $true "Combo $Id is enabled"
    $control = Get-Control $Window $Id
    Assert-Equal ($ui::Send($control, 0x014E, $Index, 0)) $Index "Combo $Id selection"
    [void]$ui::Send($Window, $commandMessage, ((1 -shl 16) -bor $Id), $control)
}

function Click-Button([IntPtr]$Window, [int]$Id) {
    Assert-Equal (Test-Enabled $Window $Id) $true "Button $Id is enabled"
    [void]$ui::Send((Get-Control $Window $Id), 0x00F5, 0, 0)
}

function Post-WindowMessage([IntPtr]$Window, [uint32]$Message, [IntPtr]$WParam = 0, [IntPtr]$LParam = 0) {
    if (!$ui::PostMessageW($Window, $Message, $WParam, $LParam)) { throw "Could not send window message $Message." }
}

function Exit-TestWindow([Diagnostics.Process]$Process, [IntPtr]$Window) {
    Post-WindowMessage $Window $commandMessage $exitCommand
    if (!$Process.WaitForExit(15000)) { throw 'The offline app did not exit cleanly.' }
    Assert-Equal $Process.ExitCode 0 'Offline app exit code'
}
