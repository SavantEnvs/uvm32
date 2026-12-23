// Shared by the libFuzzer harnesses: run a loaded VM the way a host does, servicing syscalls through the
// public argument accessors (uvm32_arg_getcstr/getslice/getval/setval), which is where get_safeptr lives.
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "uvm32.h"

#define DRIVE_MAX_RUNS 64
#define DRIVE_INSTR_METER 2000

static void drive_vm(uvm32_state_t *vmst) {
    uvm32_evt_t evt;
    memset(&evt, 0, sizeof(evt));
    for (int i = 0; i < DRIVE_MAX_RUNS; i++) {
        uvm32_run(vmst, &evt, DRIVE_INSTR_METER);
        switch (evt.typ) {
            case UVM32_EVT_END:
                return;
            case UVM32_EVT_ERR:
                uvm32_clearError(vmst);
                break;
            case UVM32_EVT_SYSCALL: {
                volatile uint32_t sink = 0;
                const char *s = uvm32_arg_getcstr(vmst, &evt, ARG0);
                if (s) sink += (uint8_t)s[0] + (uint8_t)s[strlen(s)];
                s = uvm32_arg_getcstr(vmst, &evt, ARG1);
                if (s) sink += (uint8_t)s[strlen(s)];
                uvm32_slice_t sl = uvm32_arg_getslice(vmst, &evt, ARG0, ARG1);
                for (uint32_t k = 0; k < sl.len; k++) sink += sl.ptr[k];
                sl = uvm32_arg_getslice(vmst, &evt, ARG1, ARG0);
                for (uint32_t k = 0; k < sl.len; k++) sink += sl.ptr[k];
                sl = uvm32_arg_getslice_fixed(vmst, &evt, ARG0, 16);
                for (uint32_t k = 0; k < sl.len; k++) sink += sl.ptr[k];
                sink += uvm32_arg_getval(vmst, &evt, ARG0) + uvm32_arg_getval(vmst, &evt, ARG1);
                uvm32_arg_setval(vmst, &evt, RET, sink);
            } break;
            default:
                break;
        }
    }
}
