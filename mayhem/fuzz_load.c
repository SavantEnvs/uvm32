// ROM-length validation: the first 4 bytes are the `len` passed to uvm32_load (any int32, including negative
// and oversized values the library must reject), followed by the ROM bytes in an exactly sized heap copy so
// ASan sees any read past it.
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "uvm32.h"
#include "../common/uvm32_common_custom.h"
#include "drive.h"

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    if (size < 4) return -1;
    int32_t len;
    memcpy(&len, data, 4);
    size_t romlen = size - 4;
    // uvm32_load's contract is that `rom` holds `len` bytes; a len the library accepts (0..UVM32_MEMORY_SIZE)
    // but the buffer cannot back would be the harness reading past its own buffer, not a library bug.
    if (len >= 0 && len <= UVM32_MEMORY_SIZE && (size_t)len > romlen) return -1;

    uint8_t *rom = malloc(romlen ? romlen : 1);
    memcpy(rom, data + 4, romlen);
    uvm32_state_t *vmst = malloc(sizeof(*vmst));
    uvm32_init(vmst);
    if (uvm32_load(vmst, rom, len)) drive_vm(vmst);
    free(vmst);
    free(rom);
    return 0;
}
