#include "probe.h"
void entry(void) {
    char output[256];
    report("GAMEBRIDGE_WSPRINTF_BEFORE_UNMAPPABLE\n");
    wsprintfA(output,"%S",L"\x2603");
    report("GAMEBRIDGE_WSPRINTF_FALSE_CONVERSION_SUCCESS\n");
    ExitProcess(90);
}
