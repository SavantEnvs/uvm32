// Known-answer tests for the uvm32 library, run against the precompiled guest ROMs in precompiled/.
// Prints "ok <name>" / "not ok <name>" lines; mayhem/test.sh maps them to a CTRF report.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "uvm32.h"
#include "../common/uvm32_common_custom.h"

static uvm32_state_t vmst;
static uvm32_evt_t evt;
static uint8_t rom[UVM32_MEMORY_SIZE];
static int failures;

static void check(int cond, const char *name) {
    printf("%s %s\n", cond ? "ok" : "not ok", name);
    if (!cond) failures++;
}

static int loadrom(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) { printf("not ok cannot open %s\n", path); failures++; return -1; }
    int n = (int)fread(rom, 1, sizeof rom, f);
    fclose(f);
    uvm32_init(&vmst);
    return uvm32_load(&vmst, rom, n) ? n : -1;
}

int main(void) {
    // helloworld.bin: one println("Hello world") syscall, then the program ends.
    check(loadrom("precompiled/helloworld.bin") > 0, "helloworld loads");
    check(uvm32_getProgramCounter(&vmst) == 0x80000000, "pc starts at RAM base");
    uvm32_run(&vmst, &evt, 1000);
    check(evt.typ == UVM32_EVT_SYSCALL && evt.data.syscall.code == UVM32_SYSCALL_PRINTLN, "helloworld: println syscall");
    const char *s = uvm32_arg_getcstr(&vmst, &evt, ARG0);
    check(s && strcmp(s, "Hello world") == 0, "helloworld: string is 'Hello world'");
    uvm32_run(&vmst, &evt, 1000);
    check(evt.typ == UVM32_EVT_END && uvm32_hasEnded(&vmst), "helloworld: program ends");

    // hello-asm.bin: println("Hi") then end.
    check(loadrom("precompiled/hello-asm.bin") > 0, "hello-asm loads");
    uvm32_run(&vmst, &evt, 1000);
    s = uvm32_arg_getcstr(&vmst, &evt, ARG0);
    check(evt.typ == UVM32_EVT_SYSCALL && s && strcmp(s, "Hi") == 0, "hello-asm: prints 'Hi'");
    uvm32_run(&vmst, &evt, 1000);
    check(evt.typ == UVM32_EVT_END, "hello-asm: ends");

    // fib.bin: first println("fib() loop") then a printdec syscall.
    check(loadrom("precompiled/fib.bin") > 0, "fib loads");
    uvm32_run(&vmst, &evt, 1000);
    s = uvm32_arg_getcstr(&vmst, &evt, ARG0);
    check(evt.typ == UVM32_EVT_SYSCALL && s && strcmp(s, "fib() loop") == 0, "fib: prints 'fib() loop'");
    uvm32_run(&vmst, &evt, 1000);
    check(evt.typ == UVM32_EVT_SYSCALL && evt.data.syscall.code == UVM32_SYSCALL_PRINTDEC, "fib: printdec syscall");

    // ROM length validation: negative and oversized lengths are rejected, the maximum is accepted.
    uvm32_init(&vmst);
    check(!uvm32_load(&vmst, rom, -1), "load rejects negative length");
    check(!uvm32_load(&vmst, rom, UVM32_MEMORY_SIZE + 1), "load rejects oversized length");
    check(uvm32_load(&vmst, rom, UVM32_MEMORY_SIZE), "load accepts a full-memory ROM");

    // The safe-pointer API refuses guest pointers outside memory.
    check(loadrom("precompiled/helloworld.bin") > 0, "reload helloworld");
    uvm32_run(&vmst, &evt, 1000);
    *evt.data.syscall._params[0] = 0xFFFFFFF0u;
    s = uvm32_arg_getcstr(&vmst, &evt, ARG0);
    check(s && s[0] == 0, "getcstr of a wild pointer yields an empty string");

    printf("failures=%d\n", failures);
    return failures != 0;
}
