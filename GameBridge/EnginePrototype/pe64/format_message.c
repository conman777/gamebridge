#include "probe.h"

static void same_a(const char *a, const char *b) {
    for (unsigned i=0;;++i) { check(a[i]==b[i], 51); if(!b[i]) break; }
}
static void same_w(const WCHAR *a, const WCHAR *b) {
    for (unsigned i=0;;++i) { check(a[i]==b[i], 52); if(!b[i]) break; }
}

void entry(void) {
    DWORD flags=FORMAT_MESSAGE_FROM_SYSTEM|FORMAT_MESSAGE_IGNORE_INSERTS;
    char narrow[128]; WCHAR wide[128];
    for(unsigned i=0;i<128;++i) { narrow[i]=(char)0xcc; wide[i]=0xcccc; }
    SetLastError(0x7733);
    DWORD n=FormatMessageA(flags,NULL,ERROR_NOT_SUPPORTED,0x400,narrow,128,NULL);
    same_a(narrow,"The request is not supported.\r\n");
    check(n==31 && (unsigned char)narrow[n+1]==0xcc && GetLastError()==0x7733,53);
    n=FormatMessageW(flags,NULL,ERROR_NOT_SUPPORTED,0x409,wide,128,NULL);
    same_w(wide,L"The request is not supported.\r\n");
    check(n==31 && wide[n+1]==0xcccc,54);
    LPSTR allocated=NULL;
    n=FormatMessageA(flags|FORMAT_MESSAGE_ALLOCATE_BUFFER,NULL,ERROR_MOD_NOT_FOUND,0,(LPSTR)&allocated,256,NULL);
    check(n==42 && allocated!=NULL,55);
    same_a(allocated,"The specified module could not be found.\r\n");
    // nSize is a minimum allocation size; the last requested byte must exist.
    ((volatile char*)allocated)[255]='x';
    check(((volatile char*)allocated)[255]=='x' && LocalFree(allocated)==NULL,56);
    LPWSTR allocated_w=NULL;
    n=FormatMessageW(flags|FORMAT_MESSAGE_ALLOCATE_BUFFER,NULL,ERROR_ACCESS_DENIED,0,(LPWSTR)&allocated_w,256,NULL);
    check(allocated_w!=NULL,57);
    same_w(allocated_w,L"Access is denied.\r\n");
    check(n==19,57); ((volatile WCHAR*)allocated_w)[255]=0x1234;
    check(((volatile WCHAR*)allocated_w)[255]==0x1234 && LocalFree(allocated_w)==NULL,58);
    narrow[0]='!';
    check(FormatMessageA(flags,NULL,50,0,narrow,31,NULL)==0 && GetLastError()==ERROR_INSUFFICIENT_BUFFER && narrow[0]=='!',59);
    allocated=(LPSTR)(ULONG_PTR)0x1234;
    check(FormatMessageA(flags|FORMAT_MESSAGE_ALLOCATE_BUFFER,NULL,0xdeadbeef,0,(LPSTR)&allocated,0,NULL)==0 && GetLastError()==ERROR_MR_MID_NOT_FOUND && allocated==(LPSTR)(ULONG_PTR)0x1234,60);
    check(FormatMessageW(flags,NULL,50,0x411,wide,128,NULL)==0 && GetLastError()==ERROR_RESOURCE_LANG_NOT_FOUND,61);
    check(FormatMessageA(flags|FORMAT_MESSAGE_FROM_STRING,NULL,50,0,narrow,128,NULL)==0 && GetLastError()==ERROR_INVALID_PARAMETER,62);
    check(FormatMessageA(FORMAT_MESSAGE_FROM_STRING,"text",0,0,narrow,128,NULL)==0 && GetLastError()==ERROR_CALL_NOT_IMPLEMENTED,63);
    check(GetProcAddress(GetModuleHandleA("kernel32.dll"),"FormatMessageA")!=NULL,64);
    check(GetProcAddress(GetModuleHandleA("kernel32.dll"),"FormatMessageW")!=NULL,65);
    report("GAMEBRIDGE_FORMAT_MESSAGE_SYSTEM_ALLOCATION_OK\n");
    ExitProcess(0);
}
