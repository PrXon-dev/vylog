#include <stdio.h>
#include <windows.h>

static DWORD WINAPI f(LPVOID p) { printf("ok\n"); return 0; }

int main(void) {
    HANDLE h = CreateThread(0, 0, f, 0, 0, 0);
    WaitForSingleObject(h, INFINITE);
    CloseHandle(h);
    return 0;
}
