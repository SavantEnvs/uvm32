// Whole-VM harness: the input is a guest ROM. Byte 0 sizes the external RAM (n*16 bytes, filled from the
// ROM), the rest is the ROM. The VM runs with a syscall-servicing host loop (drive.h).
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "uvm32.h"
#include "../common/uvm32_common_custom.h"
#include "drive.h"

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    if (size < 1) return -1;  // byte 0 is the extram size selector
    size_t extlen = (size_t)data[0] * 16;
    const uint8_t *rom = data + 1;
    size_t romlen = size - 1;

    uvm32_state_t *vmst = malloc(sizeof(*vmst));
    uint8_t *ext = calloc(extlen ? extlen : 1, 1);  // uvm32_extram takes a non-const pointer
    memcpy(ext, rom, romlen < extlen ? romlen : extlen);

    uvm32_init(vmst);
    if (uvm32_load(vmst, rom, (int)romlen)) {
        uvm32_extram(vmst, ext, (uint32_t)extlen);
        drive_vm(vmst);
    }
    free(ext);
    free(vmst);
    return 0;
}
