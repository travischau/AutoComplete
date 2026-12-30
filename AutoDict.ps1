<#
.SYNOPSIS
    AutoDict - an in-memory auto-completion dictionary driven by global hotkeys.

.DESCRIPTION
    While this script is running (hotkeys work in any application):

      F2            Add the highlighted text to the dictionary, or the whole focused
                    input field if nothing is highlighted (trimmed, duplicates
                    ignored), then press Enter. An empty field does not press Enter.
                    A phone number (1234567890, 123-456-7890 or (123)456-7890) is
                    saved in all three formats; deleting one deletes all three.
      Shift+F2      Delete the most recently added dictionary entry.

      F3            Complete/replace the focused field from the dictionary (ignoring case):
                    - Exact match              : log a perfect match and press Enter.
                    - One entry contains it    : replace the ENTIRE field with that entry
                                                 (e.g. "pl" -> "application").
                    - No entry contains it     : replace with the most similar entry
                                                 if it is >= 60% similar (typo correction).
                    - Several entries tie      : a pop-up list opens; pick one with the
                                                 arrow keys or mouse and press Enter.
                    Every replacement logs what was replaced and what replaced it.
                    Dates are month-day-year with / or - (04/11/2026, 4-1-26). A date or
                    part of one ("11/", "04/1") is never matched by similarity. It must
                    match exactly, or complete to the only entry containing it, with
                    date entries preferred ("11/" -> "04/11/2026"). A date inside other
                    characters ("&01-01-2020:") is matched on the date alone and the
                    whole field is replaced. Other input never fuzzy-matches a date.
                    Pressing F3 again on a word F3 just put in only shows a warning;
                    press F3 once more to accept it (it then counts as a perfect match).

      F4            Open a search box that suggests dictionary entries as you type.
                    Enter replaces the focused field with the highlighted entry.
      Shift+F4      Open a search box to pick a dictionary entry to DELETE.

      Ctrl+Alt+C    Reset the dictionary to the default words.
      Ctrl+Alt+Q    Empty the dictionary and exit.
      Ctrl+Alt+A    Auto mode on/off. Every 0.3 s (-AutoIntervalMs), while you are not typing,
                    F3 runs on the focused field of the window it was turned on in.
                    Perfect matches and blocked words press Enter and it goes on to the
                    next field; anything else pauses: F3 accepts a replaced word, and an
                    empty field waits for Enter, F2 or F3. Clearing the dictionary
                    (Ctrl+Alt+C or C) also turns auto mode off.

    Blocked words: if F2 tries to add one, or F3 matches one, the field is cleared
    and Enter is pressed instead.

    Exact-only words (e.g. 'n/a', 'unknown'): the exact spelling goes through, but
    anything that looks like one (n.a, n7a, "n/a )", unkown) is blocked the same way.

    Guardrail: if the copied text does not look like a single text field (longer
    than -MaxFieldLength, or it has line breaks or tabs), F2/F3/F4 stop and press
    nothing. This catches Ctrl+A highlighting a whole page instead of a field.

    Edit the DEFAULT WORDS and BLOCKED WORDS lists just below the parameters.

    The dictionary only lives in RAM. It is gone when the script closes.

    Console commands (type them while THIS window has focus):
      C = reset to defaults   L = list dictionary   H = help   Q = quit (Ctrl+C also works)

    The field is read by sending Ctrl+A / Ctrl+C and written by sending Ctrl+A / Ctrl+V,
    so it works in any application that supports those shortcuts. After every
    replace the clipboard is cleared. When nothing is replaced (e.g. F2), your
    clipboard text is put back as it was.

    Works with Windows PowerShell 3.0 - 5.1 and PowerShell 7+ (Windows only).

.PARAMETER Threshold
    Minimum similarity (percent) for a fuzzy match. Default 60.

.EXAMPLE
    AutoDict.cmd
    Double-click the launcher next to this script. It runs this script with the
    execution policy bypassed for that run only; no system setting is changed.
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\AutoDict.ps1
.EXAMPLE
    pwsh -File .\AutoDict.ps1 -Threshold 70
#>
[CmdletBinding()]
param(
    [ValidateRange(0, 100)]
    [double]$Threshold = 60,

    # How long to wait for the target application to put text on the clipboard.
    [ValidateRange(50, 5000)]
    [int]$ClipboardTimeoutMs = 300,

    # Small pause between simulated key presses so slower apps keep up.
    [ValidateRange(0, 1000)]
    [int]$KeyDelayMs = 20,

    # How long to wait after pasting before the clipboard is cleared.
    # Raise this if an app still pastes the wrong text.
    [ValidateRange(50, 5000)]
    [int]$PasteDelayMs = 150,

    # Guardrail: copied text longer than this is not treated as a text field
    # (e.g. Ctrl+A highlighted a whole web page). F2/F3/F4 then stop without
    # pressing anything.
    [ValidateRange(1, 100000)]
    [int]$MaxFieldLength = 300,

    # Guardrail: by default, copied text with line breaks or tabs is rejected for
    # the same reason. Use this switch if you work in multi-line text boxes.
    [switch]$AllowMultiline,

    # Exact-only words: how similar (percent, letters only) a word of 4+ letters must
    # be to an exact-only word to count as a look-alike and be blocked.
    [ValidateRange(1, 100)]
    [double]$LookAlikeThreshold = 80,

    # Auto mode (Ctrl+Alt+A): how often it checks the field, and how long the keyboard
    # and mouse must have been idle first (so it never acts while you are typing).
    [ValidateRange(200, 60000)]
    [int]$AutoIntervalMs = 300,
    [ValidateRange(200, 60000)]
    [int]$AutoIdleMs = 200
)

# ===========================================================================
#  DEFAULT WORDS
#  The dictionary starts with these, and goes back to them on Ctrl+Alt+C.
#  One word or phrase per line, in single quotes. Example:
#      'application'
#      'Hello World'
# ===========================================================================
$DefaultWords = @(

)

# ===========================================================================
#  BLOCKED WORDS
#  If F2 tries to add one of these, or F3 matches one of these, the current
#  field is cleared and Enter is pressed instead. Matching ignores case.
#  One word or phrase per line, in single quotes.
# ===========================================================================
$BlockedWords = @(

)

# ===========================================================================
#  EXACT-ONLY WORDS
#  These go through ONLY when spelled exactly like this (capitals ignored).
#  Anything that LOOKS like one of them is blocked instead (field cleared and
#  Enter pressed), so you do not have to list every bad spelling:
#    - same letters once spaces, symbols and digits are removed
#        'n/a'  blocks  n.a  n7a  n/a )  N A  n-a  na
#    - for words of 4+ letters, also close spellings (see -LookAlikeThreshold)
#        'unknown'  blocks  unkown  unknwon  unknown!   (swapped letters count as one typo)
#    - anything F3 would otherwise complete or correct to one of them
#        'n/a'  blocks  n/aa  n/b  n/
#  F3 on the exact spelling is a perfect match (Enter).
#  One word or phrase per line, in single quotes.
# ===========================================================================
$ExactOnlyWords = @(
    'n/a'
    'unknown'
)

# ===========================================================================

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

if ($env:OS -ne 'Windows_NT') {
    Write-Error 'AutoDict needs Windows: it uses Win32 hotkeys, keyboard input and the clipboard.'
    return
}

# Show non-ASCII words correctly in the console.
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# ---------------------------------------------------------------------------
# Native helpers (hotkeys, simulated keys, clipboard, focus, matching)
# Pure P/Invoke, no extra assemblies, so it compiles on PS 3.0 through 7+.
# ---------------------------------------------------------------------------
$NativeVersion = 8
$existingType = 'AutoDict.Native' -as [type]
if ($existingType) {
    $versionField = $existingType.GetField('Version')
    if ($null -eq $versionField -or $versionField.GetValue($null) -ne $NativeVersion) {
        Write-Error 'An older version of AutoDict was loaded in this PowerShell session. Open a new PowerShell window and run the script again.'
        return
    }
}
else {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;

namespace AutoDict
{
    public static class Native
    {
        public const int Version = 8;

        [StructLayout(LayoutKind.Sequential)]
        public struct POINT { public int X; public int Y; }

        [StructLayout(LayoutKind.Sequential)]
        public struct MSG
        {
            public IntPtr hwnd;
            public uint   message;
            public IntPtr wParam;
            public IntPtr lParam;
            public uint   time;
            public POINT  pt;
        }

        // ---- hotkeys / message queue ----
        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool UnregisterHotKey(IntPtr hWnd, int id);

        [DllImport("user32.dll")]
        public static extern bool PeekMessage(out MSG lpMsg, IntPtr hWnd, uint wMsgFilterMin, uint wMsgFilterMax, uint wRemoveMsg);

        // ---- window focus ----
        [DllImport("user32.dll")]
        public static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll")]
        public static extern bool SetForegroundWindow(IntPtr hWnd);

        // ---- keyboard ----
        [DllImport("user32.dll")]
        static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

        [DllImport("user32.dll")]
        static extern uint MapVirtualKey(uint uCode, uint uMapType);

        [DllImport("user32.dll")]
        static extern short GetAsyncKeyState(int vKey);

        const uint KEYEVENTF_EXTENDEDKEY = 0x0001;
        const uint KEYEVENTF_KEYUP       = 0x0002;

        static bool IsExtended(byte vk)
        {
            // Navigation keys that live on the extended part of the keyboard.
            return vk == 0x21 || vk == 0x22 || vk == 0x23 || vk == 0x24 ||  // PgUp PgDn End Home
                   vk == 0x25 || vk == 0x26 || vk == 0x27 || vk == 0x28 ||  // arrows
                   vk == 0x2D || vk == 0x2E;                                // Insert Delete
        }

        public static void Key(byte vk, bool up)
        {
            uint flags = up ? KEYEVENTF_KEYUP : 0u;
            if (IsExtended(vk)) flags |= KEYEVENTF_EXTENDEDKEY;
            byte scan = (byte)MapVirtualKey(vk, 0);
            keybd_event(vk, scan, flags, UIntPtr.Zero);
        }

        public static void Tap(byte vk)
        {
            Key(vk, false);
            Key(vk, true);
        }

        public static void Chord(byte modifier, byte vk)
        {
            Key(modifier, false);
            Key(vk, false);
            Key(vk, true);
            Key(modifier, true);
        }

        // ---- idle time / key state (auto mode) ----
        [StructLayout(LayoutKind.Sequential)]
        struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }

        [DllImport("user32.dll")]
        static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);

        // Milliseconds since the last keyboard or mouse input (any app, including ours).
        public static uint IdleMilliseconds()
        {
            LASTINPUTINFO info = new LASTINPUTINFO();
            info.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
            if (!GetLastInputInfo(ref info)) return 0;
            return unchecked((uint)Environment.TickCount - info.dwTime);
        }

        public static bool IsKeyDown(int vk)
        {
            return (GetAsyncKeyState(vk) & 0x8000) != 0;
        }

        // True while Shift, Ctrl, Alt or a Windows key is physically held down.
        public static bool AnyModifierDown()
        {
            int[] keys = { 0x10, 0x11, 0x12, 0x5B, 0x5C };
            foreach (int k in keys)
                if ((GetAsyncKeyState(k) & 0x8000) != 0) return true;
            return false;
        }

        // ---- clipboard (CF_UNICODETEXT) ----
        [DllImport("user32.dll", SetLastError = true)] static extern bool   OpenClipboard(IntPtr hWndNewOwner);
        [DllImport("user32.dll")]                      static extern bool   CloseClipboard();
        [DllImport("user32.dll")]                      static extern bool   EmptyClipboard();
        [DllImport("user32.dll")]                      static extern IntPtr GetClipboardData(uint uFormat);
        [DllImport("user32.dll")]                      static extern IntPtr SetClipboardData(uint uFormat, IntPtr hMem);
        [DllImport("user32.dll")]                      static extern uint   GetClipboardSequenceNumber();
        [DllImport("kernel32.dll")]                    static extern IntPtr GlobalLock(IntPtr hMem);
        [DllImport("kernel32.dll")]                    static extern bool   GlobalUnlock(IntPtr hMem);
        [DllImport("kernel32.dll")]                    static extern IntPtr GlobalAlloc(uint uFlags, UIntPtr dwBytes);
        [DllImport("kernel32.dll")]                    static extern IntPtr GlobalFree(IntPtr hMem);

        const uint CF_UNICODETEXT = 13;
        const uint GMEM_MOVEABLE  = 0x0002;

        static bool TryOpenClipboard()
        {
            for (int i = 0; i < 20; i++)
            {
                if (OpenClipboard(IntPtr.Zero)) return true;
                Thread.Sleep(8);
            }
            return false;
        }

        public static uint ClipboardSequence()
        {
            return GetClipboardSequenceNumber();
        }

        // Returns null when the clipboard holds no text.
        public static string GetText()
        {
            if (!TryOpenClipboard()) return null;
            try
            {
                IntPtr h = GetClipboardData(CF_UNICODETEXT);
                if (h == IntPtr.Zero) return null;
                IntPtr p = GlobalLock(h);
                if (p == IntPtr.Zero) return null;
                try { return Marshal.PtrToStringUni(p); }
                finally { GlobalUnlock(h); }
            }
            finally { CloseClipboard(); }
        }

        public static bool SetText(string text)
        {
            if (!TryOpenClipboard()) return false;
            try
            {
                EmptyClipboard();
                if (string.IsNullOrEmpty(text)) return true;

                int bytes = (text.Length + 1) * 2;
                IntPtr h = GlobalAlloc(GMEM_MOVEABLE, new UIntPtr((uint)bytes));
                if (h == IntPtr.Zero) return false;

                IntPtr p = GlobalLock(h);
                if (p == IntPtr.Zero) { GlobalFree(h); return false; }
                Marshal.Copy(text.ToCharArray(), 0, p, text.Length);
                Marshal.WriteInt16(p, text.Length * 2, 0);   // null terminator
                GlobalUnlock(h);

                if (SetClipboardData(CF_UNICODETEXT, h) == IntPtr.Zero) { GlobalFree(h); return false; }
                return true;   // the system owns the memory now
            }
            finally { CloseClipboard(); }
        }

        // ---- similarity ----
        public static int Levenshtein(string a, string b)
        {
            if (a.Length == 0) return b.Length;
            if (b.Length == 0) return a.Length;

            int[] prev = new int[b.Length + 1];
            int[] curr = new int[b.Length + 1];
            for (int j = 0; j <= b.Length; j++) prev[j] = j;

            for (int i = 1; i <= a.Length; i++)
            {
                curr[0] = i;
                for (int j = 1; j <= b.Length; j++)
                {
                    int cost = a[i - 1] == b[j - 1] ? 0 : 1;
                    curr[j] = Math.Min(Math.Min(curr[j - 1] + 1, prev[j] + 1), prev[j - 1] + cost);
                }
                int[] t = prev; prev = curr; curr = t;
            }
            return prev[b.Length];
        }

        // Character-by-character alignment of `from` -> `to` (case-SENSITIVE).
        // Costs (doubled to stay whole numbers): same 0, capitals-only change 1,
        // other change 2, add/remove 2, so "w" pairs with "W" rather than another letter.
        // One op per aligned column:
        //   '=' same character      '~' character changed
        //   '-' removed (only in from)   '+' added (only in to)
        static int SubCost(char x, char y)
        {
            if (x == y) return 0;
            if (char.ToLowerInvariant(x) == char.ToLowerInvariant(y)) return 1;
            return 2;
        }

        // Among the alignments with the fewest edits, the one with the fewest colour
        // changes (op kind switches) wins, so matching letters stay together:
        // "race" -> "racecar" is RACE + CAR added, "apple pie" -> "apple" is APPLE
        // + " PIE" removed. Remaining ties put matches first and gaps last.
        const string OpKinds = "=~-+";

        public static string Align(string from, string to)
        {
            int n = from.Length, m = to.Length;
            const long Seg = 1;          // one colour change
            const long Edit = 1L << 20;  // one cost unit outweighs any number of colour changes
            const long Inf = long.MaxValue / 4;
            // best[k][i, j]: best score aligning from[0..i) with to[0..j) ending with op k.
            long[][,] best = new long[4][,];
            for (int k = 0; k < 4; k++)
            {
                best[k] = new long[n + 1, m + 1];
                for (int i = 0; i <= n; i++)
                    for (int j = 0; j <= m; j++) best[k][i, j] = Inf;
            }
            for (int i = 0; i <= n; i++)
                for (int j = 0; j <= m; j++)
                {
                    if (i == 0 && j == 0) continue;
                    for (int k = 0; k < 4; k++)
                    {
                        int pi = i, pj = j; long cost;
                        if (k <= 1)
                        {   // '=' or '~': one character from each side
                            if (i == 0 || j == 0) continue;
                            int c = SubCost(from[i - 1], to[j - 1]);
                            if ((k == 0) != (c == 0)) continue;
                            pi = i - 1; pj = j - 1; cost = c;
                        }
                        else if (k == 2) { if (i == 0) continue; pi = i - 1; cost = 2; }   // '-'
                        else             { if (j == 0) continue; pj = j - 1; cost = 2; }   // '+'
                        long prev;
                        if (pi == 0 && pj == 0) prev = Seg;   // first op starts the first run
                        else
                        {
                            prev = Inf;
                            for (int t = 0; t < 4; t++)
                            {
                                long v = best[t][pi, pj];
                                if (v >= Inf) continue;
                                if (t != k) v += Seg;
                                if (v < prev) prev = v;
                            }
                            if (prev >= Inf) continue;
                        }
                        best[k][i, j] = prev + cost * Edit;
                    }
                }

            // Walk back from the end. On ties, prefer a gap at the end ('+', '-'),
            // so matches come first; inside, prefer staying in the same run.
            System.Text.StringBuilder ops = new System.Text.StringBuilder();
            int a = n, b = m;
            int cur = -1;
            int[] endOrder = { 3, 2, 0, 1 };
            if (n > 0 || m > 0)
            {
                long bestEnd = Inf;
                foreach (int k in endOrder)
                    if (best[k][n, m] < bestEnd) { bestEnd = best[k][n, m]; cur = k; }
            }
            while (a > 0 || b > 0)
            {
                ops.Append(OpKinds[cur]);
                int pa = a, pb = b; long cost;
                if (cur <= 1) { pa--; pb--; cost = SubCost(from[a - 1], to[b - 1]); }
                else if (cur == 2) { pa--; cost = 2; }
                else { pb--; cost = 2; }
                long need = best[cur][a, b] - cost * Edit;
                int next = -1;
                if (pa > 0 || pb > 0)
                {
                    // Same run first, then the end order.
                    int[] order = { cur, 3, 2, 0, 1 };
                    foreach (int t in order)
                    {
                        long v = best[t][pa, pb];
                        if (v >= Inf) continue;
                        if (t != cur) v += Seg;
                        if (v == need) { next = t; break; }
                    }
                }
                a = pa; b = pb; cur = next;
            }
            char[] arr = ops.ToString().ToCharArray();
            Array.Reverse(arr);
            return new string(arr);
        }

        // Like Similarity, but swapping two neighbouring characters counts as ONE edit
        // ("unknwon" vs "unknown" = 1 edit). Used for exact-only look-alikes.
        public static double SwapSimilarity(string a, string b)
        {
            a = a.ToLowerInvariant();
            b = b.ToLowerInvariant();
            int n = a.Length, m = b.Length;
            int max = Math.Max(n, m);
            if (max == 0) return 100.0;
            int[,] d = new int[n + 1, m + 1];
            for (int i = 0; i <= n; i++) d[i, 0] = i;
            for (int j = 0; j <= m; j++) d[0, j] = j;
            for (int i = 1; i <= n; i++)
                for (int j = 1; j <= m; j++)
                {
                    int cost = a[i - 1] == b[j - 1] ? 0 : 1;
                    int v = Math.Min(Math.Min(d[i - 1, j] + 1, d[i, j - 1] + 1), d[i - 1, j - 1] + cost);
                    if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1])
                        v = Math.Min(v, d[i - 2, j - 2] + 1);
                    d[i, j] = v;
                }
            return (1.0 - (double)d[n, m] / max) * 100.0;
        }

        // Case-insensitive similarity in percent (0-100).
        public static double Similarity(string a, string b)
        {
            a = a.ToLowerInvariant();
            b = b.ToLowerInvariant();
            int max = Math.Max(a.Length, b.Length);
            if (max == 0) return 100.0;
            return (1.0 - (double)Levenshtein(a, b) / max) * 100.0;
        }

        class Hit { public string Word; public int Rank; public double Score; public int Index; }

        // Suggestions for a typed query, best first (ignoring case):
        //   1. entries that START with the query
        //   2. entries that CONTAIN the query
        //   3. only if nothing contains it: entries at least `threshold` percent similar
        // Within a group: most similar first, then dictionary order.
        // An empty query returns every entry in dictionary order.
        public static string[] RankMatches(string[] words, string query, double threshold)
        {
            if (words == null) return new string[0];
            query = (query ?? "").Trim();
            if (query.Length == 0) return (string[])words.Clone();

            List<Hit> hits = new List<Hit>();
            for (int i = 0; i < words.Length; i++)
            {
                int pos = words[i].IndexOf(query, StringComparison.OrdinalIgnoreCase);
                if (pos >= 0)
                    hits.Add(new Hit { Word = words[i], Rank = pos == 0 ? 0 : 1, Score = Similarity(query, words[i]), Index = i });
            }
            if (hits.Count == 0)
            {
                for (int i = 0; i < words.Length; i++)
                {
                    double s = Similarity(query, words[i]);
                    if (s >= threshold) hits.Add(new Hit { Word = words[i], Rank = 2, Score = s, Index = i });
                }
            }
            hits.Sort(delegate (Hit x, Hit y)
            {
                int c = x.Rank.CompareTo(y.Rank);
                if (c != 0) return c;
                c = y.Score.CompareTo(x.Score);
                if (c != 0) return c;
                return x.Index.CompareTo(y.Index);
            });

            string[] result = new string[hits.Count];
            for (int i = 0; i < hits.Count; i++) result[i] = hits[i].Word;
            return result;
        }
    }
}
'@
}

# Windows Forms is used for the pop-ups.
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
try { [System.Windows.Forms.Application]::EnableVisualStyles() } catch { }

# ---------------------------------------------------------------------------
# Constants and state
# ---------------------------------------------------------------------------
$WM_HOTKEY    = 0x0312
$PM_REMOVE    = 0x0001

$MOD_ALT      = 0x0001
$MOD_CONTROL  = 0x0002
$MOD_SHIFT    = 0x0004
$MOD_NOREPEAT = 0x4000   # holding the keys down does not repeat the hotkey

$VK_BACK    = 0x08
$VK_RETURN  = 0x0D
$VK_CONTROL = 0x11
$VK_END     = 0x23
$VK_A       = 0x41
$VK_C       = 0x43
$VK_Q       = 0x51
$VK_V       = 0x56
$VK_F2      = 0x71
$VK_F3      = 0x72
$VK_F4      = 0x73

# Insertion-ordered list (last item = most recently added) + case-insensitive set for duplicate checks.
$script:Dictionary    = New-Object 'System.Collections.Generic.List[string]'
$script:DictionarySet = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)

# Blocked words, trimmed, case-insensitive.
$script:BlockedSet = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($w in $BlockedWords) {
    if ($null -ne $w -and ([string]$w).Trim().Length -gt 0) { [void]$script:BlockedSet.Add(([string]$w).Trim()) }
}

# Exact-only words, trimmed, duplicates removed (capitals ignored).
$script:ExactOnly = New-Object 'System.Collections.Generic.List[string]'
foreach ($w in $ExactOnlyWords) {
    if ($null -eq $w) { continue }
    $word = ([string]$w).Trim()
    if ($word.Length -eq 0) { continue }
    $dup = $false
    foreach ($e in $script:ExactOnly) { if ([string]::Equals($e, $word, [System.StringComparison]::OrdinalIgnoreCase)) { $dup = $true } }
    if (-not $dup) { $script:ExactOnly.Add($word) }
}

$script:Running = $true
$script:ClipboardCleared = $false

# The word F3 most recently put into a field (Word, From, Window, Warned), or $null.
# Used to warn before a second F3 treats that word as a perfect match and presses Enter.
$script:JustReplaced = $null

# How the last F3 run ended, for auto mode:
#   Perfect, Blocked (cleared + Enter), Replaced, Empty, NoMatch, NotAField,
#   Cancelled (tie pop-up), Warned (double-F3 warning), Error.
$script:F3Outcome = 'NoMatch'

# Auto mode state (Ctrl+Alt+A).
$script:Auto = @{
    On           = $false
    Window       = [IntPtr]::Zero   # the window auto mode is locked to
    Paused       = $false
    Reason       = ''
    EnterWasDown = $false           # to spot a NEW Enter press while paused
    LastTick     = 0                # ms on $script:AutoClock
    Away         = $false           # another window is in front (logged once)
}
$script:AutoClock = [System.Diagnostics.Stopwatch]::StartNew()

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
function Write-Log {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Message,
        [ValidateSet('INFO', 'ADDED', 'SKIPPED', 'DELETED', 'BLOCKED', 'RESET', 'PERFECT', 'REPLACE', 'NOMATCH', 'WARN', 'ERROR', 'AUTO')]
        [string]$Level = 'INFO'
    )
    $colors = @{
        INFO    = 'Gray'
        ADDED   = 'Green'
        SKIPPED = 'Yellow'
        DELETED = 'DarkYellow'
        BLOCKED = 'Red'
        RESET   = 'Cyan'
        PERFECT = 'Cyan'
        REPLACE = 'Magenta'
        NOMATCH = 'Yellow'
        WARN    = 'Yellow'
        ERROR   = 'Red'
        AUTO    = 'DarkCyan'
    }
    $line = '[{0}] [{1,-7}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message
    Write-Host $line -ForegroundColor $colors[$Level]
}

# Colours for the character-level replace log.
$DiffColors = @{
    Same    = 'White'      # unchanged character
    Changed = 'DarkYellow' # character changed (shown on both lines)
    Removed = 'Red'        # only in what you typed
    Added   = 'Green'      # only in the dictionary word
    Gap     = 'DarkGray'   # background of the placeholder that keeps the lines aligned
}

# Two aligned REPLACE lines, coloured character by character:
#   Replaced : what was typed      (red = removed, yellow = changed)
#   With     : the dictionary word (green = added,  yellow = changed)
# A grey block marks where the other line has a character this one does not.
function Write-ReplaceDiff([string]$From, [string]$To, [string]$Detail) {
    # Shown in capitals (display only; the field gets the real text). Compared in
    # capitals too, so differences that are only capitals are not highlighted.
    $From = $From.ToUpperInvariant()
    $To   = $To.ToUpperInvariant()
    $ops = [AutoDict.Native]::Align($From, $To)
    $stamp = Get-Date -Format 'HH:mm:ss'

    foreach ($side in 'From', 'To') {
        $label = if ($side -eq 'From') { 'Replaced : ' } else { 'With     : ' }
        $text  = if ($side -eq 'From') { $From } else { $To }
        Write-Host ('[{0}] [{1,-7}] {2}' -f $stamp, 'REPLACE', $label) -ForegroundColor Magenta -NoNewline
        Write-Host "'" -ForegroundColor Magenta -NoNewline

        # Build runs of characters that share a colour, then write each run once.
        $i = 0
        $run = ''; $runKind = $null
        $segments = New-Object System.Collections.ArrayList
        foreach ($op in $ops.ToCharArray()) {
            $kind = $null; $ch = $null
            switch ($op) {
                '=' { $kind = 'Same';    $ch = $text[$i]; $i++ }
                '~' { $kind = 'Changed'; $ch = $text[$i]; $i++ }
                '-' { if ($side -eq 'From') { $kind = 'Removed'; $ch = $text[$i]; $i++ } else { $kind = 'Gap'; $ch = ' ' } }
                '+' { if ($side -eq 'To')   { $kind = 'Added';   $ch = $text[$i]; $i++ } else { $kind = 'Gap'; $ch = ' ' } }
            }
            if ($kind -ne $runKind -and $run.Length -gt 0) { [void]$segments.Add(@($runKind, $run)); $run = '' }
            $runKind = $kind
            $run += $ch
        }
        if ($run.Length -gt 0) { [void]$segments.Add(@($runKind, $run)) }

        foreach ($seg in $segments) {
            if ($seg[0] -eq 'Gap') { Write-Host $seg[1] -BackgroundColor $DiffColors.Gap -NoNewline }
            else                   { Write-Host $seg[1] -ForegroundColor $DiffColors[$seg[0]] -NoNewline }
        }

        if ($side -eq 'To') { Write-Host ("'  ({0})" -f $Detail) -ForegroundColor Magenta }
        else                { Write-Host "'" -ForegroundColor Magenta }
    }
}

# ---------------------------------------------------------------------------
# Dictionary helpers
# ---------------------------------------------------------------------------
# Dates are month-day-year with "/" or "-" (the same one both times):
#   04/11/2026  4/11/26  04-11-2026  4-1-26
# Month and day: 1 or 2 digits. Year: 2 or 4 digits.
# The two numbers must be sensible: both 1-31 and at least one of them 1-12.
$DatePattern = '(\d{1,2})([/\-])(\d{1,2})\2(\d{4}|\d{2})'

function Test-DateParts([string]$First, [string]$Second) {
    $a = [int]$First; $b = [int]$Second
    return ($a -ge 1 -and $b -ge 1 -and $a -le 31 -and $b -le 31 -and ($a -le 12 -or $b -le 12))
}

# Is this text exactly one date, and nothing else?
function Test-IsDate([string]$Text) {
    if ($Text.Trim() -notmatch ('^' + $DatePattern + '$')) { return $false }
    return (Test-DateParts $Matches[1] $Matches[3])
}

# Find a date inside other characters, e.g. "&01-01-2020:" -> "01-01-2020".
# Digits right next to it would make it a different number, so they are not allowed.
# Returns the date only if there is exactly one; otherwise $null.
function Find-EmbeddedDate([string]$Text) {
    $found = @()
    foreach ($m in [regex]::Matches($Text, ('(?<!\d)' + $DatePattern + '(?!\d)'))) {
        if (Test-DateParts $m.Groups[1].Value $m.Groups[3].Value) { $found += $m.Value }
    }
    if ($found.Count -eq 1) { return $found[0] }
    return $null
}

# Letters only, lower case: "N/A )" -> "na", "n7a" -> "na".
function Get-LetterSkeleton([string]$Text) {
    return ($Text.ToLowerInvariant() -replace '[^\p{L}]', '')
}

# Check text against the exact-only words.
# Returns $null (not related to any), or @{ Word = <exact-only word>; Exact = $true|$false }.
#   Exact = $true  : spelled exactly like it (capitals ignored) -> goes through
#   Exact = $false : a look-alike -> blocked
function Find-ExactOnly([string]$Text) {
    $t = $Text.Trim()
    foreach ($w in $script:ExactOnly) {
        if ([string]::Equals($w, $t, [System.StringComparison]::OrdinalIgnoreCase)) { return @{ Word = $w; Exact = $true } }
    }
    $sk = Get-LetterSkeleton $t
    if ($sk.Length -eq 0) { return $null }   # no letters at all (numbers, dates): never a look-alike
    foreach ($w in $script:ExactOnly) {
        $wsk = Get-LetterSkeleton $w
        if ($wsk.Length -eq 0) { continue }
        if ($sk -eq $wsk) { return @{ Word = $w; Exact = $false } }
        if ($wsk.Length -ge 4 -and [AutoDict.Native]::SwapSimilarity($sk, $wsk) -ge $LookAlikeThreshold) {
            return @{ Word = $w; Exact = $false }
        }
    }
    return $null
}

function Test-Blocked([string]$Word) { return $script:BlockedSet.Contains($Word.Trim()) }

function Find-Entry([string]$Word) {
    foreach ($w in $script:Dictionary) {
        if ([string]::Equals($w, $Word, [System.StringComparison]::OrdinalIgnoreCase)) { return $w }
    }
    return $null
}

# Phone numbers: 10 digits written as 1234567890, 123-456-7890 or (123)456-7890.
# Returns all three formats if the text is one of them, otherwise $null.
# Saving any one format saves all three, and deleting one deletes all three.
function Get-PhoneFormats([string]$Text) {
    $t = $Text.Trim()
    if ($t -match '^(\d{3})(\d{3})(\d{4})$' -or
        $t -match '^(\d{3})-(\d{3})-(\d{4})$' -or
        $t -match '^\((\d{3})\)(\d{3})-(\d{4})$') {
        $a = $Matches[1]; $b = $Matches[2]; $c = $Matches[3]
        return @(('{0}{1}{2}' -f $a, $b, $c), ('{0}-{1}-{2}' -f $a, $b, $c), ('({0}){1}-{2}' -f $a, $b, $c))
    }
    return $null
}

# Remove an entry (all three formats for a phone number).
# Returns the entries actually removed (empty if none).
function Remove-Entry([string]$Word) {
    $targets = Get-PhoneFormats $Word
    if ($null -eq $targets) { $targets = @($Word) }
    $removed = @()
    foreach ($t in $targets) {
        $existing = Find-Entry $t
        if ($null -eq $existing) { continue }
        [void]$script:Dictionary.Remove($existing)
        [void]$script:DictionarySet.Remove($existing)
        $removed += $existing
    }
    return $removed
}

# Empty the dictionary and load the default words.
function Reset-Dictionary {
    # Clearing the dictionary also stops auto mode.
    if ($script:Auto.On) {
        $script:Auto.On     = $false
        $script:Auto.Paused = $false
        Write-Log 'Auto mode OFF (dictionary cleared).' -Level AUTO
    }
    $removed = $script:Dictionary.Count
    $script:Dictionary.Clear()
    $script:DictionarySet.Clear()
    foreach ($w in $DefaultWords) {
        if ($null -eq $w) { continue }
        $word = ([string]$w).Trim()
        if ($word.Length -eq 0) { continue }
        if (Test-Blocked $word) { Write-Log ("Default word '{0}' is also a blocked word; skipped." -f $word) -Level WARN; continue }
        $forms = Get-PhoneFormats $word
        if ($null -eq $forms) { $forms = @($word) }
        foreach ($f in $forms) { if ($script:DictionarySet.Add($f)) { $script:Dictionary.Add($f) } }
    }
    Write-Log ('Dictionary reset: {0} removed, {1} entries loaded from the default words.' -f $removed, $script:Dictionary.Count) -Level RESET
}

# Everything F3 can match against: the dictionary plus blocked words.
function Get-MatchPool {
    $pool = New-Object 'System.Collections.Generic.List[string]'
    $pool.AddRange($script:Dictionary)
    foreach ($b in $script:BlockedSet) { if (-not $script:DictionarySet.Contains($b)) { $pool.Add($b) } }
    foreach ($e in $script:ExactOnly)  { if (-not $script:DictionarySet.Contains($e) -and -not $script:BlockedSet.Contains($e)) { $pool.Add($e) } }
    return , $pool.ToArray()
}

# ---------------------------------------------------------------------------
# Field helpers (simulated keyboard + clipboard)
# ---------------------------------------------------------------------------
function Wait-Keys { if ($KeyDelayMs -gt 0) { Start-Sleep -Milliseconds $KeyDelayMs } }

# A held Shift/Ctrl/Alt would turn Ctrl+A into Ctrl+Shift+A etc., so wait (briefly) for release.
function Wait-ModifiersReleased {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ([AutoDict.Native]::AnyModifierDown() -and $sw.ElapsedMilliseconds -lt 750) { Start-Sleep -Milliseconds 8 }
}

# Guardrail: does copied text look like the contents of a single text field?
# Returns $null if it does, otherwise a short reason (with a preview) for the log.
# Catches Ctrl+A selecting a whole page, a document, or a list instead of a field.
function Test-FieldText([string]$Text) {
    $problem = $null
    if ($Text.Length -gt $MaxFieldLength) {
        $problem = '{0} characters copied (limit {1})' -f $Text.Length, $MaxFieldLength
    }
    elseif (-not $AllowMultiline -and $Text -match '[\r\n]') {
        $problem = '{0} lines copied' -f ($Text -split '\r\n|\r|\n').Count
    }
    elseif (-not $AllowMultiline -and $Text -match '\t') {
        $problem = 'copied text contains tabs'
    }
    elseif ($Text -match '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]') {
        $problem = 'copied text contains control characters'
    }
    if ($null -eq $problem) { return $null }

    $preview = ($Text -replace '\s+', ' ').Trim()
    if ($preview.Length -gt 40) { $preview = $preview.Substring(0, 40) + '...' }
    return "{0}: '{1}'" -f $problem, $preview
}

# Log a guardrail stop. Nothing is typed or pressed after this.
function Write-NotAField([string]$Hotkey, [string]$Problem) {
    Write-Log ("{0} stopped: that does not look like a text field ({1}). Nothing was pressed. Click into the text field and try again." -f $Hotkey, $Problem) -Level WARN
}

# Wait for the clipboard to change after a copy. Returns its text ('' if not text),
# or $null if nothing was copied within the timeout.
function Wait-ClipboardText([uint32]$Before, [int]$TimeoutMs) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        if ([AutoDict.Native]::ClipboardSequence() -ne $Before) {
            Start-Sleep -Milliseconds 8
            $text = [AutoDict.Native]::GetText()
            if ($null -eq $text) { return '' }
            return $text
        }
        Start-Sleep -Milliseconds 5
    }
    return $null
}

# Select everything in the focused field and copy it. Returns '' for an empty field.
# An empty field copies nothing, so it costs the whole timeout: pass a short one when speed matters.
function Get-FieldText([int]$TimeoutMs = $ClipboardTimeoutMs) {
    Wait-ModifiersReleased
    $before = [AutoDict.Native]::ClipboardSequence()

    [AutoDict.Native]::Chord($VK_CONTROL, $VK_A); Wait-Keys
    [AutoDict.Native]::Chord($VK_CONTROL, $VK_C)

    $text = Wait-ClipboardText $before $TimeoutMs
    # Nothing was copied: most apps copy nothing when the selection is empty.
    if ($null -eq $text) { return '' }
    return $text
}

# Copy only what is currently highlighted (no Ctrl+A).
# Returns $null when nothing is highlighted: most apps copy nothing then.
function Get-SelectedText([int]$TimeoutMs = 100) {
    Wait-ModifiersReleased
    $before = [AutoDict.Native]::ClipboardSequence()
    [AutoDict.Native]::Chord($VK_CONTROL, $VK_C)
    $text = Wait-ClipboardText $before $TimeoutMs
    if ($null -eq $text -or $text.Trim().Length -eq 0) { return $null }
    return $text
}

# Replace the ENTIRE contents of the focused field.
# The clipboard is cleared afterwards, so nothing old can be pasted by mistake.
function Set-FieldText([string]$Text) {
    Wait-ModifiersReleased

    # Put the word on the clipboard and read it back, so we never paste stale text.
    $ok = $false
    for ($try = 0; $try -lt 5 -and -not $ok; $try++) {
        if ([AutoDict.Native]::SetText($Text)) {
            Start-Sleep -Milliseconds 5
            $ok = ([AutoDict.Native]::GetText() -ceq $Text)
        }
        if (-not $ok) { Start-Sleep -Milliseconds 15 }
    }
    if (-not $ok) {
        Write-Log 'Could not put the word on the clipboard; field was not replaced.' -Level ERROR
        return $false
    }

    [AutoDict.Native]::Chord($VK_CONTROL, $VK_A); Wait-Keys
    [AutoDict.Native]::Chord($VK_CONTROL, $VK_V)
    Start-Sleep -Milliseconds $PasteDelayMs   # let the target app finish pasting before clearing

    [void][AutoDict.Native]::SetText('')      # clear the clipboard
    $script:ClipboardCleared = $true
    return $true
}

# Collapse any selection (so Enter cannot overwrite it) and press Enter.
function Send-Enter {
    Wait-ModifiersReleased
    [AutoDict.Native]::Tap($VK_END); Wait-Keys
    [AutoDict.Native]::Tap($VK_RETURN)
}

# Empty the focused field, then press Enter.
function Clear-FieldAndEnter {
    Wait-ModifiersReleased
    [AutoDict.Native]::Chord($VK_CONTROL, $VK_A); Wait-Keys
    [AutoDict.Native]::Tap($VK_BACK); Wait-Keys
    [AutoDict.Native]::Tap($VK_RETURN)
}

# Run an action while preserving the user's clipboard text.
# If the action replaced a field, the clipboard stays cleared instead of being restored.
function Invoke-WithClipboardSaved([scriptblock]$Action) {
    $saved = [AutoDict.Native]::GetText()
    $script:ClipboardCleared = $false
    try {
        & $Action
    }
    finally {
        if (-not $script:ClipboardCleared -and $null -ne $saved) { [void][AutoDict.Native]::SetText($saved) }
    }
}

# Give focus back to the window that was in front before a pop-up.
# Waits only until that window is really in front again (at most 150 ms).
function Restore-Focus([IntPtr]$Window) {
    if ($Window -eq [IntPtr]::Zero) { return }
    [void][AutoDict.Native]::SetForegroundWindow($Window)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ([AutoDict.Native]::GetForegroundWindow() -ne $Window -and $sw.ElapsedMilliseconds -lt 150) {
        Start-Sleep -Milliseconds 5
    }
    Start-Sleep -Milliseconds 15   # let the window give keyboard focus back to its field
}

# Replace the field with a word and log the before/after on two aligned lines.
# A blocked word clears the field and presses Enter instead.
# -Window: when given (F3 only), remember the replacement for the double-F3 warning.
function Complete-Field([string]$Typed, [string]$Word, [string]$Detail, [IntPtr]$Window = [IntPtr]::Zero) {
    if (Test-Blocked $Word) {
        Write-Log ("'{0}' matched blocked word '{1}'. Field cleared and Enter pressed." -f $Typed, $Word) -Level BLOCKED
        Clear-FieldAndEnter
        $script:F3Outcome = 'Blocked'
        return
    }
    # Exact-only words are never completed or corrected to: only the exact spelling
    # counts (handled before this), so any other way of reaching one is blocked.
    $exactOnly = Find-ExactOnly $Word
    if ($null -ne $exactOnly -and $exactOnly.Exact -and -not [string]::Equals($Typed.Trim(), $Word, [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-Log ("'{0}' matched exact-only word '{1}' but is not spelled exactly. Field cleared and Enter pressed." -f $Typed, $exactOnly.Word) -Level BLOCKED
        Clear-FieldAndEnter
        $script:F3Outcome = 'Blocked'
        return
    }
    $script:F3Outcome = 'Error'
    if (Set-FieldText $Word) {
        $script:F3Outcome = 'Replaced'
        # Aligned lines, coloured per character: green added, red removed, yellow changed.
        Write-ReplaceDiff $Typed $Word $Detail
        if ($Window -ne [IntPtr]::Zero) {
            $script:JustReplaced = @{ Word = $Word; From = $Typed; Window = $Window; Warned = $false }
        }
    }
}

# ---------------------------------------------------------------------------
# Pop-up picker
#   -Search : a text box on top; the list shows suggestions as you type.
#   default : just the list of the given words.
# Arrow keys / mouse to move, Enter or double-click to choose, Esc to cancel.
# Returns the chosen word, or $null.
# ---------------------------------------------------------------------------
function Show-Picker {
    param(
        [string]$Title,
        [string]$Prompt,
        [string[]]$Words,
        [switch]$Search,

        # Build the window and dispose it without showing it (done once at startup).
        [switch]$Warmup
    )

    $form = New-Object System.Windows.Forms.Form
    try {
        $form.Text            = $Title
        $form.StartPosition   = 'CenterScreen'
        $form.FormBorderStyle = 'SizableToolWindow'   # drag the edges to resize
        $form.TopMost         = $true
        $form.ShowInTaskbar   = $false
        $form.MinimizeBox     = $false
        $form.MaximizeBox     = $false
        $form.Tag             = @{ Words = $Words; Threshold = $Threshold }

        $font = New-Object System.Drawing.Font('Segoe UI', 11)

        $list = New-Object System.Windows.Forms.ListBox
        $list.Name           = 'list'
        $list.Dock           = 'Fill'
        $list.IntegralHeight = $false
        $list.Font           = $font
        foreach ($w in $Words) { [void]$list.Items.Add($w) }
        if ($list.Items.Count -gt 0) { $list.SelectedIndex = 0 }

        $label = New-Object System.Windows.Forms.Label
        $label.Name     = 'label'
        $label.Dock     = 'Top'
        $label.AutoSize = $false
        $label.Padding  = New-Object System.Windows.Forms.Padding(6, 4, 6, 4)
        $label.Text     = $Prompt

        # Docking: the control added LAST docks first, so add Fill, then the Top ones bottom-up.
        $form.Controls.Add($list)

        if ($Search) {
            $box = New-Object System.Windows.Forms.TextBox
            $box.Name = 'search'
            $box.Dock = 'Top'
            $box.Font = $font
            $form.Controls.Add($box)

            # Refresh suggestions on every keystroke.
            $box.add_TextChanged({
                param($sender, $e)
                $f = $sender.FindForm()
                $l = $f.Controls['list']
                $matches_ = [AutoDict.Native]::RankMatches($f.Tag.Words, $sender.Text, $f.Tag.Threshold)
                $l.BeginUpdate()
                $l.Items.Clear()
                foreach ($m in $matches_) { [void]$l.Items.Add($m) }
                if ($l.Items.Count -gt 0) { $l.SelectedIndex = 0 }
                $l.EndUpdate()
            })

            # Keep typing in the box while arrows/Page keys move the list highlight.
            $box.add_KeyDown({
                param($sender, $e)
                $f = $sender.FindForm()
                $l = $f.Controls['list']
                $k = $e.KeyCode
                $step = 0
                if     ($k -eq [System.Windows.Forms.Keys]::Down)     { $step = 1 }
                elseif ($k -eq [System.Windows.Forms.Keys]::Up)       { $step = -1 }
                elseif ($k -eq [System.Windows.Forms.Keys]::PageDown) { $step = 8 }
                elseif ($k -eq [System.Windows.Forms.Keys]::PageUp)   { $step = -8 }
                elseif ($k -eq [System.Windows.Forms.Keys]::Enter) {
                    $e.SuppressKeyPress = $true
                    if ($null -ne $l.SelectedItem) { $f.DialogResult = [System.Windows.Forms.DialogResult]::OK }
                }
                elseif ($k -eq [System.Windows.Forms.Keys]::Escape) {
                    $e.SuppressKeyPress = $true
                    $f.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
                }
                if ($step -ne 0) {
                    $e.SuppressKeyPress = $true
                    if ($l.Items.Count -gt 0) {
                        $l.SelectedIndex = [Math]::Max(0, [Math]::Min($l.Items.Count - 1, $l.SelectedIndex + $step))
                    }
                }
            })

            # Typing while the list has focus goes back into the search box.
            $list.add_KeyPress({
                param($sender, $e)
                if (-not [char]::IsControl($e.KeyChar)) {
                    $b = $sender.FindForm().Controls['search']
                    $b.Focus()
                    $b.AppendText([string]$e.KeyChar)
                    $e.Handled = $true
                }
            })
        }

        $form.Controls.Add($label)

        $list.add_KeyDown({
            param($sender, $e)
            if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
                $e.SuppressKeyPress = $true
                if ($null -ne $sender.SelectedItem) { $sender.FindForm().DialogResult = [System.Windows.Forms.DialogResult]::OK }
            }
            elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) {
                $e.SuppressKeyPress = $true
                $sender.FindForm().DialogResult = [System.Windows.Forms.DialogResult]::Cancel
            }
        })
        $list.add_MouseDoubleClick({
            param($sender, $e)
            if ($sender.IndexFromPoint($e.Location) -ge 0) {
                $sender.FindForm().DialogResult = [System.Windows.Forms.DialogResult]::OK
            }
        })
        $form.add_Shown({
            param($sender, $e)
            [void][AutoDict.Native]::SetForegroundWindow($sender.Handle)
            $sender.Activate()
            $first = $sender.Controls['search']
            if ($null -eq $first) { $first = $sender.Controls['list'] }
            $sender.ActiveControl = $first
        })

        # ---- size the window from real measurements (works at any display scaling) ----
        [void]$form.Handle; [void]$list.Handle   # create handles so sizes are accurate
        $area = [System.Windows.Forms.Screen]::FromPoint([System.Windows.Forms.Cursor]::Position).WorkingArea

        # Row height: whichever is larger, the list's own value or the measured font height.
        $rowH = [Math]::Max($list.ItemHeight, [System.Windows.Forms.TextRenderer]::MeasureText('Ag', $font).Height + 2)

        # Width: fit the longest word (plus room for the scroll bar), between 520 px and 90% of the screen.
        $longest = 0
        foreach ($w in $Words) {
            $longest = [Math]::Max($longest, [System.Windows.Forms.TextRenderer]::MeasureText([string]$w, $font).Width)
        }
        $width = [Math]::Min([int]($area.Width * 0.9), [Math]::Max(520, $longest + [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth + 40))

        # Label: tall enough for its wrapped text.
        $label.Height = $label.GetPreferredSize((New-Object System.Drawing.Size(($width - 12), 0))).Height + 8

        # Rows: every tied word up to 15 (at least 5); the search box always shows 15.
        $rows = if ($Search) { 15 } else { [Math]::Min([Math]::Max($Words.Count, 5), 15) }
        $extra = if ($Search) { $box.PreferredHeight } else { 0 }
        $height = [Math]::Min([int]($area.Height * 0.85), $label.Height + $extra + $rows * $rowH + 8)

        $form.ClientSize  = New-Object System.Drawing.Size($width, $height)
        $form.MinimumSize = New-Object System.Drawing.Size(300, ($form.Height - $form.ClientSize.Height + $label.Height + $extra + 3 * $rowH))

        if ($Warmup) { return $null }

        $result = $form.ShowDialog()
        if ($result -eq [System.Windows.Forms.DialogResult]::OK -and $null -ne $list.SelectedItem) {
            return [string]$list.SelectedItem
        }
        return $null
    }
    finally {
        $form.Dispose()
    }
}

# ---------------------------------------------------------------------------
# F2 - add to dictionary
# ---------------------------------------------------------------------------
function Invoke-AddEntry {
    Invoke-WithClipboardSaved {
        # Highlighted text wins; with nothing highlighted, use the whole field.
        $selected = Get-SelectedText
        if ($null -ne $selected) {
            $entry = $selected.Trim()
        }
        else {
            $entry = (Get-FieldText).Trim()
        }

        $problem = Test-FieldText $entry
        if ($null -ne $problem) {
            Write-NotAField 'F2' $problem
            return   # no Enter: focus may not be in a text field
        }

        if ($entry.Length -eq 0) {
            Write-Log 'Not added: the input field is empty. Enter was not pressed.' -Level SKIPPED
            return   # nothing to save, so nothing to submit
        }

        $exactOnly = Find-ExactOnly $entry
        if ($null -ne $exactOnly -and $exactOnly.Exact) {
            Write-Log ("Not added: '{0}' is an exact-only word, which F3 always accepts." -f $exactOnly.Word) -Level SKIPPED
        }
        elseif ($null -ne $exactOnly) {
            Write-Log ("Not added: '{0}' looks like exact-only word '{1}' but is not spelled exactly. Field cleared and Enter pressed." -f $entry, $exactOnly.Word) -Level BLOCKED
            Clear-FieldAndEnter
            return
        }
        elseif (Test-Blocked $entry) {
            Write-Log ("Not added: '{0}' is a blocked word. Field cleared and Enter pressed." -f $entry) -Level BLOCKED
            Clear-FieldAndEnter
            return
        }
        elseif ($null -ne ($phone = Get-PhoneFormats $entry)) {
            # Phone number: save all three formats so they are interchangeable.
            $added = @(); $had = @()
            foreach ($f in $phone) {
                if ($script:DictionarySet.Add($f)) { $script:Dictionary.Add($f); $added += $f } else { $had += $f }
            }
            if ($added.Count -eq 0) {
                Write-Log ("Not added: phone number '{0}' is already in the dictionary in all 3 formats." -f $entry) -Level SKIPPED
            }
            else {
                $list = ($added | ForEach-Object { "'$_'" }) -join ', '
                $note = if ($had.Count -gt 0) { '; already had ' + (($had | ForEach-Object { "'$_'" }) -join ', ') } else { '' }
                Write-Log ("Added phone number: {0}  ({1} format(s){2}; dictionary size: {3})" -f $list, $added.Count, $note, $script:Dictionary.Count) -Level ADDED
            }
        }
        elseif ($script:DictionarySet.Contains($entry)) {
            Write-Log ("Not added: '{0}' is already in the dictionary (as '{1}')." -f $entry, (Find-Entry $entry)) -Level SKIPPED
        }
        else {
            [void]$script:DictionarySet.Add($entry)
            $script:Dictionary.Add($entry)
            # Shown in capitals (display only; the dictionary keeps the real text).
            Write-Log ("Added: '{0}'  ({1} characters; dictionary size: {2})" -f $entry.ToUpperInvariant(), $entry.Length, $script:Dictionary.Count) -Level ADDED
        }

        Send-Enter
    }
}

# ---------------------------------------------------------------------------
# Shift+F2 - delete the most recently added entry
# ---------------------------------------------------------------------------
function Invoke-DeleteLast {
    if ($script:Dictionary.Count -eq 0) {
        Write-Log 'Nothing to delete: the dictionary is empty.' -Level SKIPPED
        return
    }
    $last = $script:Dictionary[$script:Dictionary.Count - 1]
    $removed = @(Remove-Entry $last)   # a phone number takes all three formats with it
    Write-Log ("Deleted last added entry: {0}  (dictionary size: {1})" -f (($removed | ForEach-Object { "'$_'" }) -join ', '), $script:Dictionary.Count) -Level DELETED
}

# ---------------------------------------------------------------------------
# F3 - complete / replace from dictionary
# ---------------------------------------------------------------------------
function Invoke-Complete {
    $script:F3Outcome = 'NoMatch'
    Invoke-WithClipboardSaved {
        # Remember the window being typed in so focus can go back to it after a pop-up.
        $targetWindow = [AutoDict.Native]::GetForegroundWindow()
        $typed = (Get-FieldText).Trim()

        if ($typed.Length -eq 0) {
            Write-Log 'Nothing to complete: the input field is empty.' -Level NOMATCH
            $script:F3Outcome = 'Empty'
            return
        }

        $problem = Test-FieldText $typed
        if ($null -ne $problem) {
            $script:JustReplaced = $null
            Write-NotAField 'F3' $problem
            $script:F3Outcome = 'NotAField'
            return
        }

        $pool = Get-MatchPool
        if ($pool.Count -eq 0) {
            Write-Log 'Nothing to complete: the dictionary is empty (add words with F2).' -Level NOMATCH
            return
        }

        # 0. Was this field just filled in by F3? Warn once instead of submitting it.
        #    A further F3 on the same word means "I know, carry on".
        $recent = $script:JustReplaced
        $script:JustReplaced = $null
        if ($null -ne $recent -and $recent.Window -eq $targetWindow -and $typed -eq $recent.Word) {
            if (-not $recent.Warned) {
                Write-Log ("'{0}' was just auto-replaced by F3 (you typed '{1}'). Field left as is; press F3 again to accept it and continue." -f $recent.Word, $recent.From) -Level WARN
                $recent.Warned = $true
                $script:JustReplaced = $recent
                $script:F3Outcome = 'Warned'
                return
            }
            Write-Log ("Confirmed '{0}'. Continuing." -f $recent.Word) -Level INFO
        }

        # Exact-only words: the exact spelling goes through, look-alikes are blocked.
        $exactOnly = Find-ExactOnly $typed
        if ($null -ne $exactOnly -and $exactOnly.Exact) {
            # Capitals do not matter: the field is left exactly as typed.
            Write-Log ("Perfect match: '{0}' (exact-only word)" -f $exactOnly.Word) -Level PERFECT
            Send-Enter
            $script:F3Outcome = 'Perfect'
            return
        }
        if ($null -ne $exactOnly) {
            Write-Log ("'{0}' looks like exact-only word '{1}' but is not spelled exactly. Field cleared and Enter pressed." -f $typed, $exactOnly.Word) -Level BLOCKED
            Clear-FieldAndEnter
            $script:F3Outcome = 'Blocked'
            return
        }

        # A date surrounded by other characters ("&01-01-2020:"): match on the date
        # alone, and replace the whole field. $original is what the field really holds.
        $original = $typed
        if (-not (Test-IsDate $typed)) {
            $embedded = Find-EmbeddedDate $typed
            if ($null -ne $embedded) {
                Write-Log ("Found date '{0}' in '{1}'; matching on the date only." -f $embedded, $typed) -Level INFO
                $typed = $embedded
            }
        }
        $extracted = $typed -cne $original

        # 1. Exact match (ignoring case)
        foreach ($w in $pool) {
            if ([string]::Equals($w, $typed, [System.StringComparison]::OrdinalIgnoreCase)) {
                if (Test-Blocked $w) {
                    Complete-Field $original $w 'exact match'   # clears the field and presses Enter
                    return
                }
                if ($extracted) {
                    # The date matched exactly, but the field had extra characters: replace it.
                    Complete-Field $original $w 'date found in the input' $targetWindow
                    return
                }
                # Capitals do not matter: the field is left exactly as typed.
                Write-Log ("Perfect match: '{0}'" -f $w) -Level PERFECT
                Send-Enter
                $script:F3Outcome = 'Perfect'
                return
            }
        }

        # Date-like input: a full date, or part of one ("11/", "04/1", "1-01-").
        # It is never matched by similarity, only exactly (above) or by "contains"
        # where the match does not start in the middle of a number, and date entries
        # are preferred over other entries.
        $typedIsDate = Test-IsDate $typed
        $dateLike = $typedIsDate -or ($typed -match '^[\d/\-]+$' -and $typed -match '[/\-]' -and $typed -match '\d')

        # 2. Entries that contain the input (ignoring case), best first.
        $candidates = @()
        foreach ($w in $pool) {
            $idx = $w.IndexOf($typed, [System.StringComparison]::OrdinalIgnoreCase)
            if (-not $dateLike) {
                if ($idx -ge 0) { $candidates += $w }
                continue
            }
            # Date-like input starting with a digit: at least one occurrence must not be
            # preceded by a digit (so "4/11/2026" does not match inside "14/11/2026").
            $startsWithDigit = [char]::IsDigit($typed[0])
            while ($idx -ge 0) {
                if (-not $startsWithDigit -or $idx -eq 0 -or -not [char]::IsDigit($w[$idx - 1])) { $candidates += $w; break }
                $idx = $w.IndexOf($typed, $idx + 1, [System.StringComparison]::OrdinalIgnoreCase)
            }
        }
        $onlyDates = $false
        if ($dateLike -and $candidates.Count -gt 0) {
            $dates = @($candidates | Where-Object { Test-IsDate $_ })
            if ($dates.Count -gt 0) { $candidates = $dates; $onlyDates = $true }
        }
        if ($dateLike -and $candidates.Count -eq 0) {
            $kind = if ($typedIsDate) { 'is a date' } else { 'looks like part of a date' }
            Write-Log ("'{0}' {1}, so it must match exactly or be part of an entry; nothing matches. Field left unchanged." -f $typed, $kind) -Level NOMATCH
            return
        }
        $detail = if ($onlyDates) { 'only date containing it' } else { 'only entry containing it' }
        if ($candidates.Count -gt 1) {
            $candidates = @([AutoDict.Native]::RankMatches([string[]]$candidates, $typed, 0))
        }

        # 3. Nothing contains it: the most similar entries at or above the threshold.
        #    Dates are never matched by similarity: they have to match exactly or by "contains".
        if ($candidates.Count -eq 0) {
            $bestScore = -1.0
            $closest = $null
            foreach ($w in $pool) {
                if (Test-IsDate $w) { continue }
                $score = [AutoDict.Native]::Similarity($typed, $w)
                if ($score -gt $bestScore + 1e-9) { $bestScore = $score; $closest = $w; $candidates = @($w) }
                elseif ([Math]::Abs($score - $bestScore) -le 1e-9) { $candidates += $w }
            }
            if ($null -eq $closest) {
                Write-Log ("No match for '{0}' (the only entries are dates, which need an exact or partial match). Field left unchanged." -f $typed) -Level NOMATCH
                return
            }
            if ($bestScore -lt $Threshold) {
                Write-Log ("No match >= {0}% for '{1}' (closest: '{2}' at {3:N1}%). Field left unchanged." -f $Threshold, $typed, $closest, $bestScore) -Level NOMATCH
                return
            }
            $detail = '{0:N1}% match' -f $bestScore
        }

        if ($candidates.Count -eq 1) {
            Complete-Field $original $candidates[0] $detail $targetWindow
            return
        }

        # Tie: let the user pick.
        Write-Log ("Tie: {0} entries match '{1}': {2}. Choose one in the pop-up." -f $candidates.Count, $typed, (($candidates | ForEach-Object { "'$_'" }) -join ', ')) -Level INFO
        $choice = Show-Picker -Title 'AutoDict - choose a word' -Words $candidates `
            -Prompt ("{0} words tie for '{1}'.`nArrows or mouse to move, Enter to choose, Esc to cancel." -f $candidates.Count, $typed)
        Restore-Focus $targetWindow

        if ($null -eq $choice) {
            Write-Log 'Selection cancelled. Field left unchanged.' -Level NOMATCH
            $script:F3Outcome = 'Cancelled'
            return
        }
        Complete-Field $original $choice ('chosen from {0} tied entries' -f $candidates.Count) $targetWindow
    }
}

# ---------------------------------------------------------------------------
# F4 - search box with live suggestions; Enter replaces the field
# ---------------------------------------------------------------------------
function Invoke-SearchReplace {
    if ($script:Dictionary.Count -eq 0) {
        Write-Log 'Nothing to search: the dictionary is empty (add words with F2).' -Level NOMATCH
        return
    }
    Invoke-WithClipboardSaved {
        # Open the pop-up straight away; nothing is read from the field first.
        $targetWindow = [AutoDict.Native]::GetForegroundWindow()

        $choice = Show-Picker -Title 'AutoDict - search' -Words $script:Dictionary.ToArray() -Search `
            -Prompt "Type to search. Up/Down or mouse to move.`nEnter replaces the field with the highlighted word, Esc cancels."
        Restore-Focus $targetWindow

        if ($null -eq $choice) {
            Write-Log 'Search cancelled. Field left unchanged.' -Level NOMATCH
            return
        }

        # Old text is only needed for the log, so use a short timeout (an empty field copies nothing).
        $typed = (Get-FieldText 100).Trim()
        $problem = Test-FieldText $typed
        if ($null -ne $problem) {
            Write-NotAField 'F4' $problem
            return
        }
        Complete-Field $typed $choice 'chosen in search'
    }
}

# ---------------------------------------------------------------------------
# Shift+F4 - search box to pick an entry to delete
# ---------------------------------------------------------------------------
function Invoke-SearchDelete {
    if ($script:Dictionary.Count -eq 0) {
        Write-Log 'Nothing to delete: the dictionary is empty.' -Level SKIPPED
        return
    }
    $targetWindow = [AutoDict.Native]::GetForegroundWindow()
    $choice = Show-Picker -Title 'AutoDict - DELETE an entry' -Words $script:Dictionary.ToArray() -Search `
        -Prompt "Type to search. Up/Down or mouse to move.`nEnter DELETES the highlighted word, Esc cancels."
    Restore-Focus $targetWindow

    if ($null -eq $choice) {
        Write-Log 'Delete cancelled. Dictionary unchanged.' -Level SKIPPED
        return
    }
    $removed = @(Remove-Entry $choice)   # a phone number takes all three formats with it
    if ($removed.Count -gt 0) {
        Write-Log ("Deleted: {0}  (dictionary size: {1})" -f (($removed | ForEach-Object { "'$_'" }) -join ', '), $script:Dictionary.Count) -Level DELETED
    }
}

# ---------------------------------------------------------------------------
# Ctrl+Alt+Q / Q - empty the dictionary and exit
# ---------------------------------------------------------------------------
function Invoke-Quit {
    $count = $script:Dictionary.Count
    $script:Dictionary.Clear()
    $script:DictionarySet.Clear()
    Write-Log ('Dictionary emptied ({0} entries removed). Exiting...' -f $count) -Level RESET
    $script:Running = $false
}

# ---------------------------------------------------------------------------
# Ctrl+Alt+A - auto mode
#   Every -AutoIntervalMs (300 ms), once you have not typed for -AutoIdleMs (200 ms),
#   run F3 on the focused field of the window auto mode was turned on in. The wait
#   after each Enter gives the app time to move on to the next field.
#     Perfect match           -> Enter, then the next field after the wait
#     Blocked / look-alike    -> field cleared + Enter, then the same
#     Anything else           -> pause and wait for you:
#        replaced : F3 accepts it (Enter), or press Enter yourself
#        empty    : press Enter, F2 or F3
#        other    : F3 tries again, or press Enter / F2 to carry on
# ---------------------------------------------------------------------------
function Suspend-Auto([string]$Reason) {
    $script:Auto.Paused       = $true
    $script:Auto.Reason       = $Reason
    $script:Auto.EnterWasDown = [AutoDict.Native]::IsKeyDown($VK_RETURN)
    Write-Log ('Auto paused: {0}' -f $Reason) -Level AUTO
}

function Resume-Auto([string]$Why) {
    $script:Auto.Paused   = $false
    $script:Auto.LastTick = $script:AutoClock.ElapsedMilliseconds
    Write-Log ('Auto resumed ({0}).' -f $Why) -Level AUTO
}

# After any F3 run in the auto window: carry on, or pause with the reason.
function Update-AutoAfterF3([switch]$Manual) {
    # F3 on an empty field means "continue".
    if ($Manual -and $script:F3Outcome -eq 'Empty') {
        if ($script:Auto.Paused) { Resume-Auto 'F3 pressed' }
        return
    }
    switch ($script:F3Outcome) {
        # Enter was pressed for you: the next check (one interval later) is the next field.
        'Perfect' { if ($script:Auto.Paused) { Resume-Auto 'perfect match' } }
        'Blocked' { if ($script:Auto.Paused) { Resume-Auto 'blocked word cleared' } }
        'Replaced' {
            # The next F3 accepts it straight away (no extra double-F3 warning).
            if ($null -ne $script:JustReplaced) { $script:JustReplaced.Warned = $true }
            Suspend-Auto 'word replaced - press F3 to accept it, or Enter to submit it yourself'
        }
        'Empty'     { Suspend-Auto 'the field is empty - press Enter, F2 or F3 to continue' }
        'NotAField' { Suspend-Auto 'that does not look like a text field - click into one, then press F3' }
        'Warned'    { Suspend-Auto 'word was just replaced - press F3 again to accept it' }
        'Cancelled' { Suspend-Auto 'tie selection cancelled - press F3 to try again, or Enter / F2 to continue' }
        default     { Suspend-Auto 'no match - fix the field and press F3, or press Enter / F2 to continue' }
    }
}

function Switch-AutoMode {
    if ($script:Auto.On) {
        $script:Auto.On = $false
        $script:Auto.Paused = $false
        Write-Log 'Auto mode OFF.' -Level AUTO
        return
    }
    $script:Auto.On       = $true
    $script:Auto.Paused   = $false
    $script:Auto.Away     = $false
    $script:Auto.Window   = [AutoDict.Native]::GetForegroundWindow()
    $script:Auto.LastTick = $script:AutoClock.ElapsedMilliseconds
    Write-Log ('Auto mode ON: checking this window about every {0} ms while you are idle. Ctrl+Alt+A turns it off.' -f $AutoIntervalMs) -Level AUTO
}

# Called from the main loop.
function Invoke-AutoStep {
    if (-not $script:Auto.On) { return }

    # Only ever act in the window auto mode was turned on in.
    $front = [AutoDict.Native]::GetForegroundWindow()
    if ($front -ne $script:Auto.Window) {
        if (-not $script:Auto.Away) {
            $script:Auto.Away = $true
            Write-Log 'Auto waiting: another window is in front. It only acts in the window it was turned on in.' -Level AUTO
        }
        return
    }
    if ($script:Auto.Away) {
        $script:Auto.Away = $false
        $script:Auto.LastTick = $script:AutoClock.ElapsedMilliseconds
        Write-Log 'Auto: back in its window.' -Level AUTO
    }

    # While paused, a NEW Enter press (not one already held when it paused) means "carry on".
    $down = [AutoDict.Native]::IsKeyDown($VK_RETURN)
    $newEnter = $down -and -not $script:Auto.EnterWasDown
    $script:Auto.EnterWasDown = $down
    if ($script:Auto.Paused) {
        if ($newEnter) { Resume-Auto 'Enter pressed' }
        return
    }

    # Wait for the interval, and never act while you are typing or using the mouse.
    if (($script:AutoClock.ElapsedMilliseconds - $script:Auto.LastTick) -lt $AutoIntervalMs) { return }
    if ([AutoDict.Native]::IdleMilliseconds() -lt $AutoIdleMs) { return }

    $script:Auto.LastTick = $script:AutoClock.ElapsedMilliseconds

    $script:JustReplaced = $null
    Invoke-Complete
    Update-AutoAfterF3
    $script:Auto.LastTick = $script:AutoClock.ElapsedMilliseconds
}

# ---------------------------------------------------------------------------
# Console commands
# ---------------------------------------------------------------------------
function Show-Help {
    Write-Host ''
    Write-Host '  AutoDict is running. Dictionary is kept in RAM only.' -ForegroundColor White
    Write-Host '    F2          add the highlighted text (or the whole field) to the dictionary, then press Enter'
    Write-Host '    Shift+F2    delete the most recently added entry'
    Write-Host ('    F3          complete/replace the focused field (fuzzy threshold {0}%)' -f $Threshold)
    Write-Host '    F4          search box with suggestions; Enter replaces the focused field'
    Write-Host '    Shift+F4    search box to delete an entry'
    Write-Host '    Ctrl+Alt+C  reset the dictionary to the default words'
    Write-Host '    Ctrl+Alt+Q  empty the dictionary and exit'
    Write-Host '    Ctrl+Alt+A  auto mode on/off: runs F3 every 0.3 s while you are idle'
    Write-Host '  In this window:  C = reset to defaults   L = list   H = help   Q = quit'
    Write-Host '  Replace log colours: ' -NoNewline
    Write-Host 'added' -ForegroundColor $DiffColors.Added -NoNewline;     Write-Host ', ' -NoNewline
    Write-Host 'removed' -ForegroundColor $DiffColors.Removed -NoNewline; Write-Host ', ' -NoNewline
    Write-Host 'changed' -ForegroundColor $DiffColors.Changed -NoNewline; Write-Host ', ' -NoNewline
    Write-Host ' ' -BackgroundColor $DiffColors.Gap -NoNewline;          Write-Host ' = no character here'
    Write-Host ('  Dictionary entries: {0}   Blocked words: {1}   Exact-only words: {2}' -f $script:Dictionary.Count, $script:BlockedSet.Count, $script:ExactOnly.Count)
    Write-Host ''
}

function Show-Dictionary {
    if ($script:Dictionary.Count -eq 0) {
        Write-Log 'Dictionary is empty.'
        return
    }
    Write-Log ('Dictionary ({0} entries, oldest first):' -f $script:Dictionary.Count)
    for ($i = 0; $i -lt $script:Dictionary.Count; $i++) {
        Write-Host ('    {0,4}. {1}' -f ($i + 1), $script:Dictionary[$i])
    }
}

# ReadKey/KeyAvailable do not work in every host (e.g. the ISE); fall back to hotkeys / Ctrl+C.
$consoleKeys = $true
try { [void][Console]::KeyAvailable } catch { $consoleKeys = $false }

# ---------------------------------------------------------------------------
# Hotkeys
# ---------------------------------------------------------------------------
$Hotkeys = @(
    @{ Id = 1; Name = 'F2';         Mods = 0;                       Vk = $VK_F2; Action = {
            Invoke-AddEntry
            if ($script:Auto.On -and $script:Auto.Paused) { Resume-Auto 'F2 pressed' }
        } }
    @{ Id = 2; Name = 'Shift+F2';   Mods = $MOD_SHIFT;              Vk = $VK_F2; Action = { Invoke-DeleteLast } }
    @{ Id = 3; Name = 'F3';         Mods = 0;                       Vk = $VK_F3; Action = {
            $inAutoWindow = $script:Auto.On -and ([AutoDict.Native]::GetForegroundWindow() -eq $script:Auto.Window)
            Invoke-Complete
            if ($inAutoWindow) { Update-AutoAfterF3 -Manual }
        } }
    @{ Id = 4; Name = 'F4';         Mods = 0;                       Vk = $VK_F4; Action = { Invoke-SearchReplace } }
    @{ Id = 5; Name = 'Shift+F4';   Mods = $MOD_SHIFT;              Vk = $VK_F4; Action = { Invoke-SearchDelete } }
    @{ Id = 6; Name = 'Ctrl+Alt+C'; Mods = $MOD_CONTROL + $MOD_ALT; Vk = $VK_C;  Action = { Reset-Dictionary } }
    @{ Id = 7; Name = 'Ctrl+Alt+Q'; Mods = $MOD_CONTROL + $MOD_ALT; Vk = $VK_Q;  Action = { Invoke-Quit } }
    @{ Id = 8; Name = 'Ctrl+Alt+A'; Mods = $MOD_CONTROL + $MOD_ALT; Vk = $VK_A;  Action = { Switch-AutoMode } }
)
$HotkeyById = @{}
foreach ($hk in $Hotkeys) { $HotkeyById[$hk.Id] = $hk }

# ---------------------------------------------------------------------------
# Main loop
# ---------------------------------------------------------------------------
$msg = New-Object 'AutoDict.Native+MSG'
# Make sure this thread has a message queue before registering hotkeys.
[void][AutoDict.Native]::PeekMessage([ref]$msg, [IntPtr]::Zero, 0, 0, 0)

$registered = @()
try {
    foreach ($hk in $Hotkeys) {
        if (-not [AutoDict.Native]::RegisterHotKey([IntPtr]::Zero, $hk.Id, ($hk.Mods -bor $MOD_NOREPEAT), $hk.Vk)) {
            $err = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
            throw ('Could not register {0} (Win32 error {1}). Another program may already be using it.' -f $hk.Name, $err)
        }
        $registered += $hk.Id
    }

    Reset-Dictionary

    # Load Windows Forms and the matching code now, so the first F3 tie / F4 pop-up opens quickly.
    try {
        [void](Show-Picker -Title 'AutoDict' -Prompt 'warm-up' -Words @('warm-up') -Search -Warmup)
        [void][AutoDict.Native]::RankMatches([string[]]@('warm-up'), 'warm', $Threshold)
    }
    catch { }

    Show-Help
    if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
        Write-Log 'PowerShell is not in STA mode; the pop-ups may misbehave. Start it with -STA if they do.' -Level WARN
    }
    if (-not $consoleKeys) { Write-Log 'This host does not support console keys; use Ctrl+Alt+Q or Ctrl+C to quit.' -Level WARN }

    while ($script:Running) {
        while ($script:Running -and [AutoDict.Native]::PeekMessage([ref]$msg, [IntPtr]::Zero, $WM_HOTKEY, $WM_HOTKEY, $PM_REMOVE)) {
            $hk = $HotkeyById[$msg.wParam.ToInt32()]
            if ($null -eq $hk) { continue }

            # Any other hotkey ends the "F3 just replaced this" warning state.
            if ($hk.Id -ne 3) { $script:JustReplaced = $null }

            try {
                & $hk.Action
            }
            catch {
                Write-Log ('{0} failed: {1}' -f $hk.Name, $_.Exception.Message) -Level ERROR
            }
        }

        if ($script:Running) {
            try { Invoke-AutoStep }
            catch { Write-Log ('Auto mode failed: {0}' -f $_.Exception.Message) -Level ERROR; $script:Auto.Paused = $true }
        }

        if ($consoleKeys -and $script:Running) {
            while ([Console]::KeyAvailable) {
                $key = [Console]::ReadKey($true)
                if ($key.Modifiers -ne 0) { continue }   # ignore Ctrl+A etc. sent into this window
                switch ($key.Key) {
                    'C' { Reset-Dictionary }
                    'L' { Show-Dictionary }
                    'H' { Show-Help }
                    'Q' { Invoke-Quit }
                }
            }
        }

        if ($script:Running) { Start-Sleep -Milliseconds 12 }
    }
}
catch {
    Write-Log $_.Exception.Message -Level ERROR
}
finally {
    foreach ($id in $registered) { [void][AutoDict.Native]::UnregisterHotKey([IntPtr]::Zero, $id) }
    $script:Dictionary.Clear()
    $script:DictionarySet.Clear()
    Write-Log 'AutoDict stopped.'
}
