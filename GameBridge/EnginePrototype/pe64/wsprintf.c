#include "probe.h"

static void expect_w(const WCHAR *actual, const WCHAR *expected) {
    for (unsigned i=0;; ++i) { check(actual[i] == expected[i], 40); if (!expected[i]) break; }
}
static void expect_a(const char *actual, const char *expected) {
    for (unsigned i=0;; ++i) { check(actual[i] == expected[i], 41); if (!expected[i]) break; }
}

void entry(void) {
    WCHAR wide[256]; char narrow[256];
    for (unsigned i=0;i<256;++i) { wide[i]=0xcccc; narrow[i]=(char)0xcc; }
    SetLastError(0x1267);
    int n=wsprintfW(wide,L"\x0125 %s %S %04x %d %Ix %%",L"wide","ansi",0x2a,-42,0x123456789abcdef0ULL);
    expect_w(wide,L"\x0125 wide ansi 002a -42 123456789abcdef0 %");
    check(n==39 && wide[n+1]==0xcccc && GetLastError()==0x1267,42);
    n=wsprintfA(narrow,"%s %S %hs %ls %hu %hd","ansi",L"wide","a",L"w",65535,65535);
    expect_a(narrow,"ansi wide a w 65535 -1");
    check(n==22 && (unsigned char)narrow[n+1]==0xcc,43);
    n=wsprintfW(wide,L"[%8.3s][%-4s][%#08X]",L"abcdef",L"x",0x2a);
    expect_w(wide,L"[     abc][x   ][0X00002A]");
    check(n==26,44);
    check(wsprintfW(wide,L"%.0c",L'X')==1 && wide[0]==L'X' && wide[1]==0,46);
    check(wsprintfA(narrow,"%S",L"\x00e9")==1 && (unsigned char)narrow[0]==0xe9 && narrow[1]==0,47);
    check(wsprintfW(wide,L"%S","\xe9")==1 && wide[0]==0xe9 && wide[1]==0,48);
    HMODULE user=GetModuleHandleA("user32.dll");
    check(user!=NULL && GetProcAddress(user,"wsprintfW")!=NULL && GetProcAddress(user,"wsprintfA")!=NULL,45);
    report("GAMEBRIDGE_WSPRINTF_ARGUMENTS_UNICODE_OK\n");
    ExitProcess(0);
}
