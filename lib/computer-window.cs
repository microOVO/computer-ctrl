using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Automation;

public static class ComputerWindow
{
    delegate bool WindowCallback(IntPtr hwnd, IntPtr state);
    [DllImport("user32.dll")] static extern bool EnumWindows(WindowCallback callback, IntPtr state);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr hwnd, System.Text.StringBuilder title, int length);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out int pid);
    [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();

    [StructLayout(LayoutKind.Sequential)]
    struct Rect { public int Left, Top, Right, Bottom; }

    static readonly int sessionId = GetSessionId();

    static int GetSessionId()
    {
        using (var process = Process.GetCurrentProcess()) return process.SessionId;
    }

    public sealed class Window
    {
        public string Id { get; set; }
        public string Title { get; set; }
        public string Process { get; set; }
        public int Pid { get; set; }
        public bool Minimized { get; set; }
    }

    public sealed class Element
    {
        public string Id { get; set; }
        public string Parent { get; set; }
        public string Name { get; set; }
        public string Role { get; set; }
        public string AutomationId { get; set; }
        public string Value { get; set; }
        public bool Enabled { get; set; }
        public bool Offscreen { get; set; }
        public object Bounds { get; set; }
        public string[] Actions { get; set; }
    }

    static Window Describe(IntPtr hwnd)
    {
        if (!IsWindowVisible(hwnd) || GetAncestor(hwnd, 2) != hwnd) return null;
        int pid;
        GetWindowThreadProcessId(hwnd, out pid);

        var title = new System.Text.StringBuilder(512);
        GetWindowText(hwnd, title, title.Capacity);

        // 受限会话里拿不到别的进程信息是正常的；此时降级为 unknown，而不是把窗口丢掉
        string name = "unknown";
        long started = 0;
        try
        {
            using (var process = Process.GetProcessById(pid))
            {
                if (process.SessionId != sessionId) return null;
                name = process.ProcessName;
                try { started = process.StartTime.ToUniversalTime().Ticks; }
                catch { }
            }
        }
        // 受限会话里 GetProcessById 常抛 ArgumentException（进程查不到），
        // 这不能当作"窗口不存在"，否则整张窗口列表会被清空。
        catch (ArgumentException) { }
        catch (InvalidOperationException) { }
        catch (System.ComponentModel.Win32Exception) { }
        catch (UnauthorizedAccessException) { }

        return new Window {
            Id = String.Format(CultureInfo.InvariantCulture, "{0:X}:{1}:{2}", hwnd.ToInt64(), pid, started),
            Title = title.ToString(), Process = name, Pid = pid, Minimized = IsIconic(hwnd)
        };
    }

    public static Window[] List()
    {
        var windows = new List<Window>();
        EnumWindows(delegate(IntPtr hwnd, IntPtr state)
        {
            Window window = Describe(hwnd);
            if (window != null && window.Title.Length > 0) windows.Add(window);
            return windows.Count < 200;
        }, IntPtr.Zero);
        return windows.ToArray();
    }

    static IntPtr Resolve(string id)
    {
        long handle;
        int separator = id.IndexOf(':');
        if (separator < 1 || !Int64.TryParse(id.Substring(0, separator), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out handle))
            throw new ArgumentException("Use a window ID from list_windows.");
        var hwnd = new IntPtr(handle);
        Window window = Describe(hwnd);
        if (window == null || window.Id != id)
            throw new InvalidOperationException("Window is unavailable. Call list_windows again.");
        return hwnd;
    }

    public static object Observe(string id, bool screenshot)
    {
        SetProcessDPIAware();
        IntPtr hwnd = Resolve(id);
        var elements = new List<Element>();
        foreach (var entry in Walk(hwnd))
        {
            try
            {
                var element = entry.Item1;
                var control = element.Current;
                bool protectedField = control.IsPassword;
                object pattern;
                ValuePattern value = null;
                if (!protectedField && element.TryGetCurrentPattern(ValuePattern.Pattern, out pattern))
                    value = (ValuePattern)pattern;

                string valueText = value == null ? null : value.Current.Value;
                var actions = new List<string>();
                if (element.TryGetCurrentPattern(InvokePattern.Pattern, out pattern) ||
                    element.TryGetCurrentPattern(TogglePattern.Pattern, out pattern) ||
                    element.TryGetCurrentPattern(SelectionItemPattern.Pattern, out pattern))
                    actions.Add("click");
                if (value != null && !value.Current.IsReadOnly) actions.Add("set_text");
                var bounds = control.BoundingRectangle;

                elements.Add(new Element {
                    Id = Id(element), Parent = entry.Item2,
                    Role = control.ControlType.ProgrammaticName, Name = protectedField ? "" : Limit(control.Name),
                    AutomationId = Limit(control.AutomationId), Value = Limit(valueText),
                    Enabled = control.IsEnabled, Offscreen = control.IsOffscreen,
                    Bounds = bounds.IsEmpty ? null : new { X = bounds.X, Y = bounds.Y, Width = bounds.Width, Height = bounds.Height },
                    Actions = actions.ToArray()
                });
            }
            catch (ElementNotAvailableException) { }
        }

        string png = null;
        string screenshotError = null;
        if (screenshot)
        {
            try { png = Capture(hwnd); }
            catch (InvalidOperationException error) { screenshotError = error.Message; }
        }
        return new { window = Describe(hwnd), elements = elements, screenshot = png, screenshotError = screenshotError };
    }

    public static void Act(string id, string elementId, string action, string text)
    {
        IntPtr hwnd = Resolve(id);
        foreach (var entry in Walk(hwnd))
        {
            var element = entry.Item1;
            if (Id(element) != elementId) continue;
            Resolve(id);
            if (!element.Current.IsEnabled) throw new InvalidOperationException("The control is disabled.");
            object pattern;
            if (action == "set_text")
            {
                if (element.Current.IsPassword || !element.TryGetCurrentPattern(ValuePattern.Pattern, out pattern))
                    throw new InvalidOperationException("The control does not expose an editable text value.");
                var value = (ValuePattern)pattern;
                if (value.Current.IsReadOnly) throw new InvalidOperationException("The control is read-only.");
                value.SetValue(text);
            }
            else if (element.TryGetCurrentPattern(InvokePattern.Pattern, out pattern))
                ((InvokePattern)pattern).Invoke();
            else if (element.TryGetCurrentPattern(TogglePattern.Pattern, out pattern))
                ((TogglePattern)pattern).Toggle();
            else if (element.TryGetCurrentPattern(SelectionItemPattern.Pattern, out pattern))
                ((SelectionItemPattern)pattern).Select();
            else
                throw new InvalidOperationException("The control does not expose a click action.");
            return;
        }
        throw new InvalidOperationException("Control is unavailable. Call observe_window again.");
    }

    static IEnumerable<Tuple<AutomationElement, string>> Walk(IntPtr hwnd)
    {
        var queue = new Queue<Tuple<AutomationElement, string>>();
        queue.Enqueue(Tuple.Create(AutomationElement.FromHandle(hwnd), (string)null));
        var walker = TreeWalker.ControlViewWalker;
        for (int visited = 0; queue.Count > 0 && visited < 160; visited++)
        {
            var entry = queue.Dequeue();
            yield return entry;
            try
            {
                string parent = Id(entry.Item1);
                AutomationElement child = walker.GetFirstChild(entry.Item1);
                while (child != null && queue.Count + visited < 159)
                {
                    queue.Enqueue(Tuple.Create(child, parent));
                    child = walker.GetNextSibling(child);
                }
            }
            catch (ElementNotAvailableException) { }
        }
    }

    static string Id(AutomationElement element) { return String.Join(".", element.GetRuntimeId()); }

    static string Limit(string value)
    {
        return value != null && value.Length > 4096 ? value.Substring(0, 4096) : value;
    }

    static string Capture(IntPtr hwnd)
    {
        Rect rect;
        if (IsIconic(hwnd) || !GetWindowRect(hwnd, out rect))
            throw new InvalidOperationException("Restore the window before capturing it.");
        int width = rect.Right - rect.Left;
        int height = rect.Bottom - rect.Top;
        if (width < 1 || height < 1 || (long)width * height > 24000000)
            throw new InvalidOperationException("Window dimensions exceed the capture limit.");

        using (var bitmap = new Bitmap(width, height, PixelFormat.Format24bppRgb))
        {
            using (var graphics = Graphics.FromImage(bitmap))
            {
                IntPtr dc = graphics.GetHdc();
                try
                {
                    if (!PrintWindow(hwnd, dc, 2) && !PrintWindow(hwnd, dc, 0))
                        throw new InvalidOperationException("The application did not provide a window image.");
                }
                finally { graphics.ReleaseHdc(dc); }
            }

            double scale = Math.Min(1.0, 1600.0 / Math.Max(width, height));
            using (var preview = new Bitmap(bitmap, Math.Max(1, (int)(width * scale)), Math.Max(1, (int)(height * scale))))
            using (var output = new MemoryStream())
            {
                preview.Save(output, ImageFormat.Png);
                return Convert.ToBase64String(output.ToArray());
            }
        }
    }
}

