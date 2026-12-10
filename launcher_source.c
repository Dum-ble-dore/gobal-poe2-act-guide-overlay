#include <windows.h>
#include <wchar.h>
int WINAPI wWinMain(HINSTANCE h, HINSTANCE p, LPWSTR a, int n) {
    enum { BUF = 4096 };
    static wchar_t dir[BUF], ps1[BUF], cmd[BUF * 2], sys[MAX_PATH];
    DWORD len = GetModuleFileNameW(NULL, dir, BUF);
    if (!len || len >= BUF) {
        MessageBoxW(NULL, L"실행 경로가 너무 길어 읽을 수 없습니다.\n짧은 경로(예: C:\\POE2Overlay)로 폴더를 옮겨 실행해 주세요.", L"Gobal POE2 Act Guide Overlay", MB_ICONERROR);
        return 1;
    }
    wchar_t *s = wcsrchr(dir, L'\\'); if (s) *s = 0;
    swprintf(ps1, BUF, L"%ls\\overlay.ps1", dir);
    if (GetFileAttributesW(ps1) == INVALID_FILE_ATTRIBUTES) {
        MessageBoxW(NULL, L"overlay.ps1 파일을 찾을 수 없습니다.\n압축을 푼 폴더 안에서 실행해 주세요.", L"Gobal POE2 Act Guide Overlay", MB_ICONERROR);
        return 1;
    }
    GetSystemDirectoryW(sys, MAX_PATH);
    swprintf(cmd, BUF * 2, L"\"%ls\\WindowsPowerShell\\v1.0\\powershell.exe\" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"%ls\"", sys, ps1);
    STARTUPINFOW si; PROCESS_INFORMATION pi;
    ZeroMemory(&si, sizeof si); si.cb = sizeof si;
    if (!CreateProcessW(NULL, cmd, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, dir, &si, &pi)) {
        MessageBoxW(NULL, L"PowerShell을 실행하지 못했습니다.", L"Gobal POE2 Act Guide Overlay", MB_ICONERROR);
        return 1;
    }
    CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
    return 0;
}
