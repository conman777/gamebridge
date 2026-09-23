#include "probe.h"
typedef ULONG (WINAPI *create_fn)(GUID *);
typedef ULONG (WINAPI *parse_fn)(const unsigned char *, GUID *);
typedef ULONG (WINAPI *format_fn)(const GUID *, unsigned char **);
typedef ULONG (WINAPI *free_fn)(unsigned char **);
static int same_bytes(const void *a, const void *b, unsigned n) {
    const volatile unsigned char *x=a,*y=b;
    for(unsigned i=0;i<n;++i) if(x[i]!=y[i]) return 0;
    return 1;
}
void entry(void) {
    HMODULE rpc=LoadLibraryA("rpcrt4.dll");check(rpc!=NULL,1);
    create_fn create=(create_fn)GetProcAddress(rpc,"UuidCreate");
    parse_fn parse=(parse_fn)GetProcAddress(rpc,"UuidFromStringA");
    format_fn format=(format_fn)GetProcAddress(rpc,"UuidToStringA");
    free_fn release=(free_fn)GetProcAddress(rpc,"RpcStringFreeA");
    check(create&&parse&&format&&release,2);
    check(GetProcAddress(rpc,"ExitProcess")==NULL,3);
    check(GetProcAddress(GetModuleHandleA("kernel32.dll"),"UuidCreate")==NULL,4);
    check(GetProcAddress(rpc,"uuidcreate")==NULL,5);
    GUID expected={0x01234567,0x89ab,0xcdef,{0x01,0x23,0x45,0x67,0x89,0xab,0xcd,0xef}};
    GUID parsed={0};
    check(parse((const unsigned char *)"01234567-89AB-CDEF-0123-456789ABCDEF",&parsed)==0,6);
    check(same_bytes(&parsed,&expected,16),7);
    unsigned char *text=NULL;
    check(format(&parsed,&text)==0&&text!=NULL,8);
    check(same_bytes(text,"01234567-89ab-cdef-0123-456789abcdef",37),9);
    check(release(&text)==0&&text==NULL,10);
    check(release(&text)==0,11);
    parsed=expected;
    check(parse((const unsigned char *)"01234567-89ab-cdef-0123-456789abcdeg",&parsed)==1705,12);
    check(same_bytes(&parsed,&expected,16),13);
    check(parse((const unsigned char *)"01234567-89ab-cdef-0123-456789abcdef0",&parsed)==1705,14);
    check(parse((const unsigned char *)"01234567_89ab-cdef-0123-456789abcdef",&parsed)==1705,15);
    check(parse(NULL,&parsed)==0,16);
    GUID nil={0};check(same_bytes(&parsed,&nil,16),17);
    check(format(&parsed,&text)==0&&text!=NULL,18);
    check(same_bytes(text,"00000000-0000-0000-0000-000000000000",37),19);
    check(release(&text)==0&&text==NULL,20);
    GUID a,b;
    check(create(&a)==0&&create(&b)==0,21);
    check((a.Data3&0xf000)==0x4000&&(a.Data4[0]&0xc0)==0x80,22);
    check(!same_bytes(&a,&b,16),23);
    check(format(&a,&text)==0&&parse(text,&parsed)==0&&same_bytes(&a,&parsed,16),24);
    check(release(&text)==0&&text==NULL,25);
    unsigned char *foreign=(unsigned char *)&expected;
    check(release(&foreign)==87&&foreign==(unsigned char *)&expected,26);
    check(FreeLibrary(rpc),27);
    report("GAMEBRIDGE_RPC_UUID_ROUNDTRIP_OWNERSHIP_OK\n");ExitProcess(0);
}
