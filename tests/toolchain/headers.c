#include <stdio.h>
#include <windows.h>
#ifndef _M_X64
#error An x64 developer environment is required.
#endif
int main(void) { return sizeof(DWORD) != 4; }
