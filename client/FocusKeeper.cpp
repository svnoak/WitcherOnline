// Keep the game running when its window loses focus, in a lobby with other players.
//
// The engine pauses under the reason "Constrained" when the window is deactivated
// (alt-tab, clicking another monitor). In co-op that freezes your character in your
// own world while partners' monsters keep hitting your ghost. Script cannot react
// (nothing ticks while paused, and the engine tells only menus about it), so the
// client ASI subclasses the game window and swallows the deactivation messages
// before the engine sees them. Alone, every message passes through unchanged.

#include "FocusKeeper.h"
#include "NativeBridge.h"

#include <windows.h>

#include <atomic>
#include <string>
#include <thread>

namespace wo_focus
{
	static std::atomic<HWND> g_window{nullptr};
	static WNDPROC g_original = nullptr;
	static bool (*g_shouldKeepRunning)() = nullptr;
	static std::atomic<int> g_swallowed{0};
	static std::atomic<bool> g_started{false};

	static bool KeepRunning()
	{
		return g_shouldKeepRunning && g_shouldKeepRunning();
	}

	static void NoteSwallowed(const char *what)
	{
		// Log the first few, then every 50th, so alt-tabbing does not flood the log.
		const int n = ++g_swallowed;
		if (n <= 5 || n % 50 == 0)
			wo_native::DebugLog(std::string("focus: kept running through ") + what + " (lobby with others, #" + std::to_string(n) + ")");
	}

	static LRESULT CALLBACK HookProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam)
	{
		switch (msg)
		{
		case WM_ACTIVATEAPP:
			if (wParam == FALSE && KeepRunning())
			{
				ClipCursor(nullptr); // never keep the mouse trapped in a window we left
				NoteSwallowed("WM_ACTIVATEAPP");
				return 0;
			}
			break;
		case WM_ACTIVATE:
			if (LOWORD(wParam) == WA_INACTIVE && KeepRunning())
			{
				ClipCursor(nullptr);
				NoteSwallowed("WM_ACTIVATE");
				return 0;
			}
			break;
		case WM_KILLFOCUS:
			if (KeepRunning())
			{
				ClipCursor(nullptr);
				NoteSwallowed("WM_KILLFOCUS");
				return 0;
			}
			break;
		}
		return CallWindowProcW(g_original, hwnd, msg, wParam, lParam);
	}

	struct FindData
	{
		DWORD pid;
		HWND best;
		LONG bestArea;
	};

	static BOOL CALLBACK EnumProc(HWND hwnd, LPARAM lp)
	{
		FindData *d = reinterpret_cast<FindData *>(lp);
		DWORD pid = 0;
		GetWindowThreadProcessId(hwnd, &pid);
		if (pid != d->pid || !IsWindowVisible(hwnd) || GetWindow(hwnd, GW_OWNER) != nullptr)
			return TRUE;
		// Skip dialog boxes (class #32770): a startup dialog exists before the game window.
		wchar_t cls[64]{};
		GetClassNameW(hwnd, cls, 63);
		if (wcscmp(cls, L"#32770") == 0)
			return TRUE;
		RECT r{};
		GetWindowRect(hwnd, &r);
		const LONG area = (r.right - r.left) * (r.bottom - r.top);
		if (area > d->bestArea)
		{
			d->best = hwnd;
			d->bestArea = area;
		}
		return TRUE;
	}

	// One attempt to find and subclass the game window (the largest visible top-level
	// window of this process that is not a dialog box).
	static void InstallOnce()
	{
		FindData d{GetCurrentProcessId(), nullptr, 0};
		EnumWindows(EnumProc, reinterpret_cast<LPARAM>(&d));
		if (!d.best || d.bestArea <= 640 * 480)
			return;

		WNDPROC original = reinterpret_cast<WNDPROC>(GetWindowLongPtrW(d.best, GWLP_WNDPROC));
		if (!original || original == &HookProc)
			return;
		g_original = original;
		if (!SetWindowLongPtrW(d.best, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(&HookProc)))
			return;

		g_window.store(d.best);
		wchar_t cls[64]{};
		GetClassNameW(d.best, cls, 63);
		char narrow[64]{};
		WideCharToMultiByte(CP_UTF8, 0, cls, -1, narrow, 63, nullptr, nullptr);
		wo_native::DebugLog(std::string("focus: watching game window (class ") + narrow + ")");
	}

	// The game window appears some seconds after the ASI loads; if the hooked window goes
	// away (recreated), look again.
	static void InstallLoop()
	{
		for (;;)
		{
			HWND current = g_window.load();
			if (current && IsWindow(current))
			{
				Sleep(2000);
				continue;
			}
			if (current)
			{
				wo_native::DebugLog("focus: game window went away, looking again");
				g_window.store(nullptr);
			}
			InstallOnce();
			Sleep(1000);
		}
	}

	void Start(bool (*shouldKeepRunning)())
	{
		if (g_started.exchange(true))
			return;
		g_shouldKeepRunning = shouldKeepRunning;
		std::thread(InstallLoop).detach();
	}
} // namespace wo_focus
