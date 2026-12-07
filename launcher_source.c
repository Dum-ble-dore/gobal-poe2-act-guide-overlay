#include <windows.h>
#include <wchar.h>
int WINAPI wWinMain(HINSTANCE h, HINSTANCE p, LPWSTR a, int n) {
    wchar_t dir[MAX_PATH], ps1[MAX_PATH], cmd[4 * MAX_PATH], sys[MAX_PATH];
    DWORD len = GetModuleFileNameW(NULL, dir, MAX_PATH);
    if (!len || len >= MAX_PATH) return 1;
    wchar_t *s = wcsrchr(dir, L'\\'); if (s) *s = 0;
    swprintf(ps1, MAX_PATH, L"%ls\\overlay.ps1", dir);
    if (GetFileAttributesW(ps1) == INVALID_FILE_ATTRIBUTES) {
        MessageBoxW(NULL, L"overlay.ps1 파일을 찾을 수 없습니다.\n압축을 푼 폴더 안에서 실행해 주세요.", L"Varashta Guide Overlay", MB_ICONERROR);
        return 1;
    }
    GetSystemDirectoryW(sys, MAX_PATH);
    swprintf(cmd, 4 * MAX_PATH, L"\"%ls\\WindowsPowerShell\\v1.0\\powershell.exe\" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"%ls\"", sys, ps1);
    STARTUPINFOW si; PROCESS_INFORMATION pi;
    ZeroMemory(&si, sizeof si); si.cb = sizeof si; si.dwFlags = STARTF_USESHOWWINDOW; si.wShowWindow = SW_HIDE;
    if (!CreateProcessW(NULL, cmd, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, dir, &si, &pi)) {
        MessageBoxW(NULL, L"PowerShell을 실행하지 못했습니다.", L"Varashta Guide Overlay", MB_ICONERROR);
        return 1;
    }
    CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
    return 0;
}
